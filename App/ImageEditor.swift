import AppKit
import Foundation
import StorageCore
import SwiftUI
import UniformTypeIdentifiers

private func makeInitialImageDraft() -> ImageDraft {
    let stored = UserDefaults.standard.string(forKey: "fpw.defaultSizeUnit")
    return ImageDraft(unit: stored.flatMap(ImageUnit.init(rawValue:)) ?? .GB)
}

struct ImageEditor: View {
    let jobs: JobStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale
    @State private var draft = makeInitialImageDraft()
    @State private var issue: String?
    @State private var submitted: ImageCreationPlan?
    @State private var submitting = false
    @State private var chosen: ImageCreationPlan?
    /// The job whose completion already played the seal, so the sound marks
    /// a save and not a size that returns to the saved one.
    @State private var sealAnnounced: UUID?
    @State private var panelOpen = false
    @State private var window: NSWindow?
    @State private var encrypt = false
    @State private var volumeNameEdited = false
    @State private var destination: DestinationVolume?
    /// The focused field when a creation job started, so its end restores
    /// focus only when the user never left the flow.
    @State private var fieldWhenJobStarted: Field?
    @AppStorage("fpw.lastImageDirectory") private var lastImageDirectory = ""
    @FocusState private var field: Field?

    private enum Field: Hashable { case filename, volumeName, size }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    ImageBlankView(bytes: shownBytes.bytes, label: shownBytes.label, range: BlankScale.range(for: draft.filesystem),
                                   format: draft.format, encrypted: encrypt, sealed: sealed,
                                   enabled: createQualified && !creating, binaryUnits: binaryUnits,
                                   choose: chooseSize, step: { stepSize(up: $0) })
                    // Four lines are kept for the caption whatever it says,
                    // so the blank never shifts under the pointer mid-drag.
                    Text(blankCaption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(4, reservesSpace: true)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: ImageBlankView.size.width, alignment: .leading)
                }
            ScrollView {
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
                        .disabled(draft.filesystem == .none)
                        LabeledContent("Size") {
                            HStack {
                                TextField("Size", text: $draft.sizeText)
                                    .labelsHidden()
                                    .focused($field, equals: .size)
                                    .accessibilityIdentifier("image-size")
                                    .monospacedDigit()
                                    // Up and down step between common sizes, as the blank's detents do.
                                    .onKeyPress(.upArrow) { stepSize(up: true) ? .handled : .ignored }
                                    .onKeyPress(.downArrow) { stepSize(up: false) ? .handled : .ignored }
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
                            if !draft.filesystem.isBasicData {
                                Text("Apple Sparse Image (ASIF)").tag(ImageFormat.asif)
                            }
                            if !encrypt && jobs.capabilities.canCreate(.raw, filesystem: draft.filesystem) {
                                Text("Raw Image").tag(ImageFormat.raw)
                            }
                        }
                        .disabled(!createQualified || encrypt || draft.filesystem.isBasicData)
                        .help(draft.format == .asif ? "Apple Sparse Image (ASIF)" : "Raw Image")
                        Picker("File System", selection: Binding(get: { draft.filesystem }, set: { setFilesystem($0) })) {
                            Text("APFS").tag(ImageFilesystem.apfs)
                            if jobs.capabilities.canCreate(draft.format, filesystem: .exfat) {
                                Text("ExFAT").tag(ImageFilesystem.exfat)
                                Text("MS-DOS (FAT)").tag(ImageFilesystem.fat)
                            }
                            if !encrypt && jobs.capabilities.canCreate(draft.format, filesystem: .none) {
                                Text("None").tag(ImageFilesystem.none)
                            }
                        }
                        .disabled(!createQualified || encrypt)
                        if jobs.capabilities.status(for: .createEncryptedImage, target: .localASIF) == .qualified {
                            // In the value column like the pickers above, not in the label column.
                            LabeledContent("Encrypt Image (AES-256)") {
                                Toggle("Encrypt Image (AES-256)", isOn: $encrypt)
                                    .labelsHidden()
                                    .disabled(!supportsEncryption)
                            }
                            if !supportsEncryption {
                                Text("Choose ASIF and APFS to encrypt the image.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if draft.filesystem.isBasicData {
                            Text("Use 256 MB to 50 GB and a volume name of up to 11 uppercase letters, digits or underscores. Choose APFS or None to switch to ASIF.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if draft.filesystem == .none {
                            Text("The image will contain an unformatted disk with no mountable volume.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if jobs.journalUnavailable {
                            Text("Check access to the app’s Activity journal.").foregroundStyle(.secondary)
                        } else if jobs.loaded, let capabilityUnavailable {
                            // Quiesce until the journal's state is known, so the
                            // gate copy does not flash on window open.
                            Text(capabilityUnavailable).foregroundStyle(.secondary)
                        }
                        if let issue {
                            Label(issue, systemImage: "exclamationmark.circle")
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("image-validation")
                        }
                    }
                    .formStyle(.columns)
                    .disabled(creating)
                    if let record {
                        ImageJobSummary(record: record)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if createQualified, draft.format == .asif, !encrypt, jobs.capabilities.canCreate(.raw, filesystem: .exfat) {
                        Text("Choose Raw Image to use ExFAT or MS-DOS (FAT).")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            }
            if let destination {
                DestinationGauge(destination: destination, needs: shownBytes.bytes - shownBytes.bytes % 512,
                                 guess: lastImageDirectory.isEmpty ? .home : .lastUsed)
            }
            HStack {
                if record?.phase == .completed, let submitted {
                    Button("Inspect Image") { openWindow(value: submitted.destination) }
                        .keyboardShortcut("i", modifiers: [.command, .shift])
                }
                Spacer()
                Button("Save…", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(panelOpen || chosen != nil || creating || !canSave)
            }
        }
        .padding(24)
        .frame(minWidth: 780, idealWidth: 820, minHeight: 540)
        .background(WindowReference { window = $0 })
        .defaultFocus($field, .size)
        // The window's first text field takes focus when it opens unless
        // the size field claims it again.
        .onAppear { restoreFocus(.size) }
        .task { jobs.start() }
        .task(id: lastImageDirectory) {
            let folder = lastImageDirectory.isEmpty ? FileManager.default.homeDirectoryForCurrentUser
                : URL(fileURLWithPath: lastImageDirectory, isDirectory: true)
            let read = await Task.detached { DestinationVolume.read(folder) }.value
            // A slow volume must not overwrite a newer folder's reading.
            guard !Task.isCancelled else { return }
            destination = read
        }
        .onChange(of: record?.phase == .completed) { _, completed in
            guard completed, sealed, let id = submitted?.id, sealAnnounced != id else { return }
            sealAnnounced = id
            WorkshopSounds.shared.play(.seal)
        }
        .onChange(of: creating) { _, running in
            if !running {
                // Restore the size field only when the user never left the
                // flow; someone who tabbed to File Name keeps their caret.
                if let started = fieldWhenJobStarted, field == started { restoreFocus(.size) }
                fieldWhenJobStarted = nil
            }
        }
        .sheet(item: $chosen, onDismiss: { restoreFocus(.size) }) { plan in
            CreateImagePreview(plan: plan) {
                chosen = nil
            } create: { passphrase in
                guard !creating else { return }
                chosen = nil
                // The prior job disappears from this view before the next
                // record arrives. Keep the new plan across that gap.
                fieldWhenJobStarted = field
                submitting = true
                submitted = plan
                Task {
                    defer { submitting = false }
                    do {
                        try await jobs.submit(plan, passphrase: passphrase)
                    } catch {
                        submitted = nil
                        issue = String(localized: "The job could not be saved. Check Activity and choose a writable destination.")
                        restoreFocus(.size)
                    }
                }
            }
        }
    }

    /// The size in the field while its text parses, else nil.
    private var typedBytes: (UInt64, ImageUnit)? {
        guard let parsed = try? ImageDraft.parse(draft.sizeText, defaultUnit: draft.unit, locale: locale),
              parsed.0 > 0 else { return nil }
        return parsed
    }

    /// Sizing in MiB and GiB: by the unit typed in the field, so "50 GiB"
    /// steps to 100 GiB with the picker still on GB, else by the picker.
    private var binaryUnits: Bool {
        let unit = typedBytes?.1 ?? draft.unit
        return unit == .MiB || unit == .GiB
    }

    /// The size the blank, its caption, the seal and the gauge show: what
    /// the field says while it parses, else the last size taken.
    private var shownBytes: (bytes: UInt64, label: String) {
        let (bytes, unit) = typedBytes ?? (draft.exactBytes, draft.unit)
        return (bytes, "\(unit.display(bytes, locale: locale)) \(unit.rawValue)")
    }

    /// The saved image matches the blank as it stands.
    private var sealed: Bool {
        guard record?.phase == .completed, let submitted else { return false }
        return submitted.requestedBytes == shownBytes.bytes && submitted.format == draft.format
            && submitted.encrypted == encrypt
    }

    private var blankCaption: String {
        let size = DisplayBytes.short(shownBytes.bytes)
        if draft.format == .raw {
            return String(localized: "Raw: the file is \(size) long from the start.")
        }
        if let start = ImageFootprint.recordedStartingLength(format: draft.format, filesystem: draft.filesystem, encrypted: encrypt,
                                                             logicalBytes: shownBytes.bytes, build: jobs.capabilities.build) {
            return String(localized: "Room for \(size). On this macOS build the file starts at \(DisplayBytes.short(start)) and grows as the image fills.")
        }
        return String(localized: "Room for \(size). The file starts small and grows as the image fills.")
    }

    private func chooseSize(_ bytes: UInt64, unit: ImageUnit) {
        do {
            try draft.applySize(bytes: bytes, unit: unit, locale: locale)
            issue = nil
        } catch { showSizeIssue() }
    }

    /// Moves the size to the next common size up or down. False when there
    /// is none in that direction, or when the field holds text that does
    /// not parse, which a step must not throw away.
    @discardableResult
    private func stepSize(up: Bool) -> Bool {
        guard createQualified, !creating, let typed = typedBytes,
              let next = BlankScale.step(from: typed.0, up: up, binary: binaryUnits,
                                         in: BlankScale.range(for: draft.filesystem)) else { return false }
        chooseSize(next, unit: BlankScale.unit(for: next, binary: binaryUnits))
        return true
    }

    private var record: JobRecord? {
        guard let submitted else { return nil }
        return jobs.records.first { $0.id == submitted.id }
    }

    private var creating: Bool { submitting || record?.phase.active == true }

    private var createQualified: Bool {
        jobs.capabilities.canCreate(draft.format, filesystem: draft.filesystem)
    }

    private var capabilityUnavailable: String? {
        if !createQualified {
            return String(localized: "Image creation needs qualification for this macOS build and app signing path.")
        }
        return nil
    }

    private var supportsEncryption: Bool {
        draft.filesystem == .apfs && jobs.capabilities.status(for: .createEncryptedImage, target: draft.format.target) == .qualified
    }

    private var canSave: Bool {
        capabilityUnavailable == nil && !jobs.journalUnavailable && (!encrypt || supportsEncryption)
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
        guard jobs.capabilities.canCreate(format, filesystem: draft.filesystem) else { return }
        let previous = field
        do {
            try draft.commitSize(locale: locale)
            issue = nil
        } catch { showSizeIssue() }
        let name = draft.filename as NSString
        if name.pathExtension.lowercased() == draft.format.fileExtension {
            draft.filename = name.deletingPathExtension + "." + format.fileExtension
        }
        draft.format = format
        if issue == nil { restoreFocus(previous) }
    }

    private func setFilesystem(_ filesystem: ImageFilesystem) {
        guard jobs.capabilities.canCreate(draft.format, filesystem: filesystem) else { return }
        let previous = field
        draft.filesystem = filesystem
        restoreFocus(previous == .volumeName && filesystem == .none ? .size : previous)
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
        guard canSave, !creating, chosen == nil, !panelOpen, let window else { return }
        let previous = field ?? .size
        do { try draft.commitSize(locale: locale) }
        catch { showSizeIssue(); return }
        if draft.filesystem.isBasicData, !draft.validVolumeName {
            issue = String(localized: "Use 1 to 11 uppercase letters, digits or underscores for the volume name.")
            restoreFocus(.volumeName)
            return
        }
        do { try draft.validateName() }
        catch {
            issue = draft.validFilename
                ? String(localized: "Enter an APFS volume name of up to 255 bytes without a leading dash, slash or control character.")
                : String(localized: "Enter a file name without slashes or control characters.")
            restoreFocus(draft.validFilename ? .volumeName : .filename)
            return
        }
        guard draft.filesystem.allowsImageSize(draft.alignedBytes) else {
            issue = draft.filesystem.isBasicData ? String(localized: "Enter a size from 256 MB to 50 GB.")
                : String(localized: "Enter at least 128 MB for this image.")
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
            guard destination.lastPathComponent.unicodeScalars.count <= ImageDraft.maximumFilenameCharacters else {
                issue = String(localized: "The file name is too long. Choose a shorter name.")
                restoreFocus(.filename)
                return
            }
            let draft = draft
            let encrypted = encrypt
            let capability = jobs.capabilities
            panelOpen = true
            Task {
                let plan = await Task.detached {
                    try? ImageCreationPlan.prepare(draft: draft, destination: destination, capability: capability, encrypted: encrypted)
                }.value
                panelOpen = false
                if let plan { chosen = plan }
                else {
                    issue = String(localized: "Choose a writable local folder and a new name with the selected extension.")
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
    let create: (ImagePassphrase?) -> Void
    @State private var credentials = NewImagePassword()
    @State private var destination: DestinationVolume?

    var body: some View {
        // A deep destination path wraps and scrolls instead of making the
        // sheet very tall; Cancel and Create stay reachable at the bottom.
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Create Disk Image").font(.title2.weight(.semibold))
                Text(plan.destination.path)
                    .textSelection(.enabled).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    if plan.encrypted { GridRow { Text("Encryption"); Text("AES-256") } }
                    if plan.filesystem != .none { GridRow { Text("Volume Name"); Text(plan.volumeName) } }
                    GridRow { Text("Requested Size"); Text(DisplayBytes.exact(plan.requestedBytes)) }
                    GridRow { Text("Logical Size"); Text(DisplayBytes.exact(plan.logicalBytes)) }
                    GridRow { Text("Format"); Text(plan.format.rawValue) }
                    GridRow {
                        Text("File System")
                        if plan.filesystem == .none { Text("None") } else { Text(plan.filesystem.rawValue) }
                    }
                }
                .monospacedDigit()
                if let destination {
                    DestinationGauge(destination: destination, needs: plan.logicalBytes)
                }
                if plan.encrypted {
                    NewImagePasswordFields(credentials: $credentials)
                }
                Text("Choose a new filename. This operation preserves existing files.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                    Button("Create Disk Image") {
                        if plan.encrypted {
                            guard let input = credentials.take() else { return }
                            create(input)
                        } else {
                            create(nil)
                        }
                    }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
        }
        .frame(width: 475).frame(maxHeight: 560)
        .task {
            let folder = plan.destination.deletingLastPathComponent()
            destination = await Task.detached { DestinationVolume.read(folder) }.value
        }
    }
}

struct NewImagePassword {
    var password = ""
    var confirmation = ""
    var mismatch = false

    mutating func take() -> ImagePassphrase? {
        guard password.utf8.elementsEqual(confirmation.utf8), let input = try? ImagePassphrase(password) else {
            mismatch = true
            return nil
        }
        self = Self()
        return input
    }
}

struct NewImagePasswordFields: View {
    @Binding var credentials: NewImagePassword

    var body: some View {
        Form {
            SecureField("Password", text: $credentials.password)
            SecureField("Confirm Password", text: $credentials.confirmation)
        }
        Text("Keep the password safe. You’ll need it to open this image.").foregroundStyle(.secondary)
        if credentials.mismatch {
            Label("Enter matching passwords of 1 to 255 UTF-8 bytes.", systemImage: "exclamationmark.circle")
        }
    }
}

struct WindowReference: NSViewRepresentable {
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
