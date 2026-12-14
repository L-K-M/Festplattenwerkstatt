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
    /// Off when the disk map above already draws this container.
    var showsBar = true

    private struct Segment: Identifiable {
        let id: String
        let bytes: UInt64
        let color: Color
        let dimmed: Bool
    }

    private var total: UInt64 { capacity.ceiling ?? 0 }
    private var otherBytes: UInt64? { capacity.unattributedBytes(among: volumes) }

    private var focusesVolume: Bool { volumes.contains { $0.id == selected } }

    private func color(at index: Int) -> Color { CutawayPalette.volume(at: index) }

    private var segments: [Segment] {
        var result = volumes.enumerated().compactMap { index, volume -> Segment? in
            // A mounted snapshot's blocks are counted in its volume.
            guard !volume.isMountedSnapshot, let used = volume.used, used > 0 else { return nil }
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
            if showsBar, total > 0, otherBytes != nil {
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
                    if volume.isMountedSnapshot {
                        // Drawn nowhere: its blocks are its volume's.
                        RoundedRectangle(cornerRadius: 2).strokeBorder(.secondary, lineWidth: 1)
                            .frame(width: 10, height: 10).accessibilityHidden(true)
                    } else {
                        swatch(color(at: index))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        if volume.id == selected {
                            Text(name(volume)).fontWeight(.semibold)
                        } else {
                            Button(name(volume)) { select(volume.id) }
                                .buttonStyle(.link)
                                .help("Select this volume")
                        }
                        if name(volume) != volume.disk.rawValue {
                            Text(volume.disk.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Group {
                        if volume.isMountedSnapshot {
                            Text("In its volume")
                                .foregroundStyle(.secondary)
                                .help("A mounted snapshot shares its volume’s space and is counted there.")
                        } else {
                            Text(volume.used.map(DisplayBytes.short) ?? String(localized: "Unavailable"))
                        }
                    }
                    .gridColumnAlignment(.trailing)
                    Text(limits(for: volume) ?? "").foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint(volume.isMountedSnapshot
                    ? Text("A mounted snapshot shares its volume’s space and is counted there.") : Text(""))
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
