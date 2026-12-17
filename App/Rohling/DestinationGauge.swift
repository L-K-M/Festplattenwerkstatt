import Foundation
import StorageCore
import SwiftUI

/// The volume a new image would be saved on, and its space.
struct DestinationVolume: Equatable, Sendable {
    let folder: String
    let volume: String
    let total: UInt64
    let available: UInt64

    /// Reads the volume holding `folder`. Can block on a slow volume, so
    /// call it off the main actor.
    static func read(_ folder: URL) -> DestinationVolume? {
        let keys: Set<URLResourceKey> = [.volumeLocalizedNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey, .localizedNameKey]
        guard let values = try? folder.resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        // APFS adds purgeable space to the important-usage figure. FAT and
        // ExFAT report 0 for it (a FAT32 stick with 25.2 GB free read 0), so
        // the plain figure counts there.
        let available = max(values.volumeAvailableCapacityForImportantUsage ?? 0,
                            Int64(values.volumeAvailableCapacity ?? 0))
        guard available >= 0, values.volumeAvailableCapacityForImportantUsage != nil || values.volumeAvailableCapacity != nil
        else { return nil }
        return DestinationVolume(folder: values.localizedName ?? folder.lastPathComponent,
                                 volume: values.volumeLocalizedName ?? "",
                                 total: UInt64(total), available: min(UInt64(available), UInt64(total)))
    }
}

/// A bar for the destination volume: what is in use, then the most the new
/// image can take once full. On APFS a raw image's file is full length but
/// sparse, and an ASIF's file grows, so either takes about its logical size
/// only when full; what does not fit hangs past the end, hatched, with the
/// shortfall in words.
struct DestinationGauge: View {
    let destination: DestinationVolume
    /// The image's logical size: the most its file can grow to.
    let needs: UInt64
    /// Until the Save panel picks a folder, the bar shows where it will
    /// probably open.
    var guess: Guess?

    enum Guess { case lastUsed, home }
    @Environment(\.colorSchemeContrast) private var contrast

    private static let overhang = 26.0

    var body: some View {
        let fits = needs <= destination.available
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(place).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                Text("\(DisplayBytes.short(destination.available)) available")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            bar(fits: fits)
                .frame(height: 10)
                .accessibilityHidden(true)
            if fits {
                Text("Takes about \(DisplayBytes.short(needs)) once full.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Label("Needs up to \(DisplayBytes.short(needs)), \(DisplayBytes.short(destination.available)) available",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var place: String {
        let volume = destination.volume
        switch guess {
        case .lastUsed:
            return volume.isEmpty ? String(localized: "Last used folder") : String(localized: "Last used folder, on \(volume)")
        case .home:
            return volume.isEmpty ? String(localized: "Home folder") : String(localized: "Home folder, on \(volume)")
        case nil:
            break
        }
        return volume.isEmpty ? destination.folder : String(localized: "“\(destination.folder)” on \(volume)")
    }

    private func bar(fits: Bool) -> some View {
        let total = Double(destination.total)
        let used = Double(destination.total - destination.available)
        let needs = Double(needs)
        let increased = contrast == .increased
        return Canvas { context, size in
            let width = size.width - Self.overhang
            let scale = width / total
            let track = CGRect(x: 0, y: 0, width: width, height: size.height)
            context.fill(Path(roundedRect: track, cornerRadius: 3), with: .color(.primary.opacity(0.08)))
            let usedWidth = used * scale
            context.fill(Path(roundedRect: CGRect(x: 0, y: 0, width: usedWidth, height: size.height), cornerRadius: 3),
                         with: .color(.primary.opacity(increased ? 0.45 : 0.28)))
            // The image's share, from the end of what is in use.
            let span = max(needs * scale, 2)
            let inside = min(span, width - usedWidth)
            let image = CGRect(x: usedWidth, y: 0, width: max(inside, 0), height: size.height)
            context.fill(Path(image), with: .color(Color.accentColor.opacity(0.35)))
            context.stroke(Path(image.insetBy(dx: 0.5, dy: 0.5)), with: .color(Color.accentColor), lineWidth: 1)
            if !fits {
                // What does not fit hangs past the end of the volume.
                let over = CGRect(x: width, y: 0, width: min(span - inside, Self.overhang), height: size.height)
                context.drawLayer { layer in
                    layer.clip(to: Path(over))
                    var hatch = Path()
                    var x = over.minX - over.height
                    while x < over.maxX {
                        hatch.move(to: CGPoint(x: x, y: over.maxY))
                        hatch.addLine(to: CGPoint(x: x + over.height, y: over.minY))
                        x += 3.5
                    }
                    layer.stroke(hatch, with: .color(.red), lineWidth: 1)
                }
                context.stroke(Path(over.insetBy(dx: 0.5, dy: 0.5)), with: .color(.red), lineWidth: 1)
            }
            context.stroke(Path(roundedRect: track.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3),
                           with: .color(.primary.opacity(increased ? 0.6 : 0.25)), lineWidth: 1)
        }
    }
}
