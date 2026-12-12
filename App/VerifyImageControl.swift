import StorageCore
import SwiftUI

struct ManagedImageCommands {
    let verify: (@MainActor () -> Void)?
    let eject: @MainActor () -> Void
}

struct ManagedImageControl: View {
    let jobs: JobStore
    let attachment: UUID
    let image: ManagedImage
    let name: String
    @Environment(\.openWindow) private var openWindow
    @State private var verifyPlan: ImageVerifyPlan?
    @State private var ejectPlan: ImageEjectPlan?
    @State private var preparing = false
    @State private var failed = false
    @State private var submitted: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if image.hasAPFS {
                    Button("Verify APFS Container…", action: verify)
                        .help("Verify the unmounted container and its volumes")
                }
                Button("Eject Image…", action: eject)
                if preparing { ProgressView().controlSize(.small) }
            }
            .disabled(preparing)
            if let record = jobs.records.first(where: { $0.id == submitted }) {
                HStack {
                    Text(phase(record.phase, verb: record.verb))
                    if let blocker = record.blockedBy { Text("Waiting for job \(blocker.uuidString.prefix(8))") }
                    Button("Show Activity") { openWindow(id: "activity") }.buttonStyle(.link)
                }
            }
        }
        .focusedSceneValue(\.managedImage, preparing ? nil : ManagedImageCommands(
            verify: image.hasAPFS ? verify : nil, eject: eject
        ))
        .sheet(item: $verifyPlan) { plan in
            VStack(alignment: .leading, spacing: 12) {
                Text("Verify APFS Container").font(.title2.weight(.semibold))
                Text(name).textSelection(.enabled)
                LabeledContent("Device Identifier", value: plan.disk.rawValue)
                LabeledContent("APFS Container", value: plan.container.rawValue)
                LabeledContent("Volumes", value: plan.volumes.map(\.rawValue).joined(separator: ", "))
                Text("The checker will read the container and all its volumes. They will stay unmounted.")
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { verifyPlan = nil }.keyboardShortcut(.cancelAction)
                    Button("Verify APFS Container") {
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
            .frame(width: 480)
        }
        .sheet(item: $ejectPlan) { plan in
            VStack(alignment: .leading, spacing: 12) {
                Text("Eject Disk Image").font(.title2.weight(.semibold))
                Text(name).textSelection(.enabled)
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
            .frame(width: 480)
        }
        .alert("Disk Image Unavailable", isPresented: $failed) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Refresh the disk list and check Activity. The original read-only image must be attached with all volumes unmounted.")
        }
    }

    private func verify() {
        guard !preparing, verifyPlan == nil, ejectPlan == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { verifyPlan = try await jobs.prepareVerify(attachment) }
            catch { failed = true }
        }
    }

    private func eject() {
        guard !preparing, verifyPlan == nil, ejectPlan == nil else { return }
        preparing = true
        Task {
            defer { preparing = false }
            do { ejectPlan = try await jobs.prepareEject(attachment) }
            catch { failed = true }
        }
    }
}
