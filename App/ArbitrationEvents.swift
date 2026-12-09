import DiskArbitration
import Foundation
import IOKit
import StorageCore

@MainActor
final class ArbitrationEvents {
    let stream: AsyncStream<MediaEvent>
    private let callback: CallbackContext
    private let session: DASession?

    init() {
        let (events, continuation) = AsyncStream<MediaEvent>.makeStream()
        stream = events
        callback = CallbackContext(continuation: continuation)
        session = DASessionCreate(kCFAllocatorDefault)
        guard let session else { return }
        let context = Unmanaged.passUnretained(callback).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, { disk, context in
            ArbitrationEvents.receive(disk, context, .appeared)
        }, context)
        DARegisterDiskDisappearedCallback(session, nil, { disk, context in
            ArbitrationEvents.receive(disk, context, .disappeared)
        }, context)
        let keys = [kDADiskDescriptionVolumeNameKey, kDADiskDescriptionVolumePathKey,
                    kDADiskDescriptionMediaSizeKey, kDADiskDescriptionVolumeMountableKey]
        DARegisterDiskDescriptionChangedCallback(session, nil, keys as CFArray, { disk, _, context in
            ArbitrationEvents.receive(disk, context, .changed)
        }, context)
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    }

    isolated deinit {
        if let session {
            DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        }
        callback.continuation.finish()
    }

    private final class CallbackContext: Sendable {
        let continuation: AsyncStream<MediaEvent>.Continuation

        init(continuation: AsyncStream<MediaEvent>.Continuation) {
            self.continuation = continuation
        }
    }

    private nonisolated static func receive(_ disk: DADisk?, _ context: UnsafeMutableRawPointer?,
                                             _ kind: MediaEvent.Kind) {
        guard let context, let disk, let name = DADiskGetBSDName(disk),
              let id = DiskID(String(cString: name)) else { return }
        let service = DADiskCopyIOMedia(disk)
        var entry: UInt64 = 0
        if service != 0 {
            IORegistryEntryGetRegistryEntryID(service, &entry)
            IOObjectRelease(service)
        }
        let detail = DADiskCopyDescription(disk) as? [String: Any] ?? [:]
        let event = MediaEvent(
            kind: kind, disk: id, registryEntry: entry != 0 ? entry : nil,
            whole: detail[kDADiskDescriptionMediaWholeKey as String] as? Bool ?? false,
            name: (detail[kDADiskDescriptionVolumeNameKey as String] as? String)
                ?? (detail[kDADiskDescriptionMediaNameKey as String] as? String),
            size: detail[kDADiskDescriptionMediaSizeKey as String] as? UInt64,
            mountPoint: (detail[kDADiskDescriptionVolumePathKey as String] as? URL)?.path,
            mountable: detail[kDADiskDescriptionVolumeMountableKey as String] as? Bool,
            transport: detail[kDADiskDescriptionDeviceProtocolKey as String] as? String,
            internalMedia: detail[kDADiskDescriptionDeviceInternalKey as String] as? Bool
        )
        Unmanaged<CallbackContext>.fromOpaque(context).takeUnretainedValue().continuation.yield(event)
    }
}
