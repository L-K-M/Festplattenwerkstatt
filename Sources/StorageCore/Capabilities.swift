import Darwin
import Foundation
import Security

public enum StorageVerb: String, Codable, Sendable, CaseIterable {
    case createEncryptedImage, openEncryptedImage, encryptCopy, verifyWithoutSnapshots
    case inspect, createImage, attachReadOnly, attachWritable, mount, unmount, eject
    case verifyVolume, verifyAPFSContainer, verifyPartitionMap, unlock, repairVolume
    case addVolume, renameVolume, deleteVolume, eraseVolume, eraseDevice, partition, resizeContainer
    case snapshots, deleteSnapshot, imageFromFolder, imageFromDevice, convertImage, resizeImage, restore, raid
}

public enum CapabilityStatus: String, Codable, Sendable {
    case qualified, unsupported, untested
}

public enum AccessPath: String, Codable, Sendable {
    case developmentStandard
    case shellStandard, shellAdministrator, developmentQualification, distributionStandard, distributionAdministrator
}

public enum TargetType: String, Codable, Sendable {
    case inventory, localASIF, localRAW, externalMedia, startupDisk, otherImage
}

public struct CapabilityContext: Sendable {
    public let build: String
    public let access: AccessPath

    public init(build: String, access: AccessPath) {
        self.build = build
        self.access = access
    }

    public var supportsImageJobs: Bool {
        switch build {
        case "26A434": access == .developmentQualification || access == .developmentStandard
        case "26B131": access == .developmentQualification
        default: false
        }
    }

    public func canCreate(_ format: ImageFormat, filesystem: ImageFilesystem) -> Bool {
        guard supportsImageJobs, status(for: .createImage, target: format.target) == .qualified else { return false }
        if filesystem.isBasicData { return access == .developmentQualification && format == .raw }
        return format == .asif || format == .raw
    }

    /// Whether this process carries the Apple Development signature for team
    /// 293A48LC7B. The About panel reports it next to the signing path.
    public static var hasDevelopmentSignature: Bool {
        #if arch(arm64)
        let rule = """
        anchor apple generic and certificate leaf[subject.OU] = "293A48LC7B" and \
        certificate leaf[field.1.2.840.113635.100.6.1.12] exists and identifier "ch.lkm.Festplattenwerkstatt"
        """
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        #else
        return false
        #endif
    }

    public static func localApp() -> Self {
        // Administrator is the built-in macOS group with GID 80.
        let groupCount = getgroups(0, nil)
        var administrator = getgid() == 80
        if groupCount > 0 && groupCount <= 1_024 {
            var groupIDs = [gid_t](repeating: 0, count: Int(groupCount))
            let count = getgroups(groupCount, &groupIDs)
            guard count == groupCount else { return current(access: .distributionStandard) }
            administrator = administrator || groupIDs.prefix(Int(count)).contains(80)
        }
        if getuid() != 0, getuid() == geteuid(), (1...1_024).contains(groupCount), hasDevelopmentSignature {
            return current(access: administrator ? .developmentQualification : .developmentStandard)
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
        if verb == .inspect {
            if build == "26A434" { return .qualified }
            return supportsImageJobs && (target == .localASIF || target == .localRAW) ? .qualified : .untested
        }
        if target == .startupDisk, verb != .snapshots { return .unsupported }
        // The MacBook Pro run covers the signed administrator image path only.
        // The shell fixture and standard account have separate evidence on 26A434.
        guard build == "26A434" || supportsImageJobs else { return .untested }
        if (target == .localRAW || target == .localASIF), supportsImageJobs,
           verb == .mount || verb == .unmount { return .qualified }
        if supportsImageJobs, access == .developmentQualification {
            if verb == .encryptCopy, target == .localASIF || target == .localRAW { return .qualified }
            if verb == .verifyPartitionMap, target == .localRAW { return .qualified }
            if verb == .verifyWithoutSnapshots, target == .localRAW || target == .localASIF { return .qualified }
            if verb == .repairVolume, target == .localASIF || target == .localRAW { return .qualified }
            if verb == .resizeImage || verb == .renameVolume, target == .localASIF { return .qualified }
        }
        if target == .localRAW, supportsImageJobs {
            switch verb {
            case .createImage, .attachReadOnly, .verifyAPFSContainer, .eject: return .qualified
            default: return .untested
            }
        }
        guard target == .localASIF else { return .untested }
        if supportsImageJobs, access == .developmentQualification,
           verb == .createEncryptedImage || verb == .openEncryptedImage { return .qualified }
        switch (verb, access) {
        case (.convertImage, .developmentQualification), (.convertImage, .developmentStandard),
             (.eject, .developmentQualification), (.eject, .developmentStandard),
             (.createImage, .developmentQualification), (.attachReadOnly, .developmentQualification),
             (.verifyAPFSContainer, .developmentQualification),
             (.createImage, .developmentStandard), (.attachReadOnly, .developmentStandard),
             (.verifyAPFSContainer, .developmentStandard):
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
