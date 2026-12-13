import AppKit
import StorageCore
import SwiftUI

/// Keep AppKit's selection and disclosure state local to one disk window.
/// A row represents an attachment generation, never just a reusable BSD name.
struct DiskOutline: NSViewRepresentable {
    let snapshot: InventorySnapshot
    let roots: [DiskCategory: [DiskNode]]
    let children: [DiskID: [DiskNode]]
    let visible: Set<DiskID>?
    @Binding var expanded: Set<AttachmentID>
    @Binding var selection: AttachmentID?
    let openDisk: (AttachmentID) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let tree = Tree()
        let column = NSTableColumn(identifier: .init("disk"))
        column.resizingMask = .autoresizingMask
        tree.addTableColumn(column)
        tree.outlineTableColumn = column
        tree.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tree.headerView = nil
        tree.style = .sourceList
        tree.backgroundColor = .clear
        tree.indentationPerLevel = 14
        tree.floatsGroupRows = false
        tree.setAccessibilityIdentifier("disk-outline")
        tree.delegate = context.coordinator
        tree.dataSource = context.coordinator
        tree.target = context.coordinator
        tree.doubleAction = #selector(Coordinator.openRow(_:))
        scroll.documentView = tree
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tree = scroll.documentView as? Tree else { return }
        context.coordinator.update(self, tree: tree)
    }

    private enum Key: Hashable {
        case group(DiskCategory)
        case disk(AttachmentID)
    }

    private final class Item: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        var id: AttachmentID? {
            guard case let .disk(id) = key else { return nil }
            return id
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        private var parent: DiskOutline
        private var items: [Key: Item] = [:]
        private var groups: [Key] = []
        private var children: [Key: [Key]] = [:]
        private var applying = false
        private var previousSelection: AttachmentID?
        private var previousExpansion: Set<AttachmentID> = []

        init(_ parent: DiskOutline) { self.parent = parent }

        fileprivate func update(_ next: DiskOutline, tree: Tree) {
            let selectionChanged = previousSelection != next.selection
            let clearedFilter = parent.visible != nil && next.visible == nil
            previousSelection = next.selection
            parent = next
            applying = true
            defer { applying = false }
            var branches: [Key: [Key]] = [:]
            var order: [Key] = []
            func keys(_ nodes: [DiskNode]) -> [Key] {
                nodes.compactMap { node in
                    if next.visible?.contains(node.disk) == false { return nil }
                    return .disk(node.id)
                }
            }
            for category in DiskCategory.allCases {
                let roots = keys(next.roots[category, default: []])
                if !roots.isEmpty {
                    order.append(.group(category))
                    branches[.group(category)] = roots
                }
            }
            for (disk, nodes) in next.children where next.visible?.contains(disk) != false {
                if let node = next.snapshot.nodes[disk] {
                    branches[.disk(node.id)] = keys(nodes)
                }
            }
            let changed = order != groups || branches != children
            if changed {
                groups = order
                children = branches
                let all = Set(order + branches.values.flatMap { $0 })
                items = Dictionary(uniqueKeysWithValues: all.map { ($0, items[$0] ?? Item($0)) })
                tree.reloadData()
                for key in groups {
                    if let item = items[key] { tree.expandItem(item) }
                }
            }
            // Only expand visible branches. Parents are always encountered
            // before children, even if a hot-plug delivered them out of order.
            let expanded = next.expanded
            if changed || expanded != previousExpansion {
                previousExpansion = expanded
                var row = 0
                while row < tree.numberOfRows {
                    if let item = tree.item(atRow: row) as? Item, let id = item.id,
                       tree.isExpandable(item), expanded.contains(id) != tree.isItemExpanded(item) {
                        if expanded.contains(id) { tree.expandItem(item) }
                        else { tree.collapseItem(item) }
                    }
                    row += 1
                }
            }
            // Detail probes update only onscreen cells, without disturbing
            // the field editor, selection or scroll position.
            // Include rows AppKit has prepared just outside the visible area.
            if !changed {
                tree.enumerateAvailableRowViews { rowView, row in
                    if let cell = rowView.view(atColumn: 0) as? GroupCell,
                       case let .group(category) = (tree.item(atRow: row) as? Item)?.key {
                        cell.configure(category, members: next.roots[category, default: []])
                    } else if let cell = rowView.view(atColumn: 0) as? DiskCell,
                       let id = (tree.item(atRow: row) as? Item)?.id, let node = next.snapshot.node(id) {
                        cell.configure(node, in: next.snapshot)
                    }
                }
            }
            let target = next.selection.flatMap { items[.disk($0)] }.map { tree.row(forItem: $0) } ?? -1
            // A filtered-out or disconnected target must never highlight a different row.
            tree.allowsEmptySelection = target < 0
            if target != tree.selectedRow {
                if target < 0 { tree.deselectAll(nil) }
                else {
                    tree.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
                }
            }
            if target >= 0 && (selectionChanged || clearedFilter) { tree.scrollRowToVisible(target) }
        }

        private func rows(_ item: Any?) -> [Key] {
            guard let item = item as? Item else { return groups }
            return children[item.key, default: []]
        }

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            rows(item).count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            // The item table is built from this exact set of child keys.
            let key = rows(item)[index]
            return items[key] ?? Item(key)
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !rows(item).isEmpty
        }
        func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
            (item as? Item)?.id == nil
        }
        func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
            (item as? Item)?.id != nil
        }
        func outlineView(_ outlineView: NSOutlineView, shouldCollapseItem item: Any) -> Bool {
            (item as? Item)?.id != nil
        }
        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            (item as? Item)?.id == nil ? 24 : 39
        }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let item = item as? Item else { return nil }
            switch item.key {
            case .group(let category):
                let cell = outlineView.makeView(withIdentifier: GroupCell.key, owner: nil) as? GroupCell ?? GroupCell()
                cell.configure(category, members: parent.roots[category, default: []])
                return cell
            case .disk(let id):
                guard let node = parent.snapshot.node(id) else { return nil }
                let cell = outlineView.makeView(withIdentifier: DiskCell.key, owner: nil) as? DiskCell ?? DiskCell()
                cell.configure(node, in: parent.snapshot)
                return cell
            }
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard !applying, let tree = notification.object as? Tree, tree.selectedRow >= 0,
                  let item = tree.item(atRow: tree.selectedRow) as? Item, let id = item.id else { return }
            parent.selection = id
        }
        func outlineViewItemDidExpand(_ notification: Notification) {
            if !applying, let id = (notification.userInfo?["NSObject"] as? Item)?.id {
                parent.expanded.insert(id)
            }
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            if !applying, let id = (notification.userInfo?["NSObject"] as? Item)?.id {
                parent.expanded.remove(id)
            }
        }
        @objc func openRow(_ tree: NSOutlineView) {
            guard tree.clickedRow >= 0, let id = (tree.item(atRow: tree.clickedRow) as? Item)?.id,
                  parent.snapshot.node(id) != nil else { return }
            parent.openDisk(id)
        }
        fileprivate func menu(for row: Int, tree: Tree) -> NSMenu? {
            guard row >= 0, let id = (tree.item(atRow: row) as? Item)?.id,
                  let node = parent.snapshot.node(id) else { return nil }
            let menu = NSMenu()
            func add(_ title: String, action: Selector) {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = node.id
            }
            add(String(localized: "Open in New Window"), action: #selector(open(_:)))
            menu.addItem(.separator())
            add(String(localized: "Copy Device Identifier"), action: #selector(copyID(_:)))
            add(String(localized: "Copy Name"), action: #selector(copyName(_:)))
            return menu
        }
        private func node(_ item: NSMenuItem) -> DiskNode? {
            guard let id = item.representedObject as? AttachmentID else { return nil }
            return parent.snapshot.node(id)
        }
        @objc private func open(_ item: NSMenuItem) {
            if let node = node(item) { parent.openDisk(node.id) }
        }
        @objc private func copyID(_ item: NSMenuItem) {
            if let node = node(item) { DiskClipboard.copy(node.disk.rawValue) }
        }
        @objc private func copyName(_ item: NSMenuItem) {
            if let node = node(item) { DiskClipboard.copy(parent.snapshot.displayName(for: node)) }
        }
    }

    fileprivate final class Tree: NSOutlineView {
        override func menu(for event: NSEvent) -> NSMenu? {
            // Keyboard and VoiceOver requests carry no pointer location.
            let pointer = [.rightMouseDown, .leftMouseDown, .otherMouseDown].contains(event.type)
            let row = pointer ? row(at: convert(event.locationInWindow, from: nil)) : selectedRow
            return (delegate as? Coordinator)?.menu(for: row, tree: self)
        }
    }
}

private final class DiskCell: NSTableCellView {
    static let key = NSUserInterfaceItemIdentifier("disk-cell")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.key
        imageView = icon
        textField = name
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        detail.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        for label in [name, detail] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [name, detail])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 1
        for view in [icon, labels] {
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            labels.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateColors() }
    }
    private func updateColors() {
        let selected = backgroundStyle == .emphasized
        icon.contentTintColor = selected ? .alternateSelectedControlTextColor : .controlAccentColor
        name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
        detail.textColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
    }

    func configure(_ node: DiskNode, in snapshot: InventorySnapshot) {
        let title = snapshot.displayName(for: node)
        let caption = snapshot.subtitle(for: node)
        name.stringValue = title
        detail.stringValue = caption ?? ""
        detail.isHidden = caption == nil
        icon.image = NSImage(systemSymbolName: snapshot.symbol(for: node), accessibilityDescription: nil)
        toolTip = [title, caption].compactMap { $0 }.joined(separator: "\n")
        setAccessibilityIdentifier(node.disk.rawValue)
        setAccessibilityLabel(title)
        setAccessibilityValue([node.kind.displayName, caption].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Source-list group header: category title leading, a quiet count and
/// capacity summary trailing so sparse lists still advertise their extent.
private final class GroupCell: NSTableCellView {
    static let key = NSUserInterfaceItemIdentifier("group-cell")
    private let title = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.key
        textField = title
        title.font = .preferredFont(forTextStyle: .subheadline, options: [:])
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        summary.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingHead
        summary.setContentCompressionResistancePriority(.required, for: .horizontal)
        summary.setContentHuggingPriority(.required, for: .horizontal)
        for label in [title, summary] {
            addSubview(label)
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: summary.leadingAnchor, constant: -8),
            summary.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            summary.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }

    func configure(_ category: DiskCategory, members: [DiskNode]) {
        title.stringValue = category.title
        var parts = [members.count.formatted()]
        if let total = Self.capacity(of: members), total > 0 {
            parts.append(DisplayBytes.short(total))
        }
        summary.stringValue = parts.joined(separator: " · ")
        setAccessibilityLabel("\(category.title), \(summary.stringValue)")
    }

    private static func capacity(of members: [DiskNode]) -> UInt64? {
        var total: UInt64 = 0
        for member in members {
            guard let bytes = member.size, bytes <= UInt64.max - total else { return nil }
            total += bytes
        }
        return total
    }
}
