import StorageCore
import SwiftUI

struct ManagedImageCommands {
    let verify: (@MainActor () -> Void)?
    let skipSnapshots: (@MainActor () -> Void)?
    let eject: (@MainActor () -> Void)?
    let unmount: (@MainActor () -> Void)?
}

struct ManagedImageControl: View {
    let jobs: JobStore
    let attachment: UUID
    let image: ManagedImage
    let name: String
    /// The inventory the previews draw their disk map from.
    var snapshot: InventorySnapshot?
    @Environment(\.openWindow) private var openWindow
    @State private var verifyPlan: ImageVerifyPlan?
    @State private var unmountPlan: ImageUnmountPlan?
    @State private var ejectPlan: ImageEjectPlan?
    @State private var preparing = false
    @State private var failed = false
    @State private var submitted: UUID?

    private var canSkipSnapshots: Bool {
        image.hasAPFS && image.mountedVolume == nil &&
            jobs.capabilities.status(for: .verifyWithoutSnapshots, target: image.format.target) == .qualified
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let volume = image.mountedVolume {
                    Text(volume.rawValue)
                    Button("Unmount Volume…", action: unmount)
                } else {
                    if image.hasAPFS {
                        Button("Verify APFS Container…", action: verify)
                            .help("Verify the unmounted container and its volumes")
                        if canSkipSnapshots {
                            Menu {
                                Button("Verify Without Snapshots…", action: verifyPartial)
                            } label: { Label("Verification Options", systemImage: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize().labelStyle(.iconOnly)
                        }
                    }
                    Button("Eject Image…", action: eject)
                }
                if preparing { ProgressView().controlSize(.small) }
            }
            .disabled(preparing)
            if image.mountedVolume != nil {
                Text("Unmount the read-only volume before verifying or ejecting the image.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let record = jobs.records.first(where: { $0.id == submitted }) {
                if record.result == .busy {
                    Text("The disk image is busy. Close files using it and try again.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Text(phase(record.phase, verb: record.verb))
                    if let blocker = record.blockedBy { Text("Waiting for job \(blocker.uuidString.prefix(8))") }
                    Button("Show Activity") { openWindow(id: "activity") }.buttonStyle(.link)
                }
            }
        }
        .focusedSceneValue(\.managedImage, preparing ? nil : ManagedImageCommands(
            verify: image.hasAPFS && image.mountedVolume == nil ? verify : nil,
            skipSnapshots: canSkipSnapshots ? verifyPartial : nil,
            eject: image.mountedVolume == nil ? eject : nil,
            unmount: image.mountedVolume == nil ? nil : unmount
        ))
        .sheet(item: $unmountPlan) { plan in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Unmount Volume").font(.title2.weight(.semibold))
                    Text(name).textSelection(.enabled)
                    map(target: plan.volume, marking: [plan.volume], naming: [plan.volume])
                    LabeledContent("Device Identifier", value: plan.volume.rawValue)
                    LabeledContent("Mount Point", value: plan.mountPoint)
                    Text("The volume will become unavailable. The disk image will stay attached.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel") { unmountPlan = nil }.keyboardShortcut(.cancelAction)
                        Button("Unmount Volume") {
                            unmountPlan = nil
                            submitted = plan.id
                            Task {
                                do { try await jobs.submit(plan, name: name) }
                                catch { failed = true }
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
            }
            .frame(width: 480).frame(maxHeight: 540)
        }
        .sheet(item: $verifyPlan) { plan in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(plan.skipSnapshots ? "Verify Without Snapshots" : "Verify APFS Container").font(.title2.weight(.semibold))
                    Text(name).textSelection(.enabled)
                    map(target: plan.container, marking: [plan.container], naming: [plan.container] + plan.volumes)
                    LabeledContent("Device Identifier", value: plan.disk.rawValue)
                    LabeledContent("APFS Container", value: plan.container.rawValue)
                    LabeledContent("Volumes", value: plan.volumes.map(\.rawValue).joined(separator: ", "))
                    if plan.skipSnapshots {
                        Text("Snapshots will be skipped. A successful check won’t tell you whether their contents are intact.")
                    }
                    Text("The checker will read the container and all its volumes. They will stay unmounted.")
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel") { verifyPlan = nil }.keyboardShortcut(.cancelAction)
                        Button(plan.skipSnapshots ? "Verify Without Snapshots" : "Verify APFS Container") {
                            verifyPlan = nil
                            submitted = plan.id
                            Task {
                                do { try await jobs.submit(plan, name: name) }
                                catch { failed = true }
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
            }
            .frame(width: 480).frame(maxHeight: 540)
        }
        .sheet(item: $ejectPlan) { plan in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Eject Disk Image").font(.title2.weight(.semibold))
                    Text(name).textSelection(.enabled)
                    map(target: plan.attachment.disk, marking: [plan.attachment.disk], naming: plan.devices)
                    LabeledContent("Device Identifier", value: plan.attachment.disk.rawValue)
                    LabeledContent("Logical Size", value: DisplayBytes.exact(plan.attachment.logicalBytes))
                    Text("The following devices will disappear from Disks. The image file will stay on disk.")
                    Text(plan.devices.map(\.rawValue).joined(separator: ", ")).textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button("Cancel") { ejectPlan = nil }.keyboardShortcut(.cancelAction)
                        Button("Eject Image") {
                            ejectPlan = nil
                            submitted = plan.id
                            Task {
                                do {
                                    try await jobs.submit(plan, name: name)
                                    openWindow(id: "activity")
                                } catch { failed = true }
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
                .padding(24)
            }
            .frame(width: 480).frame(maxHeight: 540)
        }
        .alert("Disk Image Unavailable", isPresented: $failed) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Refresh the disk list and check Activity. The original image and its mount state must match the preview.")
        }
    }

    @ViewBuilder
    private func map(target: DiskID, marking: [DiskID], naming: [DiskID]) -> some View {
        // Only while the inventory still shows this image under its name:
        // BSD names are reused once a device goes.
        if let snapshot, let device = snapshot.nodes[image.disk], device.id.registryEntry == image.registryID,
           let node = snapshot.nodes[target], snapshot.ancestors(of: node).first?.disk == image.disk,
           let preview = CutawayPreview(target: target, marking: marking, naming: naming, snapshot: snapshot) {
            preview.padding(.vertical, 4)
        }
    }

    private func unmount() {
        guard !preparing, image.mountedVolume != nil, verifyPlan == nil, ejectPlan == nil, unmountPlan == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { unmountPlan = try await jobs.prepareUnmount(attachment) }
            catch { failed = true }
        }
    }

    private func verify() { prepareVerification(skipSnapshots: false) }
    private func verifyPartial() { prepareVerification(skipSnapshots: true) }

    private func prepareVerification(skipSnapshots: Bool) {
        guard !preparing, image.mountedVolume == nil, verifyPlan == nil, ejectPlan == nil, unmountPlan == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { verifyPlan = try await jobs.prepareVerify(attachment, skipSnapshots: skipSnapshots) }
            catch { failed = true }
        }
    }

    private func eject() {
        guard !preparing, image.mountedVolume == nil, verifyPlan == nil, ejectPlan == nil, unmountPlan == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { ejectPlan = try await jobs.prepareEject(attachment) }
            catch { failed = true }
        }
    }
}
