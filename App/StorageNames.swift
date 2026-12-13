import StorageCore
import SwiftUI

/// Names people recognise for partition types, maps and storage roles.
/// The raw `diskutil` value stays available as help text.
enum StorageNames {
    /// A readable name for a content hint, or nil when the hint is unknown
    /// and should be shown exactly as reported.
    static func content(_ raw: String?) -> String? {
        switch raw {
        case "GUID_partition_scheme": String(localized: "GUID Partition Table")
        case "FDisk_partition_scheme": String(localized: "Master Boot Record")
        case "Apple_partition_scheme": String(localized: "Apple Partition Map")
        case "Apple_APFS_Container": String(localized: "APFS Container")
        case "Apple_APFS": String(localized: "APFS Physical Store")
        case "Apple_APFS_Recovery": String(localized: "APFS Recovery")
        case "Apple_APFS_ISC": String(localized: "iBoot System Container")
        case "EFI": String(localized: "EFI System Partition")
        case "Apple_HFS": String(localized: "Mac OS Extended")
        case "Apple_HFSX": String(localized: "Mac OS Extended (Case-sensitive)")
        case "Apple_Boot": String(localized: "Apple Boot")
        case "Apple_CoreStorage": String(localized: "Core Storage")
        case "Apple_Free", "Free Space": String(localized: "Free Space")
        case "Microsoft Basic Data": String(localized: "Microsoft Basic Data")
        case "Microsoft Reserved": String(localized: "Microsoft Reserved")
        case "Windows_FAT_32", "DOS_FAT_32": String(localized: "MS-DOS (FAT32)")
        case "Windows_FAT_16", "DOS_FAT_16": String(localized: "MS-DOS (FAT16)")
        case "Windows_FAT_12", "DOS_FAT_12": String(localized: "MS-DOS (FAT12)")
        case "Windows_NTFS": String(localized: "Windows NTFS or ExFAT")
        case "Linux Filesystem", "Linux": String(localized: "Linux File System")
        case "Linux Swap", "Linux_Swap": String(localized: "Linux Swap")
        default: nil
        }
    }

    /// The readable name when one is known, otherwise the reported value.
    static func describe(_ raw: String?) -> String? {
        content(raw) ?? raw
    }
}

extension DisplayBytes {
    /// A size the way Finder's Get Info shows it: the rounded figure people
    /// compare, followed by the exact byte count this app guarantees.
    static func readable(_ size: UInt64) -> String {
        guard size >= 1_000 else { return exact(size) }
        return String(localized: "\(short(size)) (\(exact(size)))")
    }
}
