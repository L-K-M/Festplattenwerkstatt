import IOKit

internal enum MediaRegistry {
    static func registryID(for disk: DiskID) -> UInt64? {
        let media = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, disk.rawValue))
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var identity: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &identity) == KERN_SUCCESS ? identity : nil
    }
}
