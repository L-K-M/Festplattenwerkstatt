import Foundation

/// Ephemeral input, separate from the preview, command line and journal.
/// The private pipe is filled before spawning. Never provide an empty line
/// or rely on an interactive password prompt.
public struct ImagePassphrase: Sendable, CustomStringConvertible, CustomReflectable {
    let bytes: [UInt8]

    public init(_ text: String) throws {
        guard (1...255).contains(text.utf8.count),
              !text.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 }) else {
            throw ReadError.unavailable
        }
        bytes = Array(text.utf8)
    }

    public var description: String { "<private>" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
