import AppKit
import OSLog
import StorageCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct Festplattenwerkstatt: App {
    @State private var browser = BrowserStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var jobs: JobStore { delegate.jobs }

    var body: some Scene {
        WindowGroup("Disks", id: "disks") {
            DiskWindow(browser: browser, initialSelection: nil)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)
        .commands { StorageCommands() }

        WindowGroup("Disk", for: AttachmentID.self) { $target in
            DiskWindow(browser: browser, initialSelection: target)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)
        WindowGroup("New Disk Image", id: "new-image") {
            ImageEditor(jobs: jobs)
        }
        .defaultSize(width: 610, height: 400)

        WindowGroup("Disk Image", for: URL.self) { $url in
            if let url { ImageFileWindow(url: url, jobs: jobs) }
        }
        .defaultSize(width: 570, height: 510)

        Window("Activity", id: "activity") {
            ActivityWindow(jobs: jobs)
        }
        .defaultSize(width: 620, height: 420)


    }
}

extension FocusedValues {
    @Entry var refreshDisks: (@MainActor () -> Void)?
}

struct StorageCommands: Commands {
    @FocusedValue(\.refreshDisks) private var refreshDisks
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Disk Image…") { openWindow(id: "new-image") }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open Image…") {
                openImage { openWindow(value: $0) }
            }.keyboardShortcut("o")
        }
        CommandMenu("Disk") {
            Button("Refresh Disks") { refreshDisks?() }
                .keyboardShortcut("r")
                .disabled(refreshDisks == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button("Activity") { openWindow(id: "activity") }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
    }
}

@MainActor
func openImage(_ open: @escaping (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.title = String(localized: "Open Disk Image")
    if let type = UTType(filenameExtension: "asif") { panel.allowedContentTypes = [type] }
    #if DEBUG
    if let path = ProcessInfo.processInfo.environment["FPW_TEST_SAVE_DIRECTORY"] {
        panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
    }
    #endif
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    if let window = NSApp.keyWindow {
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { open(url) }
        }
    } else {
        panel.begin { response in
            if response == .OK, let url = panel.url { open(url) }
        }
    }
}

@MainActor
@Observable
final class BrowserStore {
    private(set) var snapshot = InventorySnapshot()
    private let inventory = Inventory()
    private var started = false
    private var fixtureMode = false
    private var arbitration: ArbitrationEvents?
    private let signpost = OSSignposter(subsystem: "ch.lkm.Festplattenwerkstatt", category: "Windows")

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FPW_FIXTURE"] {
            // Fixture mode renders a recorded inventory for visual comparison.
            // Live tools must not replace it, so refresh is a no-op here.
            fixtureMode = true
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

    func refresh() {
        guard !fixtureMode else { return }
        Task { await inventory.refresh() }
    }

    func formattingOptions() async throws -> [FilesystemPersonality] {
        try await inventory.formattingOptions()
    }

    func resizeLimits(for id: AttachmentID) async throws -> ResizeLimits {
        try await inventory.resizeLimits(for: id)
    }

    func snapshots(for id: AttachmentID) async throws -> [VolumeSnapshot] {
        try await inventory.snapshots(for: id)
    }

    func details(_ ids: [AttachmentID]) {
        Task {
            for id in ids { await inventory.requestDetail(id) }
        }
    }
}
