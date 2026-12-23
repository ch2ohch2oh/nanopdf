import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let start = StartWindowController()
    private var quitting = false
    private var closingAll = false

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

    // MARK: Dock menu

    /// macOS adds the open windows, Hide and Quit by itself.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard !openWindows.isEmpty else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Close All Windows", action: #selector(closeAllWindows(_:)), keyEquivalent: "").target = self
        return menu
    }

    private var openWindows: [NSWindow] {
        NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.closable) }
    }

    /// Asks about unsaved changes first. Cancel keeps that window and the ones not closed yet.
    @objc func closeAllWindows(_ sender: Any?) {
        guard !closingAll else { return }
        closingAll = true
        let documents = NSDocumentController.shared
        // Choosing from the Dock leaves the app in the background, where a save prompt could go unseen.
        if documents.hasEditedDocuments { NSApp.activate() }
        documents.closeAllDocuments(withDelegate: self, didCloseAllSelector: #selector(documentController(_:didCloseAll:contextInfo:)), contextInfo: nil)
    }

    @objc private func documentController(_ controller: NSDocumentController, didCloseAll: Bool, contextInfo: UnsafeMutableRawPointer?) {
        if didCloseAll { openWindows.forEach { $0.close() } }
        // The last PDF's own check for showing recent files is already waiting, so clear the flag after it.
        DispatchQueue.main.async { self.closingAll = false }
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
            if !self.quitting, !self.closingAll, NSDocumentController.shared.documents.isEmpty { self.start.present() }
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

/// File > Pinned: the files pinned in the recent files window, so they're in reach while reading.
@MainActor
final class PinnedMenu: NSObject, NSMenuDelegate {
    static let shared = PinnedMenu(store: .shared)
    private let store: ReadingStore

    init(store: ReadingStore) { self.store = store }

    /// Built each time it opens, so pinning or unpinning shows straight away.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = store.recent().filter { $0.place.pinnedAt != nil }.map(\.url)
        guard !urls.isEmpty else {
            let none = NSMenuItem(title: "No Pinned PDFs", action: nil, keyEquivalent: "")
            none.isEnabled = false
            return menu.addItem(none)
        }
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        for (url, name) in zip(urls, names) {
            // Two files with one name are told apart by their folder.
            let title = names.filter { $0 == name }.count > 1 ? "\(name) — \(url.deletingLastPathComponent().lastPathComponent)" : name
            let item = NSMenuItem(title: title, action: #selector(open(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
    }

    @objc private func open(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { Opener.open(url) }
    }
}
