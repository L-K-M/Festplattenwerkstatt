import Darwin
import Foundation

public enum ImageUnit: String, Codable, CaseIterable, Sendable {
    case MB, GB, MiB, GiB

    var multiplier: UInt64 {
        switch self {
        case .MB: 1_000_000
        case .GB: 1_000_000_000
        case .MiB: 1_048_576
        case .GiB: 1_073_741_824
        }
    }

    public func display(_ bytes: UInt64, locale: Locale) -> String {
        let integerStyle = IntegerFormatStyle<UInt64>(locale: locale).grouping(.never)
        var result = (bytes / multiplier).formatted(integerStyle)
        var remainder = bytes % multiplier
        guard remainder != 0 else { return result }
        result += locale.decimalSeparator ?? "."
        // These units divide by powers of two or ten, so long division terminates.
        while remainder != 0 {
            remainder *= 10
            result += (remainder / multiplier).formatted(integerStyle)
            remainder %= multiplier
        }
        return result
    }
}

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case asif = "ASIF"
    case raw = "RAW"
    case sparseBundle = "UDSB"

    public var target: TargetType {
        switch self {
        case .asif: .localASIF
        case .raw: .localRAW
        case .sparseBundle: .otherImage
        }
    }

    public static func singleFile(at url: URL) -> Self? {
        [.asif, .raw].first { $0.fileExtension == url.pathExtension.lowercased() }
    }

    public var fileExtension: String {
        switch self {
        case .asif: "asif"
        case .raw: "img"
        case .sparseBundle: "sparsebundle"
        }
    }
}

public enum ImageFilesystem: String, Codable, CaseIterable, Sendable {
    case apfs = "APFS"
    case exfat = "ExFAT"
    case fat = "MS-DOS"
    case none = "None"

    public var isBasicData: Bool { self == .exfat || self == .fat }

    public func allowsImageSize(_ bytes: UInt64) -> Bool {
        isBasicData ? (256_000_000...50_000_000_000).contains(bytes) : bytes >= 128_000_000
    }

    func acceptsMountedType(_ name: String?) -> Bool {
        switch self {
        case .fat: name == "MS-DOS FAT16" || name == "MS-DOS FAT32"
        case .exfat: name == "ExFAT"
        default: false
        }
    }
}

public enum DraftError: Error, Equatable {
    case invalidSize, fractionalByte, sizeOutOfRange, invalidName, unqualifiedCombination, invalidDestination
}

public struct ImageDraft: Sendable {
    public static let maximumFilenameCharacters = Int(NAME_MAX)

    public var filename = "Untitled"
    public var volumeName = "Untitled"
    public var sizeText = "50"
    public var unit = ImageUnit.GB
    public var format = ImageFormat.asif
    public var filesystem = ImageFilesystem.apfs
    public private(set) var exactBytes: UInt64 = 50_000_000_000
    private var committedText = "50"
    private var committedUnit = ImageUnit.GB

    public init(unit: ImageUnit = .GB) {
        let minimum = UInt64(128_000_000)
        let whole = (minimum + unit.multiplier - 1) / unit.multiplier * unit.multiplier
        let bytes = max(50 * unit.multiplier, whole)
        let text = String(bytes / unit.multiplier)
        self.unit = unit
        self.committedUnit = unit
        self.exactBytes = bytes
        self.sizeText = text
        self.committedText = text
    }

    public mutating func commitSize(locale: Locale) throws {
        guard sizeText != committedText || unit != committedUnit else { return }
        let (bytes, explicitUnit) = try Self.parse(sizeText, defaultUnit: unit, locale: locale)
        unit = explicitUnit
        exactBytes = bytes
        sizeText = unit.display(bytes, locale: locale)
        committedText = sizeText
        committedUnit = unit
    }

    public mutating func changeUnit(_ newUnit: ImageUnit, locale: Locale) throws {
        try commitSize(locale: locale)
        unit = newUnit
        sizeText = unit.display(exactBytes, locale: locale)
        committedText = sizeText
        committedUnit = unit
    }

    /// Selects an exact size directly, bypassing text parsing. Unlike
    /// assigning `sizeText` and calling `commitSize`, this takes effect
    /// even when the new digits match the previously committed text
    /// under a different unit (for example 50 GiB followed by 50 GB).
    public mutating func applySize(wholeUnits: UInt64, unit: ImageUnit, locale: Locale) throws {
        let (bytes, overflow) = wholeUnits.multipliedReportingOverflow(by: unit.multiplier)
        guard !overflow, bytes > 0 else { throw DraftError.sizeOutOfRange }
        exactBytes = bytes
        self.unit = unit
        sizeText = unit.display(bytes, locale: locale)
        committedText = sizeText
        committedUnit = unit
    }

    /// Selects an exact byte count shown in `unit`, as dragging the image
    /// blank does. Like `applySize(wholeUnits:unit:locale:)`, this takes
    /// effect even when the digits match the previous text.
    public mutating func applySize(bytes: UInt64, unit: ImageUnit, locale: Locale) throws {
        guard bytes > 0 else { throw DraftError.sizeOutOfRange }
        exactBytes = bytes
        self.unit = unit
        sizeText = unit.display(bytes, locale: locale)
        committedText = sizeText
        committedUnit = unit
    }

    public var alignedBytes: UInt64 { exactBytes - exactBytes % 512 }

    public var validFilename: Bool {
        !filename.trimmingCharacters(in: .whitespaces).isEmpty && !filename.contains("/")
            && filename != "." && filename != ".."
            && !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    public var validVolumeName: Bool {
        if filesystem.isBasicData {
            return (1...11).contains(volumeName.utf8.count) &&
                volumeName.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) || $0 == 95 }
        }
        return filesystem == .none || (!volumeName.trimmingCharacters(in: .whitespaces).isEmpty
            && !volumeName.hasPrefix("-") && !volumeName.contains("/") && volumeName.utf8.count <= 255
            && !volumeName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains))
    }

    public func validateName() throws {
        guard validFilename && validVolumeName else { throw DraftError.invalidName }
    }

    public static func parse(_ text: String, defaultUnit: ImageUnit,
                             locale: Locale) throws -> (UInt64, ImageUnit) {
        guard text.utf8.count <= 100 else { throw DraftError.invalidSize }
        var input = text.trimmingCharacters(in: .whitespaces)
        let unit = ImageUnit.allCases.first { input.lowercased().hasSuffix($0.rawValue.lowercased()) }
        if let unit {
            input = String(input.dropLast(unit.rawValue.count)).trimmingCharacters(in: .whitespaces)
        }
        let chosenUnit = unit ?? defaultUnit
        let decimal = locale.decimalSeparator ?? "."
        let parts = input.components(separatedBy: decimal)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else {
            throw DraftError.invalidSize
        }
        let digits = try parts.map { part in
            try part.map { character in
                guard character.unicodeScalars.count == 1,
                      character.unicodeScalars.first?.properties.numericType == .decimal,
                      let digit = character.wholeNumberValue, digit <= 9 else {
                    throw DraftError.invalidSize
                }
                return String(digit)
            }.joined()
        }
        // Scale the fractional component separately so a large whole value
        // cannot round away a non-integral byte (e.g. 50000000000.0000000001 MB).
        guard let whole = UInt64(digits[0]) else { throw DraftError.sizeOutOfRange }
        let (wholeBytes, overflow) = whole.multipliedReportingOverflow(by: chosenUnit.multiplier)
        guard !overflow else { throw DraftError.sizeOutOfRange }
        var fraction = Decimal.zero
        if digits.count == 2 {
            guard digits[1].count <= 30,
                  let fractional = Decimal(string: "0." + digits[1], locale: Locale(identifier: "en_US_POSIX")) else {
                throw DraftError.invalidSize
            }
            var multiplicand = fractional
            var multiplier = Decimal(chosenUnit.multiplier)
            guard NSDecimalMultiply(&fraction, &multiplicand, &multiplier, .plain) == .noError else {
                throw DraftError.fractionalByte
            }
        }
        var integral = Decimal.zero
        NSDecimalRound(&integral, &fraction, 0, .plain)
        guard integral == fraction else { throw DraftError.fractionalByte }
        let (bytes, additionOverflow) = wholeBytes.addingReportingOverflow(NSDecimalNumber(decimal: integral).uint64Value)
        guard !additionOverflow, bytes > 0 else { throw DraftError.sizeOutOfRange }
        return (bytes, chosenUnit)
    }
}
