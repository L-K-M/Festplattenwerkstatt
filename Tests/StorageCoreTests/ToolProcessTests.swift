import Darwin
import Testing
import ToolProcess

struct ToolProcessTests {
    private func run(_ command: [String], deadline: Int32) -> FPWToolResult {
        let copies = command.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        let args: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } } + [nil]
        var stdout = [UInt8](repeating: 0, count: 1_024)
        var stderr = [UInt8](repeating: 0, count: 1_024)
        return fpw_run_tool(args, deadline, true, -1, -1, &stdout, 1_024, &stderr, 1_024)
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
