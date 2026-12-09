import Darwin
import Foundation

public enum StorageVerb: String, Codable, Sendable, CaseIterable {
    case inspect, createImage, attachReadOnly, attachWritable, mount, unmount, eject
    case verifyVolume, verifyAPFSContainer, verifyPartitionMap, unlock, repairVolume
    case addVolume, renameVolume, deleteVolume, eraseVolume, eraseDevice, partition, resizeContainer
    case snapshots, deleteSnapshot, imageFromFolder, imageFromDevice, convertImage, resizeImage, restore, raid
}

public enum CapabilityStatus: String, Codable, Sendable {
    case qualified, unsupported, untested
}

public enum AccessPath: String, Codable, Sendable {
    case shellStandard, shellAdministrator, developmentQualification, distributionStandard, distributionAdministrator
}

public enum TargetType: String, Codable, Sendable {
    case inventory, localASIF, externalMedia, startupDisk, otherImage
}

public struct CapabilityContext: Sendable {
    public let build: String
    public let access: AccessPath

    public init(build: String, access: AccessPath) {
        self.build = build
        self.access = access
    }

    public static func localApp(allowDevelopmentOperations: Bool) -> Self {
        // Administrator is the built-in macOS group with GID 80.
        let groupCount = getgroups(0, nil)
        var administrator = getgid() == 80
        if groupCount > 0 && groupCount <= 1_024 {
            var groupIDs = [gid_t](repeating: 0, count: Int(groupCount))
            let count = getgroups(groupCount, &groupIDs)
            if count > 0 { administrator = administrator || groupIDs.prefix(Int(count)).contains(80) }
        }
        if administrator, allowDevelopmentOperations, getuid() != 0, getuid() == geteuid() {
            return current(access: .developmentQualification)
        }
        return current(access: administrator ? .distributionAdministrator : .distributionStandard)
    }

    public static func current(access: AccessPath) -> Self {
        var count = 0
        guard sysctlbyname("kern.osversion", nil, &count, nil, 0) == 0, (1...128).contains(count) else {
            return Self(build: "", access: access)
        }
        var buffer = [UInt8](repeating: 0, count: count)
        let status = sysctlbyname("kern.osversion", &buffer, &count, nil, 0)
        return Self(build: status == 0 ? String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self) : "", access: access)
    }

    public func status(for verb: StorageVerb, target: TargetType) -> CapabilityStatus {
        if verb == .inspect { return build == "26A434" ? .qualified : .untested }
        if target == .startupDisk, verb != .snapshots { return .unsupported }
        guard build == "26A434", target == .localASIF else { return .untested }
        // Shell entries record disposable-harness evidence. The app only uses
        // the distribution access paths constructed above, so a shell
        // "qualified" entry never enables an app command by itself.
        switch (verb, access) {
        case (.createImage, .developmentQualification), (.attachReadOnly, .developmentQualification), (.verifyAPFSContainer, .developmentQualification):
            // Developer qualification uses a private stage and exclusive publication.
            return .qualified
        case (.verifyAPFSContainer, .shellAdministrator),
             (.createImage, .shellAdministrator), (.verifyVolume, .shellAdministrator),
             (.addVolume, .shellAdministrator), (.attachWritable, .shellAdministrator),
             (.eject, .shellAdministrator),
             (.createImage, .shellStandard), (.verifyVolume, .shellStandard),
             (.addVolume, .shellStandard), (.attachWritable, .shellStandard), (.eject, .shellStandard),
             (.renameVolume, .shellAdministrator), (.renameVolume, .shellStandard),
             (.repairVolume, .shellAdministrator), (.repairVolume, .shellStandard),
             (.deleteVolume, .shellAdministrator), (.deleteVolume, .shellStandard):
            // Evidence applies only to the controlled fixture harness.
            return .qualified
        default:
            return .untested
        }
    }
}
