import AppKit
import OSLog
import StorageCore
import SwiftUI

@main
struct Festplattenwerkstatt: App {
    @State private var browser = BrowserStore()

    var body: some Scene {
        WindowGroup("Disks", id: "disks") {
            DiskWindow(browser: browser, initialSelection: nil)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)

        WindowGroup("Disk", for: AttachmentID.self) { $target in
            DiskWindow(browser: browser, initialSelection: target)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)
    }
}

@MainActor
@Observable
final class BrowserStore {
    private(set) var snapshot = InventorySnapshot()
    private let inventory = Inventory()
    private var started = false
    private var arbitration: ArbitrationEvents?
    private let signpost = OSSignposter(subsystem: "ch.lkm.Festplattenwerkstatt", category: "Windows")

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FPW_FIXTURE"] {
            Task {
                let result = await Task.detached {
                    try? PlistDecoder.fixture(Data(contentsOf: URL(fileURLWithPath: path))).snapshot()
                }.value
                if let result { snapshot = result }
                else { snapshot.scanning = false; snapshot.incomplete = true }
            }
            return
        }
        #endif
        let arbitration = ArbitrationEvents()
        self.arbitration = arbitration
        Task {
            for await event in arbitration.stream { await inventory.receive(event) }
        }
        Task {
            let interval = signpost.beginInterval("First inventory shown")
            var waiting = true
            let updates = await inventory.updates()
            for await update in updates {
                snapshot = update
                if waiting && !update.roots.isEmpty {
                    signpost.endInterval("First inventory shown", interval)
                    waiting = false
                }
            }
        }
        refresh()
    }

    func refresh() { Task { await inventory.refresh() } }

    func details(_ ids: [AttachmentID]) {
        Task {
            for id in ids { await inventory.requestDetail(id) }
        }
    }
}
