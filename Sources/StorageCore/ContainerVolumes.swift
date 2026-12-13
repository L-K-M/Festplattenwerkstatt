extension InventorySnapshot {
    /// Group UUIDs can repeat on cloned media. Always resolve membership
    /// through the selected attachment and its container first.
    public func relatedVolumes(for selection: AttachmentID) -> [DiskNode] {
        guard let selected = node(selection) else { return [] }
        let container: DiskID
        switch selected.kind {
        case .container:
            container = selected.disk
        case .volume:
            guard let owner = selected.container, let group = selected.volumeGroup,
                  !group.isEmpty, nodes[owner]?.kind == .container else { return [] }
            container = owner
        default:
            return []
        }
        return nodes.values.filter { candidate in
            candidate.kind == .volume && candidate.container == container &&
                candidate.id != selection &&
                (selected.kind == .container || candidate.volumeGroup == selected.volumeGroup)
        }.sorted { $0.disk < $1.disk }
    }
}

extension SharedCapacity {
    /// Omit the breakdown when observations are incomplete or disagree.
    public func unattributedBytes(among volumes: [DiskNode]) -> UInt64? {
        guard let ceiling, let free, free <= ceiling else { return nil }
        var remaining = ceiling - free
        for volume in volumes {
            guard volume.container == container, let used = volume.used, used <= remaining else { return nil }
            remaining -= used
        }
        return remaining
    }
}
