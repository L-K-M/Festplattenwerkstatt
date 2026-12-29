import AppKit
import OSLog
import StorageCore
import SwiftUI
import UniformTypeIdentifiers

#if !FPW_QUALIFICATION
@main
#endif
struct Festplattenwerkstatt: App {
    @State private var browser = BrowserStore()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var jobs: JobStore { delegate.jobs }

    var body: some Scene {
        WindowGroup("Disks", id: "disks") {
            DiskWindow(browser: browser, jobs: jobs, initialSelection: nil)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)
        .commands { StorageCommands() }

        // The remaining scenes open only from explicit commands. Without
        // commandsRemoved() SwiftUI adds a "New … Window" item for each group,
        // including one that opens an empty image window, and lists Activity
        // twice in the Window menu.
        WindowGroup("Disk", for: DiskWindowRequest.self) { $request in
            DiskWindow(browser: browser, jobs: jobs, initialSelection: request?.target)
                .task { browser.start() }
        }
        .defaultSize(width: 920, height: 620)
        .commandsRemoved()

        WindowGroup("New Disk Image", id: "new-image") {
            ImageEditor(jobs: jobs)
        }
        .defaultSize(width: 610, height: 460)
        .commandsRemoved()

        WindowGroup("Disk Image", for: URL.self) { $url in
            if let url {
                ImageFileWindow(url: url, jobs: jobs, browser: browser)
            } else {
                // A document event without a URL must not open an empty window.
                ContentUnavailableView("No Disk Image", systemImage: "opticaldiscdrive",
                                       description: Text("Open an ASIF or RAW image file to inspect it."))
            }
        }
        .defaultSize(width: 570, height: 510)
        .commandsRemoved()

        Window("Activity", id: "activity") {
            ActivityWindow(jobs: jobs)
        }
        .defaultSize(width: 620, height: 420)
        .commandsRemoved()

        Settings {
            UnitSettings()
        }
    }
}

struct UnitSettings: View {
    @AppStorage("fpw.defaultSizeUnit") private var defaultSizeUnit = ImageUnit.GB.rawValue
    @AppStorage(WorkshopSounds.settingKey) private var mapSounds = true

    var body: some View {
        Form {
            Section {
                Picker("Default Size Unit", selection: $defaultSizeUnit) {
                    ForEach(ImageUnit.allCases, id: \.self) { unit in
                        Text(unit.rawValue).tag(unit.rawValue)
                    }
                }
            } footer: {
                Text("New disk images use this unit for their starting size.")
            }
            Section {
                Toggle("Play workshop sounds", isOn: $mapSounds)
            } footer: {
                Text("Clicks in the disk map, and the seal on a newly saved disk image. Sounds also follow the system setting for user interface sound effects.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
    }
}

struct DiskWindowCommands {
    let refresh: @MainActor () -> Void
    /// Nil while the window has no filter field to focus.
    let find: (@MainActor () -> Void)?
    let target: AttachmentID?
    /// Nil while no connected drive has a plate.
    let printLabels: (@MainActor () -> Void)?
}

/// Opens a disk window on a target. Each request is distinct, so asking for
/// a target again opens a new window instead of raising an earlier window
/// whose selection has since moved elsewhere.
struct DiskWindowRequest: Hashable, Codable {
    let target: AttachmentID
    var instance = UUID()
}

extension FocusedValues {
    @Entry var diskWindow: DiskWindowCommands?
    @Entry var managedImage: ManagedImageCommands?
    @Entry var attachImage: ImageCommand?
    @Entry var convertImage: ImageCommand?
    @Entry var encryptCopy: ImageCommand?
    @Entry var repairCopy: ImageCommand?
    @Entry var resizeCopy: ImageCommand?
    @Entry var renameVolume: ImageCommand?
    @Entry var verifyMap: ImageCommand?
}

struct StorageCommands: Commands {
    @FocusedValue(\.diskWindow) private var diskWindow
    @FocusedValue(\.managedImage) private var managedImage
    @FocusedValue(\.attachImage) private var attachImage
    @FocusedValue(\.encryptCopy) private var encryptCopy
    @FocusedValue(\.repairCopy) private var repairCopy
    @FocusedValue(\.resizeCopy) private var resizeCopy
    @FocusedValue(\.renameVolume) private var renameVolume
    @FocusedValue(\.verifyMap) private var verifyMap
    @FocusedValue(\.convertImage) private var convertImage
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Festplattenwerkstatt") { AboutPanel.show() }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "disks") }
                .keyboardShortcut("n")
            Button("New Disk Image…") { openWindow(id: "new-image") }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open Image…") {
                openImage { openWindow(value: $0) }
            }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .printItem) {
            Button("Print Drive Labels…") { diskWindow?.printLabels?() }
                .keyboardShortcut("p")
                .disabled(diskWindow?.printLabels == nil)
        }
        CommandMenu("Disk") {
            Button("Open in New Window") {
                if let target = diskWindow?.target { openWindow(value: DiskWindowRequest(target: target)) }
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(diskWindow?.target == nil)
            Button("Filter Disks") { diskWindow?.find?() }
                .keyboardShortcut("f")
                .disabled(diskWindow?.find == nil)
            Button("Refresh Disks") { diskWindow?.refresh() }
                .keyboardShortcut("r")
                .disabled(diskWindow == nil)
            Divider()
            Button("Attach Read-Only…") { attachImage?.perform() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(attachImage == nil)
            Button("Convert to RAW…") { convertImage?.perform() }
                .disabled(convertImage == nil)
            Button("Encrypt Copy…") { encryptCopy?.perform() }.disabled(encryptCopy == nil)
            Button("Grow ASIF Copy…") { resizeCopy?.perform() }.disabled(resizeCopy == nil)
            Button("Repair APFS Copy…") { repairCopy?.perform() }.disabled(repairCopy == nil)
            Button("Verify Partition Map…") { verifyMap?.perform() }.disabled(verifyMap == nil)
            Button("Verify APFS Container…") { managedImage?.verify?() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(managedImage?.verify == nil)
            Button("Verify Without Snapshots…") { managedImage?.skipSnapshots?() }
                .disabled(managedImage?.skipSnapshots == nil)
            Button("Rename APFS Volume…") { renameVolume?.perform() }.disabled(renameVolume == nil)
            Button("Unmount Volume…") { managedImage?.unmount?() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(managedImage?.unmount == nil)
            Button("Eject Image…") { managedImage?.eject?() }
                .keyboardShortcut("e", modifiers: [.command, .option])
                .disabled(managedImage?.eject == nil)
        }
        CommandGroup(after: .windowArrangement) {
            Button("Activity") { openWindow(id: "activity") }
                .keyboardShortcut("0", modifiers: [.command, .option])
        }
        // The app has no help book, so the standard item only reported that
        // help is unavailable. Point it at the usage guide instead.
        CommandGroup(replacing: .help) {
            Button("Festplattenwerkstatt Help") { NSWorkspace.shared.open(helpURL) }
                .keyboardShortcut("?")
        }
    }
}

private let helpURL = URL(string: "https://github.com/L-K-M/Festplattenwerkstatt#using-the-app")!

@MainActor
func openImage(_ open: @escaping (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.title = String(localized: "Open Disk Image")
    panel.allowedContentTypes = ["asif", "img"].compactMap { UTType(filenameExtension: $0) }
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
                    try? PlistDecoder.fixtureSnapshot(Data(contentsOf: URL(fileURLWithPath: path)))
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

    /// Forces a fresh `diskutil info` probe for one node, even when its
    /// current detail fact looks up to date.
    func retryDetail(_ id: AttachmentID) {
        Task { await inventory.retryDetail(id) }
    }

    /// An explicit refresh of the given detail targets: re-reads them even
    /// when their current facts look up to date. Automatic requests stay
    /// deduplicated through `details(_:)`.
    func refreshDetails(_ ids: [AttachmentID]) {
        Task {
            for id in ids { await inventory.refreshDetail(id) }
        }
    }
}
