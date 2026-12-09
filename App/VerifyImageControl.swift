import StorageCore
import SwiftUI

struct VerifyImageControl: View {
    let jobs: JobStore
    let attachment: UUID
    let name: String
    @State private var plan: ImageVerifyPlan?
    @State private var preparing = false
    @State private var failed = false

    var body: some View {
        Button("Verify APFS Container…") {
            preparing = true
            failed = false
            Task {
                do { plan = try await jobs.prepareVerify(attachment) }
                catch { failed = true }
                preparing = false
            }
        }
        .disabled(preparing)
        .help("Verify the unmounted container and its volumes")
        .sheet(item: $plan) { plan in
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
                    Button("Cancel") { self.plan = nil }.keyboardShortcut(.cancelAction)
                    Button("Verify APFS Container") {
                        self.plan = nil
                        Task {
                            do { try await jobs.submit(plan, name: name) }
                            catch { failed = true }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
        .alert("Verify Unavailable", isPresented: $failed) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("Refresh the image. Verify needs the same read-only attachment with every volume unmounted.")
        }
    }
}
