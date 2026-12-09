import AppKit
import StorageCore
import SwiftUI
import UniformTypeIdentifiers

struct ImageEditor: View {
    let jobs: JobStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    @State private var draft = ImageDraft()
    @State private var issue: String?
    @State private var active: UUID?
    @State private var lastJob: UUID?
    @State private var lastDestination: URL?
    @State private var chosen: ImageCreationPlan?
    @State private var panelOpen = false
    @State private var window: NSWindow?
    @State private var volumeNameEdited = false
    @AppStorage("fpw.lastImageDirectory") private var lastImageDirectory = ""
    @FocusState private var field: Field?

    private enum Field: Hashable { case filename, volumeName, size }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Form {
                TextField("File Name", text: $draft.filename)
                    .focused($field, equals: .filename)
                    .onChange(of: draft.filename) { _, name in
                        if !volumeNameEdited {
                            let filename = name as NSString
                            draft.volumeName = filename.pathExtension.lowercased() == draft.format.fileExtension
                                ? filename.deletingPathExtension : name
                        }
                    }
                TextField("Volume Name", text: Binding(
                    get: { draft.volumeName },
                    set: { draft.volumeName = $0; volumeNameEdited = true }
                ))
                .focused($field, equals: .volumeName)
                LabeledContent("Size") {
                    HStack {
                        TextField("Size", text: $draft.sizeText)
                            .labelsHidden()
                            .focused($field, equals: .size)
                            .accessibilityIdentifier("image-size")
                            .monospacedDigit()
                        Picker("Unit", selection: Binding(get: { draft.unit }, set: { changeUnit($0) })) {
                            ForEach(ImageUnit.allCases, id: \.self) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Menu("Size Presets") {
                            ForEach(ImageSizePreset.options) { preset in
                                Button(preset.label) { applyPreset(preset) }
                            }
                        }
                        .fixedSize()
                    }
                }
                if let sizePreview {
                    Text(sizePreview).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Picker("Image Format", selection: Binding(get: { draft.format }, set: { setFormat($0) })) {
                    Text("Apple Sparse Image (ASIF)").tag(ImageFormat.asif)
                    Text("Raw Image").tag(ImageFormat.raw).disabled(true)
                    Text("Sparse Bundle").tag(ImageFormat.sparseBundle).disabled(true)
                }
                if draft.format != .asif {
                    Text("Only Apple Sparse Image (ASIF) is qualified on this build.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Picker("File System", selection: $draft.filesystem) {
                    Text("APFS").tag(ImageFilesystem.apfs)
                    Text("ExFAT").tag(ImageFilesystem.exfat).disabled(true)
                    Text("MS-DOS").tag(ImageFilesystem.fat).disabled(true)
                    Text("None").tag(ImageFilesystem.none).disabled(true)
                }
                if draft.filesystem != .apfs {
                    Text("Only APFS is qualified on this build.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let capabilityUnavailable {
                    Text(capabilityUnavailable).foregroundStyle(.secondary)
                }
                if let issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("image-validation")
                }
            }
            .formStyle(.columns)
            .disabled(active != nil)
            if let record {
                ImageJobSummary(record: record)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if record.phase == .completed, let lastDestination {
                    Button("Inspect Image") { openWindow(value: lastDestination) }
                }
            }
            if draft.format == .asif {
                Text("A sparse image uses more disk space as it fills. Keep free space on the disk that holds the image.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Save…", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(panelOpen || active != nil || !canSave)
            }
        }
        .padding(24)
        .frame(minWidth: 550, idealWidth: 610)
        .background(WindowReference { window = $0 })
        .defaultFocus($field, .size)
        .task { jobs.start() }
        .onChange(of: record?.phase) { previous, current in
            if previous != nil, current == nil {
                lastJob = nil
                lastDestination = nil
            }
            if let current, current.active { return }
            if previous == nil, current == nil { return }
            if active != nil {
                active = nil
                restoreFocus(.size)
            }
        }
        .sheet(item: $chosen, onDismiss: { restoreFocus(.size) }) { plan in
            CreateImagePreview(plan: plan) {
                chosen = nil
            } create: {
                chosen = nil
                lastJob = plan.id
                lastDestination = plan.destination
                active = plan.id
                Task {
                    do {
                        try await jobs.submit(plan)
                        if record == nil {
                            active = nil
                            lastJob = nil
                            lastDestination = nil
                            restoreFocus(.size)
                        }
                    } catch {
                        issue = String(localized: "The job could not be saved. Check Activity and choose a writable destination.")
                        active = nil
                        restoreFocus(.size)
                    }
                }
            }
        }
    }

    private var record: JobRecord? {
        guard let id = active ?? lastJob else { return nil }
        return jobs.records.first { $0.id == id }
    }

    private var createQualified: Bool {
        jobs.capabilities.status(for: .createImage, target: .localASIF) == .qualified
    }

    private var capabilityUnavailable: String? {
        if !createQualified {
            return String(localized: "Image creation needs qualification for this macOS build and app signing path.")
        }
        return nil
    }

    private var canSave: Bool {
        capabilityUnavailable == nil && draft.format == .asif && draft.filesystem == .apfs
    }

    private var sizePreview: String? {
        guard let (bytes, _) = try? ImageDraft.parse(draft.sizeText, defaultUnit: draft.unit, locale: locale),
              bytes > 0 else { return nil }
        let aligned = bytes - bytes % 512
        if aligned == bytes { return DisplayBytes.exact(bytes) }
        return String(localized: "\(DisplayBytes.exact(bytes)) requested, \(DisplayBytes.exact(aligned)) after alignment")
    }

    private func applyPreset(_ preset: ImageSizePreset) {
        let previous = field
        do {
            try draft.applySize(wholeUnits: preset.wholeUnits, unit: preset.unit, locale: locale)
            issue = nil
            restoreFocus(previous)
        } catch { showSizeIssue() }
    }

    private func changeUnit(_ unit: ImageUnit) {
        let previous = field
        do {
            try draft.changeUnit(unit, locale: locale)
            issue = nil
            restoreFocus(previous)
        } catch { showSizeIssue() }
    }

    private func setFormat(_ format: ImageFormat) {
        let previous = field
        do {
            try draft.commitSize(locale: locale)
            issue = nil
        } catch { showSizeIssue() }
        draft.format = format
        if issue == nil { restoreFocus(previous) }
    }

    private func showSizeIssue() {
        issue = String(localized: "Enter a size in whole bytes using GB, GiB, MB or MiB.")
        restoreFocus(.size)
    }

    private func restoreFocus(_ focus: Field?) {
        guard let focus else { return }
        Task { @MainActor in
            await Task.yield()
            field = focus
        }
    }

    private func save() {
        guard canSave, active == nil, !panelOpen, let window else { return }
        let previous = field ?? .size
        do { try draft.commitSize(locale: locale) }
        catch { showSizeIssue(); return }
        do { try draft.validateName() }
        catch {
            issue = String(localized: "Enter a file name and an APFS volume name without slashes or control characters.")
            restoreFocus(.filename)
            return
        }
        guard draft.alignedBytes >= 128_000_000 else {
            issue = String(localized: "Enter at least 128 MB for this APFS image.")
            restoreFocus(.size)
            return
        }
        panelOpen = true
        issue = nil
        let panel = NSSavePanel()
        panel.title = String(localized: "Save Disk Image")
        let expectedExtension = draft.format.fileExtension
        let name = draft.filename as NSString
        panel.nameFieldStringValue = name.pathExtension.lowercased() == expectedExtension
            ? draft.filename : draft.filename + "." + expectedExtension
        panel.isExtensionHidden = false
        if let type = UTType(filenameExtension: draft.format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        if !lastImageDirectory.isEmpty {
            let directory = URL(fileURLWithPath: lastImageDirectory, isDirectory: true)
            if (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                panel.directoryURL = directory
            }
        }
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["FPW_TEST_SAVE_DIRECTORY"] {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        panel.beginSheetModal(for: window) { response in
            panelOpen = false
            guard response == .OK, let url = panel.url else {
                restoreFocus(previous)
                return
            }
            lastImageDirectory = url.deletingLastPathComponent().path
            let destination = url.pathExtension.isEmpty ? url.appendingPathExtension(expectedExtension) : url
            let draft = draft
            let capability = jobs.capabilities
            panelOpen = true
            Task {
                let plan = await Task.detached {
                    try? ImageCreationPlan.prepare(draft: draft, destination: destination, capability: capability)
                }.value
                panelOpen = false
                if let plan { chosen = plan }
                else {
                    issue = String(localized: "Choose a writable local folder and a file name ending in .asif.")
                    restoreFocus(previous)
                }
            }
        }
    }
}

private struct ImageSizePreset: Identifiable {
    let wholeUnits: UInt64
    let unit: ImageUnit

    static let options = [
        Self(wholeUnits: 700, unit: .MB),
        Self(wholeUnits: 1, unit: .GB),
        Self(wholeUnits: 8, unit: .GB),
        Self(wholeUnits: 10, unit: .GB),
        Self(wholeUnits: 25, unit: .GB),
        Self(wholeUnits: 50, unit: .GB),
        Self(wholeUnits: 100, unit: .GB)
    ]

    var id: String { label }
    var label: String { "\(wholeUnits) \(unit.rawValue)" }
}

private struct CreateImagePreview: View {
    let plan: ImageCreationPlan
    let cancel: () -> Void
    let create: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create Disk Image").font(.title2.weight(.semibold))
            Text(plan.destination.path).textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Volume Name"); Text(plan.volumeName) }
                GridRow { Text("Requested Size"); Text(DisplayBytes.exact(plan.requestedBytes)) }
                GridRow { Text("Logical Size"); Text(DisplayBytes.exact(plan.logicalBytes)) }
                GridRow { Text("Format"); Text(plan.format.rawValue) }
                GridRow { Text("File System"); Text(plan.filesystem.rawValue) }
            }
            .monospacedDigit()
            Text("Choose a new filename. This operation preserves existing files.").foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Create Disk Image", action: create).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 475)
    }
}

private struct WindowReference: NSViewRepresentable {
    let resolved: (NSWindow?) -> Void

    func makeNSView(context: Context) -> Observer {
        let observer = Observer()
        observer.resolved = resolved
        return observer
    }

    func updateNSView(_ view: Observer, context: Context) { view.resolved = resolved }

    final class Observer: NSView {
        var resolved: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { resolved?(window) }
    }
}
