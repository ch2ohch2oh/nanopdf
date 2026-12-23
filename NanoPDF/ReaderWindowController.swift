import AppKit
import SwiftUI

@MainActor
final class ReaderWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation {
    let model: ReaderModel
    private(set) var infoWindow: NSWindow?

    init(model: ReaderModel) {
        self.model = model
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.minSize = NSSize(width: 520, height: 400)
        window.contentMinSize = NSSize(width: 520, height: 340)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .line
        window.backgroundColor = Theme.chrome
        window.toolbarStyle = .unified
        window.isRestorable = false
        window.tabbingMode = .automatic
        let host = NSHostingView(rootView: ReaderView(model: model) { [weak self] width in
            self?.resizeToolbar(width)
        })
        host.sizingOptions = []
        window.contentView = host

        let toolbar = NSToolbar(identifier: "Reader")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.center]
        window.toolbar = toolbar

        window.setContentSize(NSSize(width: 1080, height: 820))
        window.center()
        window.setFrameAutosaveName("Reader")
        window.initialFirstResponder = model.canvas
        shouldCascadeWindows = true
        model.titleChanged = { [weak self] in self?.refresh(.leading) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Toolbar

    private func resizeToolbar(_ width: CGFloat) {
        let wasCompact = model.compact
        let titleWidth = model.toolbarTitleWidth
        model.width = width
        if titleWidth != model.toolbarTitleWidth { refresh(.leading) }
        if wasCompact != model.compact { refresh(.center) }
    }

    /// AppKit keeps the size an item had, even when its SwiftUI content grows or shrinks, so give it a new view.
    private func refresh(_ id: NSToolbarItem.Identifier) {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == id }) else { return }
        item.view = id == .leading ? host(LeadingControls(model: model)) : host(CenterControls(model: model))
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.leading, .flexibleSpace, .center, .flexibleSpace, .trailing]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.isBordered = false
        item.visibilityPriority = .high
        switch id {
        case .leading: item.view = host(LeadingControls(model: model))
        case .center: item.view = host(CenterControls(model: model))
        case .trailing: item.view = host(TrailingControls(model: model) { [weak self] in self?.showInfo(nil) })
        default: return nil
        }
        return item
    }

    private func host(_ view: some View) -> NSView {
        let host = NSHostingView(rootView: view)
        host.sizingOptions = [.intrinsicContentSize]
        return host
    }

    // MARK: Menu commands

    @objc func showInfo(_ sender: Any?) {
        if let infoWindow, infoWindow.isKeyWindow { return infoWindow.close() }
        let isNew = infoWindow == nil
        let info = infoWindow ?? PDFInfoView.makeWindow()
        info.title = "\(model.fileName) Info"
        let content = NSHostingView(rootView: PDFInfoView(info: PDFInfo(model)))
        info.contentView = content
        info.setContentSize(content.fittingSize)
        if isNew, let frame = window?.frame {
            info.setFrameTopLeftPoint(NSPoint(x: frame.midX - info.frame.width / 2, y: frame.maxY - 120))
        }
        info.makeKeyAndOrderFront(nil)
        // With keyboard navigation on, the Finder button would look selected. Tab still reaches it.
        info.makeFirstResponder(nil)
        infoWindow = info
    }
    @objc func showSearch(_ sender: Any?) { model.openSearch() }
    @objc func findNext(_ sender: Any?) { model.step(1) }
    @objc func findPrevious(_ sender: Any?) { model.step(-1) }
    @objc func toggleContents(_ sender: Any?) { model.panelOpen.toggle() }
    @objc func showContents(_ sender: Any?) { model.show(.contents) }
    @objc func showPages(_ sender: Any?) { model.show(.pages) }
    @objc func showNotes(_ sender: Any?) { model.show(.notes) }
    @objc func zoomIn(_ sender: Any?) { model.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { model.zoomOut() }
    @objc func actualSize(_ sender: Any?) { model.canvas.zoom(to: 1) }
    @objc func comfortableSize(_ sender: Any?) { model.canvas.setFit(.comfortable) }
    @objc func fitWidth(_ sender: Any?) { model.canvas.setFit(.width) }
    @objc func fitPage(_ sender: Any?) { model.canvas.setFit(.page) }
    @objc func toggleTwoPages(_ sender: Any?) { model.toggleTwoPages() }
    @objc func rotateLeft(_ sender: Any?) { model.rotate(clockwise: false) }
    @objc func rotateRight(_ sender: Any?) { model.rotate() }
    @objc func toggleNight(_ sender: Any?) { Night.shared.isOn.toggle() }
    @objc func highlightText(_ sender: Any?) { model.apply(.highlight) }
    @objc func underlineText(_ sender: Any?) { model.apply(.underline) }
    @objc func strikeText(_ sender: Any?) { model.apply(.strikethrough) }
    @objc func commentOnText(_ sender: Any?) { model.startComment() }
    @objc func addNote(_ sender: Any?) { model.addNoteInView() }
    @objc func copyAllNotes(_ sender: Any?) { model.copyNotes() }
    @objc func goBackInHistory(_ sender: Any?) { model.canvas.goBack(sender) }
    @objc func goForwardInHistory(_ sender: Any?) { model.canvas.goForward(sender) }
    @objc func previousPage(_ sender: Any?) { model.go(toPage: max(0, model.pageIndex - (model.twoPages ? 2 : 1))) }
    @objc func nextPage(_ sender: Any?) { model.go(toPage: min(model.pageCount - 1, model.pageIndex + (model.twoPages ? 2 : 1))) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleContents(_:)): item.title = model.panelOpen ? "Hide Sidebar" : "Show Sidebar"
        case #selector(showContents(_:)): item.state = model.panelOpen && model.panel == .contents ? .on : .off
        case #selector(showPages(_:)): item.state = model.panelOpen && model.panel == .pages ? .on : .off
        case #selector(showNotes(_:)): item.state = model.panelOpen && model.panel == .notes ? .on : .off
        case #selector(toggleTwoPages(_:)): item.state = model.twoPages ? .on : .off
        case #selector(toggleNight(_:)):
            item.state = Night.shared.isOn ? .on : .off
            return true
        case #selector(fitWidth(_:)): item.state = model.fit == .width ? .on : .off
        case #selector(fitPage(_:)): item.state = model.fit == .page ? .on : .off
        case #selector(actualSize(_:)): item.state = model.fit == nil && model.zoomText == "100%" ? .on : .off
        case #selector(comfortableSize(_:)): item.state = model.fit == .comfortable ? .on : .off
        case #selector(goBackInHistory(_:)): return model.canvas.canGoBack
        case #selector(goForwardInHistory(_:)): return model.canvas.canGoForward
        case #selector(highlightText(_:)), #selector(underlineText(_:)), #selector(strikeText(_:)), #selector(commentOnText(_:)):
            return model.canAnnotate && model.hasTarget
        case #selector(addNote(_:)): return model.canAnnotate && !model.isLocked
        case #selector(findNext(_:)), #selector(findPrevious(_:)): return !model.matches.isEmpty
        default: break
        }
        return !model.isLocked
    }

    override func cancelOperation(_ sender: Any?) { model.escape() }
}

private extension NSToolbarItem.Identifier {
    static let leading = Self("leading")
    static let center = Self("center")
    static let trailing = Self("trailing")
}
