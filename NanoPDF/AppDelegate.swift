import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let start = StartWindowController()
    private var quitting = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        Night.apply()
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate()
    }

    // AppKit calls this at launch, and when the Dock icon is clicked, if no document is open.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        start.present()
        return true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        quitting = true
        // If the user cancels a save prompt the app keeps running, so clear the flag afterwards.
        DispatchQueue.main.async { self.quitting = false }
        return .terminateNow
    }

    /// Opens the download page in the browser. The app itself never goes online.
    @objc func checkForUpdates(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/ch2ohch2oh/nanopdf/releases/latest")!)
    }

    func refreshStartWindow() {
        if start.window?.isVisible == true { start.present() }
    }

    func documentOpened() { start.close() }

    func documentClosed() {
        DispatchQueue.main.async {
            if !self.quitting, NSDocumentController.shared.documents.isEmpty { self.start.present() }
        }
    }
}

/// Makes Clear Menu, under Open Recent, clear unpinned history in the start window.
final class DocumentController: NSDocumentController {
    override func clearRecentDocuments(_ sender: Any?) {
        super.clearRecentDocuments(sender)
        ReadingStore.shared.clearRecent()
        (NSApp.delegate as? AppDelegate)?.refreshStartWindow()
    }
}

@MainActor
enum Opener {
    static func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    static func choose() { NSDocumentController.shared.openDocument(nil) }
}
