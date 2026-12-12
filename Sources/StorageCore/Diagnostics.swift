import Foundation

public enum JobDiagnostics {
    public static func report(records: [JobRecord], build: String, now: Date = Date()) throws -> Data {
        struct Record: Encodable {
            let verb: StorageVerb
            let phase: JobPhase
            let result: JobResult?
            let exitCode: Int32?
            let signal: Int32?
            let exceededDeadline: Bool?
            let discardedOutputBytes: UInt64?
            let checkedVolumesStayedUnmounted: Bool?
            let imagePublished: Bool?
            let volumeMounted: Bool?
            let requestedNameObserved: Bool?
            let removalConfirmed: Bool?
            let systemError: Int32?
            let survivingTool: Bool?
        }

        struct Report: Encodable {
            let version = 1
            let osBuild: String
            let generatedAt: Date
            let jobs: [Record]
        }

        let jobs = records.prefix(512).map {
            Record(verb: $0.verb, phase: $0.phase, result: $0.result, exitCode: $0.toolExit,
                   signal: $0.toolSignal, exceededDeadline: $0.toolTimedOut,
                   discardedOutputBytes: $0.toolOutputDiscarded,
                   checkedVolumesStayedUnmounted: $0.observation?.mountsUnchanged,
                   imagePublished: $0.observation?.published, volumeMounted: $0.observation?.volumeMounted,
                   requestedNameObserved: $0.observation?.nameMatches, removalConfirmed: $0.observation?.removed,
                   systemError: $0.systemError, survivingTool: $0.survivingTool)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(Report(osBuild: build, generatedAt: now, jobs: jobs))
    }
}
