import StorageCore
import SwiftUI

/// Plate colours: eight that stay apart from each other on screen and in
/// print, four light (orange, yellow, green, cyan) and four dark (red, blue,
/// purple, black). A band pairs one of each. The face of a plate is always
/// white, like a real one, so a drive looks the same in both appearances
/// and on its printed label.
enum PlatePalette {
    static let colours: [Color] = [
        Color(red: 0.74, green: 0.10, blue: 0.12),
        Color(red: 0.96, green: 0.55, blue: 0.10),
        Color(red: 0.98, green: 0.83, blue: 0.15),
        Color(red: 0.45, green: 0.80, blue: 0.36),
        Color(red: 0.38, green: 0.80, blue: 0.90),
        Color(red: 0.12, green: 0.30, blue: 0.78),
        Color(red: 0.45, green: 0.20, blue: 0.70),
        Color(red: 0.12, green: 0.12, blue: 0.14),
    ]

    static func colour(_ index: Int) -> Color { colours[index % colours.count] }
}

/// A drive's number plate: a two-colour band with its stripe pattern, then
/// the code. 16 pt tall in lists; larger on the inspector and on labels.
struct PlateView: View {
    let plate: DevicePlate
    var height = 16.0
    var dimmed = false

    var body: some View {
        HStack(spacing: 0) {
            PlateBand(plate: plate)
                .frame(width: height * 0.75)
            Text(plate.code)
                .font(.system(size: height * 0.66, weight: .semibold, design: .monospaced))
                .tracking(height * 0.03)
                .foregroundStyle(Color(white: 0.08))
                .padding(.horizontal, height * 0.3)
                .fixedSize()
        }
        .frame(height: height)
        .background(Color(white: 0.98))
        .clipShape(RoundedRectangle(cornerRadius: height * 0.2))
        .overlay {
            RoundedRectangle(cornerRadius: height * 0.2)
                .strokeBorder(Color.black.opacity(0.4), lineWidth: max(0.5, height / 28))
        }
        .opacity(dimmed ? 0.45 : 1)
        .accessibilityElement()
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(Text("Plate \(plate.spoken)"))
    }
}

/// The band at a plate's left end: two colours in one of four patterns, so
/// two plates differ even for someone who cannot tell the colours apart.
struct PlateBand: View {
    let plate: DevicePlate

    var body: some View {
        Canvas { context, size in
            let first = PlatePalette.colour(plate.first)
            let second = PlatePalette.colour(plate.second)
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(first))
            var shape = Path()
            switch plate.pattern {
            case .split:
                shape.addRect(CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2))
            case .bars:
                shape.addRect(CGRect(x: 0, y: size.height / 3, width: size.width, height: size.height / 3))
            case .diagonal:
                let step = size.height / 2
                var x = -size.height
                while x < size.width {
                    shape.move(to: CGPoint(x: x, y: size.height))
                    shape.addLine(to: CGPoint(x: x + size.height, y: 0))
                    shape.addLine(to: CGPoint(x: x + size.height + step / 2, y: 0))
                    shape.addLine(to: CGPoint(x: x + step / 2, y: size.height))
                    shape.closeSubpath()
                    x += step
                }
            case .chevron:
                shape.move(to: CGPoint(x: 0, y: size.height * 0.15))
                shape.addLine(to: CGPoint(x: size.width / 2, y: size.height * 0.55))
                shape.addLine(to: CGPoint(x: size.width, y: size.height * 0.15))
                shape.addLine(to: CGPoint(x: size.width, y: size.height * 0.55))
                shape.addLine(to: CGPoint(x: size.width / 2, y: size.height * 0.95))
                shape.addLine(to: CGPoint(x: 0, y: size.height * 0.55))
                shape.closeSubpath()
            }
            context.clip(to: Path(rect))
            context.fill(shape, with: .color(second))
            var seam = Path()
            seam.move(to: CGPoint(x: size.width, y: 0))
            seam.addLine(to: CGPoint(x: size.width, y: size.height))
            context.stroke(seam, with: .color(.black.opacity(0.35)), lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }
}

extension PlateState {
    /// Why a drive has no plate, in words, or nil when it has one or its
    /// identity has not been read yet.
    func explanation(in snapshot: InventorySnapshot) -> String? {
        switch self {
        case .plate, .unread:
            return nil
        case .noSerial:
            return String(localized: "No plate: this drive reports no serial number, so nothing permanent tells it apart. Use its USB port and partitions to identify it.")
        case .placeholderSerial:
            return String(localized: "No plate: this drive reports a placeholder serial number that other drives can share. Use its USB port and partitions to identify it.")
        case let .sharedSerial(others):
            let names = others.compactMap { snapshot.nodes[$0] }
                .map(snapshot.nameAndIdentifier)
                .formatted(.list(type: .and))
            return String(localized: "No plate: \(names) reports the same model and serial number. Unplug one of them before changing either.")
        }
    }
}

extension DeviceIdentity {
    /// Where the plate comes from, in words.
    var origin: String {
        switch source {
        case .storage: String(localized: "Drive serial number ending in \(serialSuffix)")
        case .usb: String(localized: "USB serial number ending in \(serialSuffix)")
        }
    }
}

extension InventorySnapshot {
    /// A drive's name with its BSD name, “SanDisk 3.2Gen1 (disk4)”, or the
    /// BSD name alone while it has no other.
    func nameAndIdentifier(for node: DiskNode) -> String {
        let name = displayName(for: node)
        return name == node.disk.rawValue ? name : "\(name) (\(node.disk.rawValue))"
    }
}
