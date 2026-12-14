import Foundation
import IOKit

internal enum MediaRegistry {
    static func registryID(for disk: DiskID) -> UInt64? {
        let media = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, disk.rawValue))
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var identity: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(media, &identity) == KERN_SUCCESS ? identity : nil
    }

    /// The model and serial number of a whole physical device: a storage
    /// device's own serial number where it reports one, else the serial
    /// number of the first USB device above it. Nothing is read unless the
    /// BSD name still names this attachment.
    static func identity(for id: AttachmentID) -> DeviceIdentity.Reading {
        guard let expected = id.registryEntry else { return .unread }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, id.disk.rawValue))
        guard entry != 0 else { return .unread }
        defer { IOObjectRelease(entry) }
        var current: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &current) == KERN_SUCCESS, current == expected else { return .unread }
        func property<T>(_ key: String) -> T? {
            IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? T
        }
        var reading = DeviceIdentity.Reading.noSerial
        for _ in 0..<32 {
            if let characteristics: [String: Any] = property("Device Characteristics"),
               let serial = characteristics["Serial Number"] as? String,
               !serial.trimmingCharacters(in: .whitespaces).isEmpty {
                let model = [characteristics["Vendor Name"], characteristics["Product Name"]]
                    .compactMap { $0 as? String }.joined(separator: " ")
                let found = DeviceIdentity.reading(source: .storage, model: model, serial: serial)
                if case .observed = found {
                    reading = found
                    break
                }
                // A bridge that reports a placeholder here may still carry
                // a real serial number on the USB device above it.
                reading = found
            }
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 {
                let vendor: UInt16? = property("idVendor")
                let product: UInt16? = property("idProduct")
                let name: String? = property("USB Product Name")
                let pair = vendor.flatMap { v in product.map { String(format: "%04x:%04x", v, $0) } } ?? ""
                let found = DeviceIdentity.reading(source: .usb, model: [pair, name ?? ""].joined(separator: " "),
                                                   serial: property("USB Serial Number"))
                if case .observed = found { reading = found } else if reading == .noSerial { reading = found }
                break
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
            IOObjectRelease(entry)
            entry = parent
        }
        // The device may have gone and its name been reused while we walked.
        guard registryID(for: id.disk) == expected else { return .unread }
        return reading
    }

    /// Stop at the first USB device. A hub farther up the chain can be
    /// shared by several drives and cannot identify a particular medium.
    static func usbBridge(for id: AttachmentID) -> (serial: String?, port: UInt32?, product: String?)? {
        guard let expected = id.registryEntry else { return nil }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, id.disk.rawValue))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        var current: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &current) == KERN_SUCCESS, current == expected else { return nil }
        for _ in 0..<32 {
            if IOObjectConformsTo(entry, "IOUSBHostDevice") != 0 {
                let serial = IORegistryEntryCreateCFProperty(entry, "USB Serial Number" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                let port = IORegistryEntryCreateCFProperty(entry, "locationID" as CFString,
                                                            kCFAllocatorDefault, 0)?.takeRetainedValue() as? UInt32
                let vendor = IORegistryEntryCreateCFProperty(entry, "idVendor" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? UInt16
                let product = IORegistryEntryCreateCFProperty(entry, "idProduct" as CFString,
                                                               kCFAllocatorDefault, 0)?.takeRetainedValue() as? UInt16
                guard registryID(for: id.disk) == expected else { return nil }
                let pair = vendor.flatMap { v in product.map { String(format: "%04x:%04x", v, $0) } }
                return (serial?.trimmingCharacters(in: .whitespacesAndNewlines), port, pair)
            }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
            IOObjectRelease(entry)
            entry = parent
        }
        return nil
    }
}
