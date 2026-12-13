import Darwin
import Foundation

struct TransactionFailure: Error {
    let result: JobResult
    var observation: JobObservation?
    var unresolved = false
}

struct ImageCreationTransaction: Sendable {
    private let plan: ImageCreationPlan
    private let folder: URL
    private let stageName: String
    private let stageURL: URL
    private let file: URL
    private let parent: Int32
    private let stage: Int32
    private let stageIdentity: FileIdentity

    init(plan: ImageCreationPlan) throws {
        self.plan = plan
        folder = plan.destination.deletingLastPathComponent()
        let stageName = ".festplattenwerkstatt-\(plan.id.uuidString)"
        self.stageName = stageName
        stageURL = folder.appending(path: stageName, directoryHint: .isDirectory)
        file = stageURL.appending(path: "image.\(plan.format.fileExtension)")
        let parent = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Self.failure(errno) }
        var prepared = false
        var madeStage = false
        defer {
            if !prepared {
                if madeStage { unlinkat(parent, stageName, AT_REMOVEDIR) }
                close(parent)
            }
        }
        var info = stat()
        guard fstat(parent, &info) == 0, FileIdentity(info) == plan.directoryIdentity else {
            throw TransactionFailure(result: .destinationChanged)
        }
        var fs = statfs()
        guard fstatfs(parent, &fs) == 0, fs.f_flags & UInt32(MNT_LOCAL) != 0,
              fs.f_flags & UInt32(MNT_RDONLY) == 0 else {
            throw TransactionFailure(result: .denied)
        }
        guard fs.f_bavail > 0, fs.f_bsize > 0,
              UInt64(fs.f_bavail) > 32_000_000 / UInt64(fs.f_bsize) else {
            throw TransactionFailure(result: .noSpace)
        }
        if plan.sourceImage != nil {
            let blocks = UInt64(fs.f_bavail)
            let copies: UInt64 = plan.verb == .repairVolume ? 2 : 1
            guard blocks / copies > plan.logicalBytes / UInt64(fs.f_bsize) else {
                throw TransactionFailure(result: .noSpace)
            }
        }
        try Self.requireMissing(parent, plan.destination.lastPathComponent)
        guard mkdirat(parent, stageName, 0o700) == 0 else { throw Self.failure(errno) }
        madeStage = true
        let stage = openat(parent, stageName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard stage >= 0 else { throw Self.failure(errno) }
        guard fstat(stage, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            close(stage)
            throw TransactionFailure(result: .stageFailed)
        }
        stageIdentity = FileIdentity(info)
        self.parent = parent
        self.stage = stage
        prepared = true
    }

    var recovery: StagingRecovery {
        StagingRecovery(destination: plan.destination, stageIdentity: stageIdentity)
    }

    func revalidate() throws {
        var info = stat()
        guard lstat(folder.path, &info) == 0, FileIdentity(info) == plan.directoryIdentity,
              lstat(stageURL.path, &info) == 0, FileIdentity(info) == stageIdentity else {
            throw TransactionFailure(result: .destinationChanged)
        }
        try Self.requireMissing(parent, plan.destination.lastPathComponent)
    }

    func validateDispatch() throws {
        try revalidate()
        try Self.requireMissing(stage, file.lastPathComponent)
    }

    func create() -> ToolSpec {
        var arguments = ["image", "--plist", "create", "blank", "--size", String(plan.logicalBytes),
                         "--format", plan.format.rawValue, "--fs", plan.filesystem.rawValue]
        if plan.encrypted { arguments += ["--stdinpassphrase", "--encrypt"] }
        if plan.filesystem != .none { arguments += ["--volumeName", plan.volumeName] }
        return ToolSpec(.diskutil, arguments + [file.path], milliseconds: 60_000, interruptible: false)
    }

    func convert(alias: Int32) -> ToolSpec {
        var arguments = ["image", "--plist", "--stdinpassphrase", "create", "from", "--format", plan.format.rawValue]
        if plan.encrypted { arguments.append("--encrypt") }
        return ToolSpec(.diskutil, arguments + ["/dev/fd/\(alias)", file.path],
                        milliseconds: 600_000, interruptible: false)
    }

    func reconcile(_ reply: ToolResult, passphrase: ImagePassphrase? = nil, prior: JobObservation? = nil, observedStage: FileIdentity? = nil,
                   isolation: isolated (any Actor)? = #isolation,
                   beforePublication: (PublicationRecovery) throws -> Void) async throws -> JobObservation {
        var observation = prior ?? JobObservation(published: false)
        let name = file.lastPathComponent
        var st = stat()
        if fstatat(stage, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG {
            observation.fileLength = st.st_size
            observation.allocatedBytes = st.st_blocks * 512
        }
        guard reply.succeeded else {
            throw TransactionFailure(result: .toolFailed, observation: observation, unresolved: true)
        }
        // A transform validates the creation reply before opening its staged
        // file. Its last tool supplies an exit status, not a new image path.
        guard plan.verb == .resizeImage || plan.verb == .repairVolume ||
              (try? PlistDecoder.createdImagePath(reply.plist())) == file.path else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        do { try revalidate() } catch {
            throw TransactionFailure(result: .destinationChanged, observation: observation, unresolved: true)
        }
        let fd = openat(stage, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true) }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_uid == getuid() else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        let id = FileIdentity(st)
        let version = FileVersion(st)
        let metadata = try? await ImageFileInspection.metadata(from: fd, passphrase: passphrase)
        if let metadata {
            observation.logicalBytes = metadata.logicalBytes
            observation.format = metadata.format.flatMap(ImageFormat.init)
            observation.encrypted = metadata.encrypted
        }
        let attached = await ToolSpec(.hdiutil, ["info", "-plist"]).run()
        guard let images = try? PlistDecoder.attachments(attached.plist()),
              !images.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == file.path }),
              observation.logicalBytes == plan.logicalBytes, observation.format == plan.format,
              (plan.verb != .resizeImage && plan.verb != .repairVolume) ||
                (metadata?.isStandardAPFS(bytes: plan.logicalBytes, name: plan.volumeName) == true &&
                 observedStage == id && (plan.verb != .repairVolume || observation.checkerPassed == true)),
              plan.verb != .encryptCopy || metadata?.isStandardAPFS(bytes: plan.logicalBytes, name: plan.volumeName) == true,
              observation.encrypted == plan.encrypted, !plan.encrypted || metadata?.usesAES256 == true,
              plan.format != .raw || observation.fileLength == Int64(exactly: plan.logicalBytes),
              metadata?.matches(filesystem: plan.filesystem, volumeName: plan.volumeName) == true
        else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        guard fstatat(stage, name, &st, AT_SYMLINK_NOFOLLOW) == 0, FileVersion(st) == version, st.st_nlink == 1,
              fchmod(fd, 0o600) == 0, fsync(fd) == 0 else {
            throw TransactionFailure(result: .outputMismatch, observation: observation, unresolved: true)
        }
        do { try revalidate() } catch {
            let failure = error as? TransactionFailure
            throw TransactionFailure(result: failure?.result ?? .destinationChanged,
                                     observation: observation, unresolved: true)
        }
        let output = plan.destination.lastPathComponent
        try beforePublication(PublicationRecovery(destination: plan.destination,
                                                  publishedIdentity: id, logicalBytes: plan.logicalBytes,
                                                  format: plan.format, filesystem: plan.filesystem, volumeName: plan.volumeName,
                                                  encrypted: plan.encrypted))
        do { try revalidate() } catch {
            throw TransactionFailure(result: .destinationChanged, observation: observation, unresolved: true)
        }
        guard fstatat(stage, name, &st, AT_SYMLINK_NOFOLLOW) == 0, FileIdentity(st) == id,
              st.st_nlink == 1, st.st_size == version.size, st.st_mtimespec.tv_sec == version.modificationSeconds,
              st.st_mtimespec.tv_nsec == version.modificationNanos else {
            throw TransactionFailure(result: .destinationChanged, observation: observation, unresolved: true)
        }
        // Same-directory link publishes atomically with no replacement.
        guard linkat(stage, name, parent, output, 0) == 0 else {
            throw TransactionFailure(result: Self.failure(errno).result, observation: observation, unresolved: true)
        }
        guard lstat(plan.destination.path, &st) == 0, FileIdentity(st) == id else {
            observation.published = nil
            throw TransactionFailure(result: .publicationUncertain, observation: observation, unresolved: true)
        }
        observation.published = true
        guard fsync(parent) == 0,
              unlinkat(stage, name, 0) == 0,
              unlinkat(parent, stageName, AT_REMOVEDIR) == 0 else {
            throw TransactionFailure(result: .publicationUncertain, observation: observation, unresolved: true)
        }
        if plan.sourceImage == nil, plan.filesystem == .apfs, fstat(fd, &st) == 0,
           FileIdentity(st) == id, st.st_nlink == 1, st.st_size == version.size,
           st.st_mtimespec.tv_sec == version.modificationSeconds, st.st_mtimespec.tv_nsec == version.modificationNanos {
            observation.createdVersion = FileVersion(st)
        }
        return observation
    }

    func transform(_ reply: ToolResult, lease: JobLease) async throws -> ImageTransform.Outcome {
        guard let input = plan.sourceImage, reply.succeeded,
              try PlistDecoder.createdImagePath(reply.plist()) == file.path else { throw ReadError.mismatchedIdentity }
        try revalidate()
        let fd = openat(stage, file.lastPathComponent, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw TransactionFailure(result: .denied) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, FileIdentity(info) != input.identity,
              fchmod(fd, 0o600) == 0, fstat(fd, &info) == 0 else { throw ReadError.mismatchedIdentity }
        let version = FileVersion(info)
        let metadata = try await ImageFileInspection.metadata(from: fd)
        guard metadata.format == plan.format.rawValue, metadata.encrypted == false,
              metadata.isStandardAPFS(bytes: input.logicalBytes, name: input.volumeName),
              plan.format != .raw || info.st_size == Int64(exactly: input.logicalBytes) else {
            throw ReadError.mismatchedIdentity
        }
        let rows = try await ImageAttachmentPlan.attachments()
        guard !rows.contains(where: { $0.path == file.path }) else { throw ReadError.mismatchedIdentity }
        try revalidate()
        guard fstatat(stage, file.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
              FileVersion(info) == version, info.st_nlink == 1 else { throw ReadError.mismatchedIdentity }
        return try await ImageTransform.run(plan, image: fd, stage: stage, lease: lease, identity: version.identity)
    }

    func closeDescriptors() { close(stage); close(parent) }

    func cleanupEmptyStage() {
        var st = stat()
        if fstatat(parent, stageName, &st, AT_SYMLINK_NOFOLLOW) == 0, FileIdentity(st) == stageIdentity {
            unlinkat(parent, stageName, AT_REMOVEDIR)
        }
    }

    private static func requireMissing(_ dir: Int32, _ name: String) throws {
        var info = stat()
        if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            throw TransactionFailure(result: .destinationExists)
        }
        guard errno == ENOENT else { throw failure(errno) }
    }

    private static func failure(_ errno: Int32) -> TransactionFailure {
        switch errno {
        case EEXIST: TransactionFailure(result: .destinationExists)
        case ENAMETOOLONG: TransactionFailure(result: .invalidName)
        case ENOSPC, EDQUOT: TransactionFailure(result: .noSpace)
        case EACCES, EPERM, EROFS: TransactionFailure(result: .denied)
        default: TransactionFailure(result: .stageFailed)
        }
    }
}
