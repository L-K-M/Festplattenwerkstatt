import Foundation
import OSLog

public struct MediaEvent: Sendable {
    public enum Kind: Sendable { case appeared, changed, disappeared }
    public let kind: Kind
    public let disk: DiskID
    public let registryEntry: UInt64?
    public let whole: Bool
    public let name: String?
    public let size: UInt64?
    public let mountPoint: String?
    public let mountable: Bool?
    public let transport: String?
    public let internalMedia: Bool?

    public init(kind: Kind, disk: DiskID, registryEntry: UInt64? = nil, whole: Bool = false,
                name: String? = nil, size: UInt64? = nil, mountPoint: String? = nil,
                mountable: Bool? = nil, transport: String? = nil, internalMedia: Bool? = nil) {
        self.kind = kind
        self.disk = disk
        self.registryEntry = registryEntry
        self.whole = whole
        self.name = name
        self.size = size
        self.mountPoint = mountPoint
        self.mountable = mountable
        self.transport = transport
        self.internalMedia = internalMedia
    }
}

public actor Inventory {
    typealias Reader = @Sendable (ToolSpec) async throws -> Data
    private let read: Reader
    private let clock = OSSignposter(subsystem: "ch.lkm.Festplattenwerkstatt", category: "Inventory")
    private var snapshot = InventorySnapshot()
    private var watchers: [UUID: AsyncStream<InventorySnapshot>.Continuation] = [:]
    private var events: [DiskID: MediaEvent] = [:]
    private var removed: Set<DiskID> = []
    private var eventRevision: UInt64 = 0
    private enum Probe: CaseIterable {
        case disks, containers, groups, images

        var spec: ToolSpec {
            switch self {
            case .disks: ToolSpec(.diskutil, ["list", "-plist"])
            case .containers: ToolSpec(.diskutil, ["apfs", "list", "-plist"])
            case .groups: ToolSpec(.diskutil, ["apfs", "listVolumeGroups", "-plist"])
            case .images: ToolSpec(.hdiutil, ["info", "-plist"])
            }
        }
    }

    private struct Scan {
        var generation: UInt64 = 0
        var finished: Set<Probe> = []
        var disks: [DiskID: DiskNode]?
        var containers: PlistDecoder.APFS?
        var groups: [DiskID: String]?
        var images: [ImageAttachment]?
    }

    private var scan = Scan()
    private var activeProbes: Set<Probe> = []
    private var refreshQueued = false
    private var details: [AttachmentID: Task<Void, Never>] = [:]
    private var invalidatedDetails: Set<AttachmentID> = []
    // First in, first out: windows pass the selection's ancestor path
    // first, so the inspector's primary fields are read before its
    // peripheral siblings instead of in hash order.
    private var queuedDetails: [AttachmentID] = []
    private var requestedDetails: Set<AttachmentID> = []
    /// The mount revision a node's detail was last observed at. A fact observed
    /// for the current revision is current; anything else is re-probed.
    private var observedAtMountRevision: [AttachmentID: UInt64] = [:]

    public init() {
        self.read = { try await $0.run().plist() }
    }

    init(read: @escaping Reader) { self.read = read }

    public func updates() -> AsyncStream<InventorySnapshot> {
        let token = UUID()
        let (stream, continuation) = AsyncStream<InventorySnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeWatcher(token) }
        }
        watchers[token] = continuation
        continuation.yield(snapshot)
        return stream
    }

    private func removeWatcher(_ token: UUID) { watchers[token] = nil }

    private func publish() {
        snapshot.revision += 1
        for watcher in watchers.values { watcher.yield(snapshot) }
    }

    public func receive(_ event: MediaEvent) {
        let interval = clock.beginInterval("Arbitration event")
        defer { clock.endInterval("Arbitration event", interval) }
        clock.emitEvent("Disk Arbitration event")
        // A description change can lack a registry entry. The live generation
        // retains its last known identity across such partial callbacks.
        let liveRegistry = snapshot.nodes[event.disk]?.id.registryEntry
        if event.kind == .disappeared, let old = event.registryEntry,
           let live = liveRegistry, old != live { return }
        eventRevision += 1
        if event.kind == .disappeared {
            retire(event.disk)
        } else {
            if let old = liveRegistry, let new = event.registryEntry, old != new {
                retire(event.disk)
            }
            removed.remove(event.disk)
            events[event.disk] = event
            var node = snapshot.nodes[event.disk] ?? DiskNode(
                id: AttachmentID(disk: event.disk, registryEntry: event.registryEntry),
                kind: event.whole ? .device : .partition,
                name: event.name
            )
            if node.id.registryEntry == nil, let registry = event.registryEntry {
                node = copy(node, with: AttachmentID(disk: event.disk, generation: node.id.generation,
                                                     registryEntry: registry))
            }
            apply(event, to: &node)
            readIdentity(of: &node)
            snapshot.nodes[event.disk] = node
            if details[node.id] != nil { invalidatedDetails.insert(node.id) }
            if requestedDetails.contains(node.id) {
                requestDetail(node.id)
            }
        }
        scheduleRefresh()
        // Every accepted event publishes its own changes exactly once, whether
        // or not a debounced refresh was already queued.
        publish()
    }

    private func retire(_ disk: DiskID) {
        var retired: Set<DiskID> = [disk]
        var added = true
        while added {
            let priorCount = retired.count
            for node in snapshot.nodes.values {
                if node.parent.map(retired.contains) == true || node.stores.contains(where: retired.contains) {
                    retired.insert(node.disk)
                }
            }
            added = retired.count != priorCount
        }
        for id in retired {
            removed.insert(id)
            events[id] = nil
            if let node = snapshot.nodes.removeValue(forKey: id) {
                requestedDetails.remove(node.id)
                queuedDetails.removeAll { $0 == node.id }
                observedAtMountRevision[node.id] = nil
            }
            snapshot.capacities[id] = nil
        }
        snapshot.images.removeAll { !$0.entities.allSatisfy { !retired.contains($0) } }
    }

    private func apply(_ event: MediaEvent, to node: inout DiskNode) {
        if event.kind == .changed || node.detail.value?.mountPoint != event.mountPoint { node.mountRevision += 1 }
        // An event downgrades the detail to last-known below, so the observed
        // fact is no longer current for this mount revision.
        observedAtMountRevision[node.id] = nil
        if let name = event.name, !name.isEmpty { node.name = name }
        node.size = node.size ?? event.size
        if let old = node.detail.value {
            var detail = old
            detail.volumeSpace = nil
            detail.mountPoint = event.mountPoint
            if event.mountable == true { detail.mounted = event.mountPoint != nil }
            detail.transport = event.transport ?? detail.transport
            detail.internalMedia = event.internalMedia ?? detail.internalMedia
            let observedAt: Date
            switch node.detail {
            case let .observed(_, at), let .lastKnown(_, at): observedAt = at
            case .pending, .unavailable: observedAt = Date()
            }
            node.detail = .lastKnown(detail, observedAt)
        } else {
            var detail = DiskDetail(disk: node.disk)
            detail.mountPoint = event.mountPoint
            if event.mountable == true { detail.mounted = event.mountPoint != nil }
            detail.transport = event.transport
            detail.internalMedia = event.internalMedia
            node.detail = .lastKnown(detail, Date())
        }
    }

    public func refresh() {
        // A manual refresh while one is still queued supersedes the running
        // scan (the generation is bumped) but publishes no redundant revision.
        if scheduleRefresh() { publish() }
    }

    /// Bumps the scan generation and, unless a refresh is already queued,
    /// schedules the debounced probe run. Returns whether this call scheduled
    /// one; the caller publishes only when it did.
    @discardableResult
    private func scheduleRefresh() -> Bool {
        scan = Scan(generation: scan.generation &+ 1)
        guard !refreshQueued else { return false }
        refreshQueued = true
        snapshot.refreshing = true
        Task {
            try? await Task.sleep(for: .milliseconds(90))
            refreshQueued = false
            for probe in Probe.allCases { start(probe) }
        }
        return true
    }

    // At most one outstanding read per source. A blocked APFS read must
    // not prevent fast list or image reads for a newer attachment.
    private func start(_ probe: Probe) {
        guard !refreshQueued, !scan.finished.contains(probe), activeProbes.insert(probe).inserted else { return }
        let generation = scan.generation
        Task {
            let interval = clock.beginInterval("Inventory probe")
            let data = try? await read(probe.spec)
            clock.endInterval("Inventory probe", interval)
            activeProbes.remove(probe)
            guard generation == scan.generation else {
                start(probe)
                return
            }
            scan.finished.insert(probe)
            switch probe {
            case .disks:
                scan.disks = data.flatMap { try? PlistDecoder.list($0) }
            case .containers:
                scan.containers = data.flatMap { try? PlistDecoder.apfs($0) }
            case .groups:
                scan.groups = data.flatMap { try? PlistDecoder.volumeGroups($0) }
            case .images:
                scan.images = data.flatMap { try? PlistDecoder.attachments($0) }
                if let images = scan.images { snapshot.images = images; publish() }
            }
            guard scan.finished.contains(.disks) else { return }
            snapshot.refreshing = scan.finished.count < Probe.allCases.count
            applyBulk(list: scan.disks, apfs: scan.containers, groups: scan.groups, images: scan.images)
        }
    }

    private func applyBulk(list: [DiskID: DiskNode]?, apfs: PlistDecoder.APFS?,
                           groups: [DiskID: String]?, images: [ImageAttachment]?) {
        var next = list ?? snapshot.nodes
        if let apfs {
            next = apfs.overlay(on: next)
            snapshot.capacities = apfs.capacities.filter { !removed.contains($0.key) }
        } else {
            for id in snapshot.capacities.keys { snapshot.capacities[id]?.isCurrent = false }
            for node in snapshot.nodes.values where node.kind == .container || node.container != nil {
                next[node.disk] = node
            }
        }
        for id in events.keys where next[id] == nil { next[id] = snapshot.nodes[id] }
        for id in next.keys {
            guard !removed.contains(id), var node = next[id] else {
                next[id] = nil
                continue
            }
            if let old = snapshot.nodes[id] {
                node = copy(node, with: old.id)
                node.detail = old.detail
                node.mountRevision = old.mountRevision
                if let name = old.detail.value?.name, node.name == node.disk.rawValue { node.name = name }
            }
            if let name = events[id]?.name, !name.isEmpty { node.name = name }
            if let old = snapshot.nodes[id], old.id == node.id { node.identity = old.identity }
            readIdentity(of: &node)
            if let groups { node.volumeGroup = groups[id] }
            else { node.volumeGroup = snapshot.nodes[id]?.volumeGroup }
            next[id] = node
        }
        snapshot.nodes = next
        if let images { snapshot.images = images }
        snapshot.scanning = false
        if !snapshot.refreshing {
            snapshot.incomplete = list == nil || apfs == nil || groups == nil || images == nil
            if !snapshot.incomplete { snapshot.readAt = Date() }
        }
        publish()
    }

    /// Reads a whole device's identity once per attachment, so its plate is
    /// there as soon as its row is.
    private func readIdentity(of node: inout DiskNode) {
        guard node.kind == .device, node.parent == nil, node.identity == .unread, node.id.registryEntry != nil else { return }
        node.identity = MediaRegistry.identity(for: node.id)
    }

    private func copy(_ node: DiskNode, with id: AttachmentID) -> DiskNode {
        var result = node
        result.id = id
        return result
    }

    public func formattingOptions() async throws -> [FilesystemPersonality] {
        try PlistDecoder.filesystems(await read(ToolSpec(.diskutil, ["listFilesystems", "-plist"])))
    }

    public func resizeLimits(for id: AttachmentID) async throws -> ResizeLimits {
        guard snapshot.node(id)?.kind == .container else { throw ReadError.unavailable }
        let epoch = eventRevision
        let data = try await read(ToolSpec(.diskutil, ["apfs", "resizeContainer", id.disk.rawValue, "limits", "-plist"]))
        guard eventRevision == epoch, snapshot.node(id)?.kind == .container else { throw ReadError.mismatchedIdentity }
        return try PlistDecoder.resizeLimits(data)
    }

    public func snapshots(for id: AttachmentID) async throws -> [VolumeSnapshot] {
        guard let node = snapshot.node(id), node.kind == .volume, node.container != nil,
              node.locked == false, node.detail.value?.mounted == true else { throw ReadError.unavailable }
        let data = try await read(ToolSpec(.diskutil, ["apfs", "listSnapshots", "-plist", id.disk.rawValue]))
        guard let current = snapshot.node(id), current.kind == .volume, current.locked == false,
              current.mountRevision == node.mountRevision, current.detail.value?.mounted == true else {
            throw ReadError.mismatchedIdentity
        }
        return try PlistDecoder.snapshots(data)
    }

    public func requestDetail(_ id: AttachmentID) {
        guard let node = snapshot.node(id) else { return }
        requestedDetails.insert(id)
        // A probe already in flight covers the request.
        if details[id] != nil { return }
        // A fact observed for this attachment generation and mount revision is
        // current. Re-requesting it — for example when the selection's sibling
        // list changes on every inventory revision — must not start a probe.
        if case .observed = node.detail, observedAtMountRevision[id] == node.mountRevision {
            return
        }
        if !queuedDetails.contains(id) { queuedDetails.append(id) }
        pumpDetails()
    }

    /// Forces a fresh detail probe even when the current fact looks up to date.
    public func retryDetail(_ id: AttachmentID) {
        observedAtMountRevision[id] = nil
        requestDetail(id)
    }

    /// An explicit refresh of one node's details: facts can change without a
    /// media event, so a manual refresh must re-read even a current fact. A
    /// probe already in flight is invalidated — its reply is discarded and the
    /// probe re-queued exactly once — rather than stacked.
    public func refreshDetail(_ id: AttachmentID) {
        guard snapshot.node(id) != nil else { return }
        if details[id] != nil {
            invalidatedDetails.insert(id)
            return
        }
        observedAtMountRevision[id] = nil
        requestDetail(id)
    }

    private func pumpDetails() {
        // While all slots are occupied, enqueue at the tail. Leave
        // requests for busy attachments pending until their reads finish.
        while details.count < 4, let index = queuedDetails.firstIndex(where: { details[$0] == nil }) {
            let id = queuedDetails.remove(at: index)
            guard let node = snapshot.node(id) else { continue }
            details[id] = Task {
                let data = try? await read(ToolSpec(.diskutil, ["info", "-plist", id.disk.rawValue]))
                var detail = data.flatMap { try? PlistDecoder.detail($0) }
                if node.kind == .device, detail?.transport == "USB",
                   let bridge = MediaRegistry.usbBridge(for: node.id) {
                    detail?.usbPort = bridge.port
                    detail?.usbProduct = bridge.product
                    if let serial = bridge.serial, !serial.isEmpty {
                        detail?.bridgeSerialSuffix = String(serial.suffix(8))
                    }
                }
                finishDetail(detail, id: node.id)
            }
        }
    }

    private func finishDetail(_ detail: DiskDetail?, id: AttachmentID) {
        details[id] = nil
        let wasInvalidated = invalidatedDetails.remove(id) != nil
        defer { pumpDetails() }
        guard var node = snapshot.node(id) else { return }
        if wasInvalidated {
            if !queuedDetails.contains(node.id) { queuedDetails.append(node.id) }
            return
        }
        if let detail, detail.disk == id.disk {
            if node.detail.value?.mountPoint != detail.mountPoint || node.detail.value?.mounted != detail.mounted {
                node.mountRevision += 1
            }
            node.detail = .observed(detail, Date())
            observedAtMountRevision[id] = node.mountRevision
            if let name = detail.name { node.name = name }
            node.size = node.size ?? detail.size
        } else if case let .observed(value, time) = node.detail {
            node.detail = .lastKnown(value, time)
            observedAtMountRevision[id] = nil
        } else if node.detail.value == nil {
            node.detail = .unavailable
            observedAtMountRevision[id] = nil
        }
        snapshot.nodes[id.disk] = node
        publish()
    }
}
