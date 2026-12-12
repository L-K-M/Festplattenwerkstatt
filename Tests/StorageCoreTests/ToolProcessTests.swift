import Darwin
import Foundation
@testable import StorageCore
import Testing
import ToolProcess

struct ToolProcessTests {
    private func run(_ command: [String], deadline: Int32, lease: Int32 = -1) -> FPWToolResult {
        let copies = command.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let args: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } } + [nil]
        var stdout = [UInt8](repeating: 0, count: 1_024)
        var stderr = [UInt8](repeating: 0, count: 1_024)
        return fpw_run_tool(args, deadline, true, -1, -1, lease, nil, 0, &stdout, 1_024, &stderr, 1_024)
    }

    @Test func relaunchDetectsAnInheritedReservationWithoutReplaying() async throws {
        let folder = URL.temporaryDirectory.appending(path: "fpw-lease-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = UUID()
        var lease: JobLease? = try JobLease(job: job, folder: folder, create: true)
        let destination = folder.appending(path: "not-replayed.asif")
        let capability = CapabilityContext(build: "26A434", access: .developmentQualification)
        let plan = try ImageCreationPlan.prepare(draft: ImageDraft(), destination: destination, capability: capability)
        let journal = folder.appending(path: "operations.json")
        let record = JobRecord(id: job, verb: .createImage, started: Date(), requestedBytes: plan.requestedBytes,
                               plannedBytes: plan.logicalBytes, directoryIdentity: plan.directoryIdentity,
                               phase: .running, hasToolLease: true)
        try JSONEncoder().encode([record]).write(to: journal)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
        let reply = run(["/bin/sh", "-c", "/bin/sleep 1 >/dev/null 2>&1 &"], deadline: 2_000,
                        lease: try #require(lease?.descriptor))
        lease = nil
        #expect(reply.exit_code == 0)
        let executor = try OperationExecutor(journal: journal, capabilities: capability)
        await executor.reconcileInterruptions()
        #expect(await executor.activity().records.first?.survivingTool == true)
        await #expect(throws: JournalError.unresolved) { try await executor.submit(plan) }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(50))
            await executor.reconcileInterruptions()
            if await executor.activity().records.first?.survivingTool == false { break }
        }
        let recovered = try #require(await executor.activity().records.first)
        #expect(recovered.survivingTool == false)
        #expect(recovered.phase == .unresolved)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func drainsBothOutputStreamsAfterRetentionLimit() {
        let result = run(["/bin/sh", "-c",
                          "/usr/bin/head -c 150000 /dev/zero; /usr/bin/head -c 200000 /dev/zero >&2"], deadline: 2_000)
        #expect(result.exit_code == 0)
        #expect(result.out.count == 1_024)
        #expect(result.err.count == 1_024)
        #expect(result.out.discarded == 148_976)
        #expect(result.err.discarded == 198_976)
        #expect(!result.incomplete_output)
    }

    @Test func deadlineTerminatesReadProcess() {
        let result = run(["/bin/sleep", "2"], deadline: 50)
        #expect(result.timed_out)
        #expect(result.signal == SIGKILL)
    }

    @Test func inheritedDescriptorsHaveBoundedDrain() {
        let result = run(["/bin/sh", "-c", "/bin/sleep 3 &"], deadline: 2_000)
        #expect(result.exit_code == 0)
        #expect(result.incomplete_output)
        #expect(!result.timed_out)
    }
}
