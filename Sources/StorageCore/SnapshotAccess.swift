import Foundation

/// Whether a volume's snapshots can be read here, and what stops them.
/// Mirrors what `Inventory.snapshots(for:)` accepts: a volume that is
/// mounted and known to be unlocked. Each other state says what it is. A
/// state that was never observed is unknown, not locked: telling someone to
/// unlock a volume that is merely unmounted sends them looking for a problem
/// they do not have, and so does calling a mount state unknown when only the
/// lock state is.
public enum SnapshotAccess: Equatable, Sendable {
    /// Mounted and known to be unlocked.
    case readable
    /// Unmounted and known not to be locked.
    case needsMount
    /// Locked, and unmounted as well.
    case needsMountAndUnlock
    /// Locked; whether it is mounted is not known.
    case needsUnlock
    /// Whether it is mounted has not been observed.
    case mountUnknown
    /// Whether it is mounted is known, but whether it is locked is not.
    case lockUnknown

    public init(_ node: DiskNode) {
        switch (node.locked, node.detail.value?.mounted) {
        case (true, false?): self = .needsMountAndUnlock
        case (true, _): self = .needsUnlock
        case (false, true?): self = .readable
        case (false, false?): self = .needsMount
        case (false, nil), (nil, nil): self = .mountUnknown
        case (nil, _): self = .lockUnknown
        }
    }
}
