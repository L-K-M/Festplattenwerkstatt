import Foundation
import Testing
@testable import StorageCore

private actor ProbeGate {
    private var blocked: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var holding = true
    private(set) var reads = [String]()
    private(set) var peak = 0

    func read(_ spec: ToolSpec) async throws -> Data {
        guard spec.tool == .diskutil, spec.arguments.first == "info",
              let name = spec.arguments.last else { throw ReadError.unavailable }
        reads.append(name)
        if holding {
            await withCheckedContinuation {
                blocked[name, default: []].append($0)
                peak = max(peak, blocked.values.reduce(0) { $0 + $1.count })
            }
        }
        throw ReadError.unavailable
    }

    func release() {
        holding = false
        for continuations in blocked.values { continuations.forEach { $0.resume() } }
        blocked.removeAll()
    }

    /// Finishes one blocked read for `name`, leaving the others blocked.
    func releaseOne(_ name: String) {
        guard var continuations = blocked[name], !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
        blocked[name] = continuations.isEmpty ? nil : continuations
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

    /// Windows pass the selection's ancestor path first. With every slot
    /// pinned, the queue must dispatch in that request order rather than
    /// in hash order, so the inspector's primary fields settle first.
    @Test func dispatchesQueuedDetailsInRequestOrder() async throws {
        let gate = ProbeGate()
        let inventory = Inventory(read: { try await gate.read($0) })
        let disks = (1...7).map { DiskID("disk\($0)")! }
        for disk in disks {
            await inventory.receive(MediaEvent(kind: .appeared, disk: disk, whole: true))
        }
        var updates = await inventory.updates().makeAsyncIterator()
        let snapshot = try #require(await updates.next())
        let ids = try disks.map { disk in try #require(snapshot.nodes[disk]?.id) }
        for id in ids.prefix(4) { await inventory.requestDetail(id) }
        for _ in 0..<100 {
            if await gate.reads.count == 4 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.reads.count == 4)
        // Queue the rest in a scrambled order: disk7, disk5, disk6.
        await inventory.requestDetail(ids[6])
        await inventory.requestDetail(ids[4])
        await inventory.requestDetail(ids[5])

        // Free exactly one slot at a time. Each newly started read must be
        // the head of the request queue, and releasing it in turn must not
        // overtake the remaining order.
        await gate.releaseOne("disk1")
        for expected in ["disk7", "disk5", "disk6"] {
            var started = false
            for _ in 0..<100 {
                if await gate.reads.last == expected { started = true; break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let reads = await gate.reads
            #expect(started, "\(expected) should start next; reads so far: \(reads)")
            await gate.releaseOne(expected)
        }
        await gate.release()
    }
}
