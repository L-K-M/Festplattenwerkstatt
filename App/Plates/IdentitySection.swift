import StorageCore
import SwiftUI

/// A physical drive's plate, where it comes from or why there is none, and
/// a side-by-side comparison with any visible drive of the same model and
/// capacity, the facts that differ first.
struct IdentitySection: View {
    let node: DiskNode
    let snapshot: InventorySnapshot
    let plates: [DiskID: PlateState]
    let select: (AttachmentID) -> Void

    var body: some View {
        let state = plates[node.disk] ?? .unread
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("Identity").font(.headline).accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                GridRow {
                    Text("Plate").foregroundStyle(.secondary)
                    if let plate = state.plate {
                        PlateView(plate: plate, height: 20)
                    } else {
                        Text(state == .unread ? String(localized: "Reading…") : String(localized: "Not assigned"))
                    }
                }
                if case let .observed(identity) = node.identity {
                    GridRow {
                        Text("From").foregroundStyle(.secondary)
                        Text(identity.origin).textSelection(.enabled)
                    }
                }
            }
            if let why = state.explanation(in: snapshot) {
                Label(why, systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if state.plate != nil {
                Text("A plate is a reminder, not proof. Before changing a drive, check the serial number and volumes in the preview.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(snapshot.lookalikes(of: node)) { other in
                LookalikeComparison(node: node, other: other, snapshot: snapshot, plates: plates, select: select)
            }
        }
    }
}

/// Two drives of the same model and capacity, side by side.
struct LookalikeComparison: View {
    let node: DiskNode
    let other: DiskNode
    let snapshot: InventorySnapshot
    let plates: [DiskID: PlateState]
    let select: (AttachmentID) -> Void

    struct Row: Identifiable {
        let id: String
        let name: String
        let mine: String
        let theirs: String
        /// Whether this fact identifies the hardware rather than describing
        /// what is on it today.
        let verified: Bool
        var differs: Bool { mine != theirs }
    }

    var body: some View {
        let rows = self.rows
        let toldApart = snapshot.distinguishes(node, from: other)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Same model and capacity as")
                    .font(.subheadline.weight(.semibold))
                Button(other.disk.rawValue) { select(other.id) }
                    .buttonStyle(.link)
                    .help("Select the other drive")
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("")
                    Text("This Drive")
                    Text(other.disk.rawValue)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    GridRow {
                        Text(row.name).foregroundStyle(.secondary)
                        Text(row.mine).fontWeight(row.differs ? .semibold : .regular)
                        Text(row.theirs).fontWeight(row.differs ? .semibold : .regular)
                    }
                    .foregroundStyle(row.differs ? .primary : .secondary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(row.name)
                    .accessibilityValue(row.differs
                        ? String(localized: "This drive \(row.mine), \(other.disk.rawValue) \(row.theirs)")
                        : String(localized: "Both \(row.mine)"))
                }
            }
            .font(.callout)
            .monospacedDigit()
            if toldApart {
                Text("The serial numbers or USB ports tell these drives apart. A USB location changes when a drive is moved.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Nothing verified tells these drives apart. Unplug one of them before changing either.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    /// Facts that differ come first; hardware identity before what is on
    /// the drive today.
    private var rows: [Row] {
        func plate(_ disk: DiskID) -> String { plates[disk]?.plate?.code ?? String(localized: "Not assigned") }
        func serial(_ node: DiskNode) -> String {
            if case let .observed(identity) = node.identity { return "…" + identity.serialSuffix }
            return String(localized: "Not reported")
        }
        func port(_ node: DiskNode) -> String {
            node.detail.value?.usbPort.map { String(format: "0x%08X", $0) } ?? "—"
        }
        func uuid(_ node: DiskNode) -> String {
            node.displayedMediaUUID.map { String($0.prefix(8)) + "…" } ?? "—"
        }
        /// Each partition by name, or the volumes inside it.
        func contents(_ node: DiskNode) -> String {
            let parts = snapshot.nodes.values.filter { $0.parent == node.disk && $0.kind == .partition }.sorted { $0.disk < $1.disk }
            let names = parts.flatMap { part -> [String] in
                let inside = snapshot.nodes.values
                    .filter { $0.kind == .volume && !$0.isMountedSnapshot && snapshot.ancestors(of: $0).contains { $0.disk == part.disk } }
                    .sorted { $0.disk < $1.disk }
                    .map { snapshot.displayName(for: $0) }
                return inside.isEmpty ? [snapshot.displayName(for: part)] : inside
            }
            return names.isEmpty ? String(localized: "None") : names.joined(separator: ", ")
        }
        let all = [
            Row(id: "plate", name: String(localized: "Plate"), mine: plate(node.disk), theirs: plate(other.disk), verified: true),
            Row(id: "serial", name: String(localized: "Serial Number"), mine: serial(node), theirs: serial(other), verified: true),
            Row(id: "port", name: String(localized: "USB Location"), mine: port(node), theirs: port(other), verified: true),
            Row(id: "uuid", name: String(localized: "Partition Map UUID"), mine: uuid(node), theirs: uuid(other), verified: false),
            Row(id: "contents", name: String(localized: "Partitions and Volumes"), mine: contents(node), theirs: contents(other), verified: false),
            Row(id: "capacity", name: String(localized: "Capacity"), mine: node.size.map(DisplayBytes.short) ?? "—",
                theirs: other.size.map(DisplayBytes.short) ?? "—", verified: false),
        ]
        return all.filter { $0.differs && $0.verified } + all.filter { $0.differs && !$0.verified } + all.filter { !$0.differs }
    }
}
