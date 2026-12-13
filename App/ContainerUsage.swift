import StorageCore
import SwiftUI

/// One APFS container drawn the way people think about it: each volume's
/// consumption as its own segment, then space nobody can attribute to a
/// listed volume, then the free space all volumes share.
struct ContainerUsage: View {
    let capacity: SharedCapacity
    let volumes: [DiskNode]
    let selected: AttachmentID
    let name: (DiskNode) -> String
    let select: (AttachmentID) -> Void

    /// System colors that stay distinct in both appearances. Red and gray are
    /// left out: red reads as a warning and gray marks unattributed space.
    private static let palette: [Color] = [.blue, .purple, .orange, .teal, .pink, .indigo, .green, .yellow, .brown, .mint, .cyan]

    private struct Segment: Identifiable {
        let id: String
        let bytes: UInt64
        let color: Color
        let dimmed: Bool
    }

    private var total: UInt64 { capacity.ceiling ?? 0 }
    private var volumeBytes: UInt64 { volumes.reduce(0) { $0 &+ ($1.used ?? 0) } }

    /// Container overhead and anything else between the volumes' own use and
    /// the shared free figure. Unknown when either side is unknown.
    private var otherBytes: UInt64? {
        guard let free = capacity.free, total >= free else { return nil }
        let allocated = total - free
        return allocated > volumeBytes ? allocated - volumeBytes : 0
    }

    private var focusesVolume: Bool { volumes.contains { $0.id == selected } }

    private func color(at index: Int) -> Color { Self.palette[index % Self.palette.count] }

    private var segments: [Segment] {
        var result = volumes.enumerated().compactMap { index, volume -> Segment? in
            guard let used = volume.used, used > 0 else { return nil }
            return Segment(id: volume.disk.rawValue, bytes: used, color: color(at: index),
                           dimmed: focusesVolume && volume.id != selected)
        }
        if let other = otherBytes, other > 0 {
            result.append(Segment(id: "other", bytes: other, color: .gray, dimmed: focusesVolume))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if total > 0 {
                bar
                    .frame(height: 14)
                    .accessibilityHidden(true)
            }
            legend
            Text(capacity.isCurrent
                 ? "Read from the APFS container at \(capacity.readAt.formatted(date: .omitted, time: .standard))."
                 : "Last known from the APFS container at \(capacity.readAt.formatted(date: .abbreviated, time: .standard)). Refresh to check again.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var bar: some View {
        let segments = self.segments
        let total = Double(self.total)
        return Canvas { context, size in
            var x = 0.0
            for segment in segments where x < size.width {
                let width = min(Double(segment.bytes) / total * size.width, size.width - x)
                // A one-point gap separates neighbours without a border on every segment.
                let drawn = width >= 3 ? width - 1 : width
                context.fill(Path(CGRect(x: x, y: 0, width: drawn, height: size.height)),
                             with: .color(segment.color.opacity(segment.dimmed ? 0.35 : 1)))
                x += width
            }
        }
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private var legend: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
            ForEach(Array(volumes.enumerated()), id: \.element.id) { index, volume in
                GridRow {
                    swatch(color(at: index))
                    if volume.id == selected {
                        Text(name(volume)).fontWeight(.semibold)
                    } else {
                        Button(name(volume)) { select(volume.id) }
                            .buttonStyle(.link)
                            .help("Select this volume")
                    }
                    Text(volume.used.map(DisplayBytes.short) ?? String(localized: "Unavailable"))
                        .gridColumnAlignment(.trailing)
                    Text(limits(for: volume) ?? "").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if let other = otherBytes, other > 0 {
                GridRow {
                    swatch(.gray)
                    Text("Other")
                        .help("Container metadata and space not attributed to a listed volume")
                    Text(DisplayBytes.short(other))
                    Text("")
                }
                .accessibilityElement(children: .combine)
            }
            GridRow {
                RoundedRectangle(cornerRadius: 2).fill(.quaternary).frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text("Shared Free Space")
                Text(capacity.free.map(DisplayBytes.short) ?? String(localized: "Unavailable"))
                Text("")
            }
            .accessibilityElement(children: .combine)
        }
        .font(.callout)
        .monospacedDigit()
    }

    private func swatch(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
    }

    private func limits(for volume: DiskNode) -> String? {
        var parts: [String] = []
        if let quota = volume.quota, quota > 0 { parts.append(String(localized: "Quota \(DisplayBytes.short(quota))")) }
        if let reserve = volume.reserve, reserve > 0 { parts.append(String(localized: "Reserve \(DisplayBytes.short(reserve))")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
