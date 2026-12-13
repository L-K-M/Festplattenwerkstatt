import Foundation
import Testing
@testable import StorageCore

private actor ProbeGate {
    private var blocked = [CheckedContinuation<Void, Never>]()
    private var holding = true
    private(set) var reads = [String]()
    private(set) var peak = 0

    func read(_ spec: ToolSpec) async throws -> Data {
        guard spec.tool == .diskutil, spec.arguments.first == "info",
              let name = spec.arguments.last else { throw ReadError.unavailable }
        reads.append(name)
        if holding {
            await withCheckedContinuation {
                blocked.append($0)
                peak = max(peak, blocked.count)
            }
        }
        throw ReadError.unavailable
    }

    func release() {
        holding = false
        blocked.forEach { $0.resume() }
        blocked.removeAll()
    }
}

struct ProbeQueueTests {
    @Test func drainsBacklogSkippingRemovedTargetsAndRereadingInvalidatedDisk() async throws {
        let gate = ProbeGate()
        let inventory = Inventory(read: { try await gate.read($0) })
        let disks = (1...128).map { DiskID("disk\($0)")! }
        for disk in disks {
            await inventory.receive(MediaEvent(kind: .appeared, disk: disk, whole: true))
        }
        var updates = await inventory.updates().makeAsyncIterator()
        let snapshot = try #require(await updates.next())
        let ids = try disks.map { disk in try #require(snapshot.nodes[disk]?.id) }
        // Pin the busy targets before building the unordered backlog.
        for id in ids.prefix(4) { await inventory.requestDetail(id) }
        for _ in 0..<100 {
            if await gate.peak == 4 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.reads.sorted() == ["disk1", "disk2", "disk3", "disk4"])
        for id in ids.dropFirst(4) { await inventory.requestDetail(id) }
        await inventory.receive(MediaEvent(kind: .changed, disk: disks[0], name: "Changed"))
        await inventory.receive(MediaEvent(kind: .disappeared, disk: disks[127]))
        await gate.release()

        for _ in 0..<200 {
            if await gate.reads.count >= 128 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.peak == 4)
        let expected = disks.dropLast().map(\.rawValue) + ["disk1"]
        #expect(await gate.reads.sorted() == expected.sorted())
    }
}
