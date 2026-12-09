import Foundation
import ToolProcess

public enum SystemTool: String, Sendable {
    case diskutil = "/usr/sbin/diskutil"
    case hdiutil = "/usr/bin/hdiutil"
    case fsckAPFS = "/sbin/fsck_apfs"
}

public struct ToolResult: Sendable {
    public let stdout: Data
    public let stderr: Data
    public let discardedStdout: UInt64
    public let discardedStderr: UInt64
    public let exitCode: Int32
    public let signal: Int32
    public let pid: Int32
    public let systemError: Int32
    public let timedOut: Bool
    public let incompleteOutput: Bool

    public var succeeded: Bool {
        exitCode == 0 && systemError == 0 && signal == 0 && !timedOut && !incompleteOutput
    }

    public func plist() throws -> Data {
        guard succeeded else { throw ReadError.unavailable }
        guard discardedStdout == 0 else { throw ReadError.oversized }
        return stdout
    }
}

public struct ToolSpec: Sendable {
    public let tool: SystemTool
    public let arguments: [String]
    public let deadlineMilliseconds: Int32
    public let interruptible: Bool
    /// Upper bound on retained stdout. Bulk discovery reads raise it; per-node
    /// detail reads keep a small buffer so a launch does not allocate 8 MB per
    /// probe. Reaching the bound marks the output truncated.
    public let maximumOutputBytes: Int

    public init(_ tool: SystemTool, _ arguments: [String], milliseconds: Int32 = 5_000,
                interruptible: Bool = true, maximumOutputBytes: Int = 1024 * 1024) {
        self.tool = tool
        self.arguments = arguments
        self.deadlineMilliseconds = milliseconds
        self.interruptible = interruptible
        self.maximumOutputBytes = max(1, maximumOutputBytes)
    }

    public func run() async -> ToolResult {
        await run(inheriting: nil, as: nil)
    }

    func run(inheriting source: Int32?, as child: Int32?) async -> ToolResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runBlocking(source: source, child: child))
            }
        }
    }

    private func runBlocking(source: Int32?, child: Int32?) -> ToolResult {
        let strings = [tool.rawValue] + arguments
        let copies = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        guard !strings.contains(where: { $0.utf8.contains(0) }), copies.allSatisfy({ $0 != nil }) else {
            return ToolResult(stdout: Data(), stderr: Data(), discardedStdout: 0, discardedStderr: 0,
                              exitCode: -1, signal: 0, pid: 0, systemError: EINVAL, timedOut: false, incompleteOutput: false)
        }
        let argv: [UnsafePointer<CChar>?] = copies.map { $0.map { UnsafePointer($0) } } + [nil]
        var out = Data(count: maximumOutputBytes)
        var err = Data(count: 64 * 1024)
        let result = out.withUnsafeMutableBytes { outBuffer in
            err.withUnsafeMutableBytes { errBuffer in
                fpw_run_tool(argv, deadlineMilliseconds, interruptible, source ?? -1, child ?? -1,
                             outBuffer.bindMemory(to: UInt8.self).baseAddress, outBuffer.count,
                             errBuffer.bindMemory(to: UInt8.self).baseAddress, errBuffer.count)
            }
        }
        out.count = result.out.count
        err.count = result.err.count
        return ToolResult(stdout: out, stderr: err, discardedStdout: result.out.discarded,
                          discardedStderr: result.err.discarded, exitCode: result.exit_code, signal: result.signal,
                          pid: result.pid, systemError: result.error, timedOut: result.timed_out,
                          incompleteOutput: result.incomplete_output)
    }
}
