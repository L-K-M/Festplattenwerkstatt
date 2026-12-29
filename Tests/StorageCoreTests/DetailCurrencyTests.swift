import Foundation
import Testing
@testable import StorageCore

/// Counts `diskutil info` reads and answers them with a small plist, so a
/// detail probe can succeed and be observed.
private actor CountingDetailProbe {
    private(set) var infoReads = 0
    var mount = "/Volumes/Ready"

    func read(_ spec: ToolSpec) async throws -> Data {
        guard spec.tool == .diskutil, spec.arguments.count == 3,
              spec.arguments[0] == "info", spec.arguments[1] == "-plist" else {
            throw ReadError.unavailable
        }
        infoReads += 1
        let response = try PropertyListSerialization.data(
            fromPropertyList: ["DeviceIdentifier": spec.arguments[2], "VolumeName": "Ready", "MountPoint": mount],
            format: .binary, options: 0
        )
        return response
    }

    func waitForReads(_ count: Int) async throws {
        for _ in 0..<200 {
            if await infoReads >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }
}

struct DetailCurrencyTests {
    private let disk = DiskID("disk43")!

    private func waitForObserved(_ id: AttachmentID, in inventory: Inventory) async throws {
        for _ in 0..<200 {
            var updates = await inventory.updates().makeAsyncIterator()
            if let snapshot = await updates.next(), let node = snapshot.node(id), case .observed = node.detail {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }

    @Test func eachEventPublishesExactlyOneSnapshotRevision() async throws {
        let inventory = Inventory(read: { _ in throw ReadError.unavailable })
        var updates = await inventory.updates().makeAsyncIterator()
        #expect(await updates.next()?.revision == 0)
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        // The receive publishes once; the debounced refresh probes have not
        // run yet, so the buffered snapshot carries exactly one new revision.
        let published = try #require(await updates.next())
        #expect(published.revision == 1)
        #expect(published.nodes[disk] != nil)
    }

    @Test func secondManualRefreshWithinDebounceBumpsNothingVisibleButEventsStillPublish() async throws {
        let inventory = Inventory(read: { _ in throw ReadError.unavailable })
        await inventory.refresh()
        // Queued already: the generation is bumped but no redundant revision is
        // published. A fresh watcher sees the current snapshot's revision.
        await inventory.refresh()
        var updates = await inventory.updates().makeAsyncIterator()
        #expect(try #require(await updates.next()).revision == 1)
        // An accepted media event still publishes its own changes once.
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        let published = try #require(await updates.next())
        #expect(published.revision == 2)
        #expect(published.nodes[disk] != nil)
    }

    @Test func forcedRefreshReprobesACurrentDetail() async throws {
        let probe = CountingDetailProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let id = try #require(await updates.next()?.nodes[disk]?.id)

        await inventory.requestDetail(id)
        try await waitForObserved(id, in: inventory)
        try await probe.waitForReads(1)
        // An automatic repeat stays deduplicated…
        await inventory.requestDetail(id)
        try await Task.sleep(for: .milliseconds(150))
        #expect(await probe.infoReads == 1)
        // …but an explicit refresh re-reads even a current fact.
        await inventory.refreshDetail(id)
        try await probe.waitForReads(2)
        #expect(await probe.infoReads == 2)
    }

    @Test func forcedRefreshWhileProbeInFlightRequeuesExactlyOnce() async throws {
        let probe = GatedProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let id = try #require(await updates.next()?.nodes[disk]?.id)

        await inventory.requestDetail(id)
        try await probe.waitForReads(1)
        // The probe is in flight: the forced refresh invalidates it instead of
        // stacking another probe.
        await inventory.refreshDetail(id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await probe.infoReads == 1)
        await probe.release()
        // The finished probe re-queues exactly one follow-up read.
        try await probe.waitForReads(2)
        await probe.release()
        try await Task.sleep(for: .milliseconds(200))
        #expect(await probe.infoReads == 2)
    }

    @Test func currentObservedDetailIsNotReprobedUntilTheMountChanges() async throws {
        let probe = CountingDetailProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let id = try #require(await updates.next()?.nodes[disk]?.id)

        await inventory.requestDetail(id)
        try await waitForObserved(id, in: inventory)
        try await probe.waitForReads(1)
        #expect(await probe.infoReads == 1)

        // Repeated requests while the fact is current start no probe, not even
        // one queued behind the finished one.
        await inventory.requestDetail(id)
        await inventory.requestDetail(id)
        // An unrelated hot-plug event does not re-probe the requested node.
        await inventory.receive(MediaEvent(kind: .appeared, disk: DiskID("disk44")!, registryEntry: 44, whole: true))
        try await Task.sleep(for: .milliseconds(150))
        #expect(await probe.infoReads == 1)

        // An event that changes the node's own mount does.
        await inventory.receive(MediaEvent(kind: .changed, disk: disk, registryEntry: 43, whole: true,
                                           mountPoint: "/Volumes/Other", mountable: true))
        try await probe.waitForReads(2)
        try await waitForObserved(id, in: inventory)
        #expect(await probe.infoReads == 2)

        // An explicit retry forces one more probe for a current fact.
        await inventory.retryDetail(id)
        try await probe.waitForReads(3)
        #expect(await probe.infoReads == 3)
    }

    @Test func repeatedRequestsDuringOneProbeStartOnlyOneProbe() async throws {
        let probe = GatedProbe()
        let inventory = Inventory(read: { try await probe.read($0) })
        await inventory.receive(MediaEvent(kind: .appeared, disk: disk, registryEntry: 43, whole: true))
        var updates = await inventory.updates().makeAsyncIterator()
        let id = try #require(await updates.next()?.nodes[disk]?.id)

        await inventory.requestDetail(id)
        await inventory.requestDetail(id)
        await inventory.requestDetail(id)
        try await probe.waitForReads(1)
        await probe.release()
        try await Task.sleep(for: .milliseconds(200))
        // The repeats arrived while one probe was in flight and queued
        // nothing behind it.
        #expect(await probe.infoReads == 1)
    }
}

/// Holds every `diskutil info` read until released, counting entries.
private actor GatedProbe {
    private var blocked: [CheckedContinuation<Void, Never>] = []
    private(set) var infoReads = 0

    func read(_ spec: ToolSpec) async throws -> Data {
        // Only a per-node diskutil info; the bulk hdiutil info is not one.
        guard spec.tool == .diskutil, spec.arguments.count == 3,
              spec.arguments[0] == "info", spec.arguments[1] == "-plist" else { throw ReadError.unavailable }
        infoReads += 1
        await withCheckedContinuation { blocked.append($0) }
        throw ReadError.unavailable
    }

    func release() {
        blocked.forEach { $0.resume() }
        blocked.removeAll()
    }

    func waitForReads(_ count: Int) async throws {
        for _ in 0..<200 {
            if await infoReads >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ReadError.unavailable
    }
}
