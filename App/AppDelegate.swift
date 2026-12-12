import AppKit
import StorageCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let jobs = JobStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                           name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func didWake() {
        Task { await jobs.reconcile() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard jobs.hasStarted else { return .terminateNow }
        Task {
            guard await jobs.hasActiveJobs() else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            let alert = NSAlert()
            alert.messageText = String(localized: "Disk Operations Are Running")
            alert.informativeText = String(localized: "Keep Festplattenwerkstatt open or quit after the active jobs finish.")
            alert.addButton(withTitle: String(localized: "Keep Open"))
            alert.addButton(withTitle: String(localized: "Quit After Jobs Finish"))
            let decision: NSApplication.ModalResponse
            if let window = sender.keyWindow, window.attachedSheet == nil {
                decision = await withCheckedContinuation { continuing in
                    alert.beginSheetModal(for: window) { continuing.resume(returning: $0) }
                }
            } else {
                decision = alert.runModal()
            }
            guard decision == .alertSecondButtonReturn else {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await jobs.waitForJobs()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
