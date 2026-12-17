import CryptoKit
import Foundation

/// What a whole physical device says about itself that does not change
/// when it is erased, repartitioned or moved to another port: its model and
/// serial number. The serial number itself is not kept, only a digest and
/// its last four characters.
public struct DeviceIdentity: Sendable, Hashable {
    public enum Source: String, Sendable {
        /// The storage device's own serial number, as on an internal SSD.
        case storage
        /// The USB device's serial number. For a stick it is the stick's;
        /// for an enclosure it is the enclosure's, which stays with the
        /// drive inside as long as it is not moved to another enclosure.
        case usb
    }

    public enum Reading: Sendable, Equatable {
        case unread
        /// The device reports no serial number.
        case noSerial
        /// The device reports a placeholder such as 000000000000.
        case placeholder
        case observed(DeviceIdentity)
    }

    public let source: Source
    public let model: String
    /// The serial number's last four characters.
    public let serialSuffix: String
    /// SHA-256 of the source, model and serial number.
    let digest: [UInt8]

    init(source: Source, model: String, serialSuffix: String, digest: [UInt8]) {
        self.source = source
        self.model = model
        self.serialSuffix = serialSuffix
        self.digest = digest
    }

    public static func reading(source: Source, model: String, serial: String?) -> Reading {
        let serial = serial.map(clean) ?? ""
        guard !serial.isEmpty else { return .noSerial }
        guard !isPlaceholder(serial) else { return .placeholder }
        let model = clean(model)
        let digest = Array(SHA256.hash(data: Data("\(source.rawValue)\u{0}\(model)\u{0}\(serial)".utf8)))
        return .observed(DeviceIdentity(source: source, model: model, serialSuffix: String(serial.suffix(4)).uppercased(),
                                        digest: digest))
    }

    private static func clean(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
    }

    /// Serial numbers that bridges and cheap media report when they have
    /// none of their own.
    static func isPlaceholder(_ serial: String) -> Bool {
        // Separators carry no identity: 0000 0000 and 0000-0000 are
        // 00000000, and NOT-AVAILABLE is NOT AVAILABLE.
        func letters(_ text: String) -> String { text.filter { $0.isLetter || $0.isNumber } }
        let compact = letters(serial.uppercased())
        let words = ["NOT AVAILABLE", "NONE", "N/A", "NULL", "DEFAULT STRING", "TO BE FILLED BY O.E.M.", "SERIAL",
                     "SERIAL NUMBER", "UNKNOWN", "0X0"]
        if words.map(letters).contains(compact) { return true }
        guard compact.count >= 4, Set(compact).count > 1 else { return true }
        // An unbroken ascending run such as 123456789 or 0123456789ABCDEF,
        // or digits in keyboard order, 1234567890 and on.
        let digits = Array("0123456789ABCDEF")
        let indices = compact.compactMap { digits.firstIndex(of: $0) }
        if indices.count == compact.count,
           zip(indices, indices.dropFirst()).allSatisfy({ $1 == $0 + 1 || ($0 == 9 && $1 == 0) }) { return true }
        return false
    }
}

/// A number plate for a physical drive: a short code in Crockford Base32,
/// two colours and a stripe pattern, all derived from the drive's identity.
/// It is a reminder for people, never a basis for an operation.
public struct DevicePlate: Sendable, Hashable {
    public enum Pattern: Int, CaseIterable, Sendable {
        case split, diagonal, bars, chevron
    }

    /// Four characters, or six when two visible drives would share four.
    public let code: String
    /// Indices into the app's plate palette: always one light and one dark
    /// colour, in either order, so the band's pattern shows in any colours.
    public let first: Int
    public let second: Int
    public let pattern: Pattern

    public static let paletteSize = 8
    /// Palette indices of the light colours; the other four are dark.
    public static let lightColours = [1, 2, 3, 4]
    static let darkColours = [0, 5, 6, 7]
    /// Crockford's alphabet leaves out I, L, O and U, so the code survives
    /// being read aloud or copied by hand.
    static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    init(identity: DeviceIdentity, length: Int) {
        code = Self.code(for: identity, length: length)
        let bytes = identity.digest
        let light = Self.lightColours[Int(bytes[10]) % 4]
        // Yellow and black stripes would read as a hazard warning.
        let darks = light == 2 ? Self.darkColours.filter { $0 != 7 } : Self.darkColours
        let dark = darks[Int(bytes[10]) / 4 % darks.count]
        (first, second) = bytes[11] & 1 == 0 ? (light, dark) : (dark, light)
        pattern = Pattern(rawValue: Int(bytes[12]) % Pattern.allCases.count) ?? .split
    }

    static func code(for identity: DeviceIdentity, length: Int) -> String {
        var bits = identity.digest.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var result = ""
        for _ in 0..<length {
            result.append(alphabet[Int(bits >> 59)])
            bits <<= 5
        }
        return result
    }

    /// The code with spaces between characters, for speech.
    public var spoken: String { code.map(String.init).joined(separator: " ") }
}

/// What the app can say about a physical drive's plate.
public enum PlateState: Sendable, Equatable {
    case plate(DevicePlate)
    /// Identity has not been read yet.
    case unread
    case noSerial
    case placeholderSerial
    /// These other visible drives report the same model and serial number.
    case sharedSerial([DiskID])

    public var plate: DevicePlate? {
        if case let .plate(value) = self { return value }
        return nil
    }
}

extension InventorySnapshot {
    /// Whole devices that are hardware rather than attached disk images.
    public var physicalDevices: [DiskNode] {
        roots.filter { node in
            node.kind == .device && node.detail.value?.transport != "Disk Image"
                && !images.contains { $0.whole == node.disk }
        }
    }

    /// A plate for every visible physical drive that can have one. Codes are
    /// four characters unless two visible drives would share them, in which
    /// case both get six.
    public func plates() -> [DiskID: PlateState] {
        var result: [DiskID: PlateState] = [:]
        var observed: [(disk: DiskID, identity: DeviceIdentity)] = []
        for node in physicalDevices {
            switch node.identity {
            case .unread: result[node.disk] = .unread
            case .noSerial: result[node.disk] = .noSerial
            case .placeholder: result[node.disk] = .placeholderSerial
            case let .observed(identity): observed.append((node.disk, identity))
            }
        }
        let twins = Dictionary(grouping: observed, by: \.identity.digest)
        for members in twins.values where members.count > 1 {
            for member in members {
                result[member.disk] = .sharedSerial(members.map(\.disk).filter { $0 != member.disk }.sorted())
            }
        }
        var pending = observed.filter { twins[$0.identity.digest]?.count == 1 }
        for length in [4, 6, 8] {
            let codes = Dictionary(grouping: pending) { DevicePlate.code(for: $0.identity, length: length) }
            pending = []
            for members in codes.values {
                if members.count == 1 || length == 8 {
                    for member in members { result[member.disk] = .plate(DevicePlate(identity: member.identity, length: length)) }
                } else {
                    pending += members
                }
            }
            // Drives whose short codes collide all move to the longer code together.
            if pending.isEmpty { break }
        }
        return result
    }

    /// The connected drive a removed row stands for, once it is back: the
    /// only physical drive that reports the removed drive's identity. Only a
    /// drive that had a plate when it left can come back, because an unread,
    /// placeholder or shared identity cannot tell it from another drive.
    public func returningDrive(identity: DeviceIdentity.Reading, hadPlate: Bool) -> DiskNode? {
        guard hadPlate, case .observed = identity else { return nil }
        let matches = physicalDevices.filter { $0.identity == identity }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Other visible physical drives of the same model and capacity.
    public func lookalikes(of node: DiskNode) -> [DiskNode] {
        guard node.kind == .device, let size = node.size, let model = Self.modelName(of: node) else { return [] }
        return physicalDevices.filter { other in
            other.id != node.id && other.size == size && Self.modelName(of: other) == model
        }
    }

    /// The name the drive reports for itself, or nil while only its BSD
    /// name is known.
    private static func modelName(of node: DiskNode) -> String? {
        if let name = node.detail.value?.name, !name.isEmpty { return name }
        return node.name == node.disk.rawValue ? nil : node.name
    }

    /// Whether a verified fact tells two drives apart: different serial
    /// numbers, or, for as long as neither is moved, different USB ports.
    public func distinguishes(_ node: DiskNode, from other: DiskNode) -> Bool {
        if case let .observed(left) = node.identity, case let .observed(right) = other.identity, left.digest != right.digest {
            return true
        }
        if let left = node.detail.value?.usbPort, let right = other.detail.value?.usbPort, left != right { return true }
        return false
    }
}
