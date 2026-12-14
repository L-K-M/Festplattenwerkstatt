import StorageCore
import SwiftUI

/// The disk map in an operation's preview. Sizes here must not mislead, so
/// it is drawn at true scale with the loupe off, even for slivers. The
/// parts the operation affects are hatched and outlined; the preview's text
/// names each of them.
struct CutawayPreview: View {
    let model: CutawayModel
    /// Item or row identifiers, as in ``CutawayRenderer/Style/affected``.
    let affected: Set<String>
    /// What VoiceOver reads for the drawing: the affected objects by name.
    let summary: String
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let style = CutawayRenderer.Style(dark: colorScheme == .dark, active: true, focused: false,
                                          increasedContrast: contrast == .increased, affected: affected,
                                          caption: String(localized: "Drawn to scale. Hatched parts are affected."))
        let model = self.model
        Canvas { context, size in
            // A still drawing: the layout comes from the size it is given.
            let motion = CutawayMotion.still(model, width: size.width - 2 * CutawayMetrics.margin)
            CutawayRenderer(motion: motion, style: style).draw(&context, size: size)
        }
        .frame(height: CutawayMetrics.height(unfold: model.detail == nil ? 0 : 1))
        .padding(.horizontal, -CutawayMetrics.margin)
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(String(localized: "Disk map of \(model.device.title), drawn to scale"))
        .accessibilityValue(summary)
    }
}

extension CutawayPreview {
    /// A preview drawn around `target`, or nil when its device cannot be
    /// drawn to scale. `marked` lists what to hatch: a whole device or
    /// container marks its entire row. `named` lists everything affected,
    /// for VoiceOver.
    init?(target disk: DiskID, marking marked: [DiskID], naming named: [DiskID], snapshot: InventorySnapshot) {
        guard let node = snapshot.nodes[disk], let model = CutawayModel(node: node, snapshot: snapshot) else { return nil }
        // A map with nothing hatched under a caption about hatching would
        // mislead; the preview's text then speaks for itself.
        let drawn = Set([model.device.id] + model.device.items.map(\.id)
            + (model.detail.map { [$0.id] + $0.items.map(\.id) } ?? []))
        guard !drawn.isDisjoint(with: marked.map(\.rawValue)) else { return nil }
        let names = named.compactMap { snapshot.nodes[$0] }.map { node in
            // A synthesized container carries its drive's name; call it what it is.
            let name = node.kind == .container ? String(localized: "APFS Container") : snapshot.displayName(for: node)
            return name == node.disk.rawValue ? name : "\(name) (\(node.disk.rawValue))"
        }
        self.init(model: model, affected: Set(marked.map(\.rawValue)),
                  summary: String(localized: "Affected: \(names.formatted(.list(type: .and)))"))
    }
}
