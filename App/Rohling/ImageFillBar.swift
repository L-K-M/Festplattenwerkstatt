import StorageCore
import SwiftUI

/// An image file as measured, in the blank's materials: the outline is the
/// logical size, the glass is the file's length and the solid part is the
/// space it takes on disk. A part too small to see at this scale is drawn
/// as a sliver so it is never missing.
struct ImageFillBar: View {
    let logical: UInt64
    let fileLength: UInt64
    let allocated: UInt64?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    enum Part { case logical, file, disk }

    var body: some View {
        let logical = Double(max(logical, 1))
        let file = Double(fileLength)
        let disk = allocated.map { Double($0) }
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        Canvas { context, size in
            let outline = CGRect(origin: .zero, size: size)
            let shape = Path(roundedRect: outline, cornerRadius: 4)
            context.fill(shape, with: .color(Color.accentColor.opacity(dark ? 0.1 : 0.06)))
            context.drawLayer { layer in
                layer.clip(to: shape)
                func width(_ bytes: Double) -> Double { bytes > 0 ? max(min(bytes / logical, 1) * size.width, 2.5) : 0 }
                layer.fill(Path(CGRect(x: 0, y: 0, width: width(file), height: size.height)),
                           with: .color(Self.colour(.file)))
                if let disk {
                    layer.fill(Path(CGRect(x: 0, y: 0, width: width(disk), height: size.height)),
                               with: .color(Self.colour(.disk)))
                }
            }
            context.stroke(Path(roundedRect: outline.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 4),
                           with: .color(Self.colour(.logical)), lineWidth: increased ? 1.75 : 1.25)
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    static func colour(_ part: Part) -> Color {
        switch part {
        case .logical: Color.accentColor.opacity(0.85)
        case .file: Color.accentColor.opacity(0.3)
        case .disk: Color.accentColor.opacity(0.75)
        }
    }

    /// The room a swatch takes, for rows without one, so labels line up.
    static var swatchSpace: some View { Color.clear.frame(width: 10, height: 10).accessibilityHidden(true) }

    /// A key beside a grid row, matching the bar.
    static func swatch(_ part: Part) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(part == .logical ? Color.clear : colour(part))
            .strokeBorder(part == .logical ? colour(.logical) : .clear, lineWidth: 1.25)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}
