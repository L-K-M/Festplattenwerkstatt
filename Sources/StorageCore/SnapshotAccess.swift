import Foundation

/// Whether a volume's snapshots can be read here, and what stops them.
/// Mirrors what `Inventory.snapshots(for:)` accepts: a volume that is
/// mounted and known to be unlocked. A state that was never observed is
/// unknown, not locked: telling someone to unlock a volume that is merely
/// unmounted, or whose lock state was never read, sends them looking for a
/// problem they do not have.
public enum SnapshotAccess: Equatable, Sendable {
    /// Mounted and known to be unlocked.
    case readable
    /// Unmounted and not locked.
    case needsMount
    /// Locked.
    case needsUnlock
    /// The mount state or the lock state has not been observed.
    case unknown

    public init(_ node: DiskNode) {
        if node.locked == true {
            self = .needsUnlock
        } else if node.locked == false, let mounted = node.detail.value?.mounted {
            self = mounted ? .readable : .needsMount
        } else {
            self = .unknown
        }
    }
}
