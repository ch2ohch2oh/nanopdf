import AppKit
import SwiftUI

@MainActor
final class ReaderWindowController: NSWindowController, NSToolbarDelegate, NSMenuItemValidation {
    let model: ReaderModel
    private(set) weak var infoPopover: NSPopover?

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
        let host = NSHostingView(rootView: ReaderView(model: model))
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
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Toolbar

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
        case .trailing: item.view = host(TrailingControls(model: model))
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
        if let infoPopover, infoPopover.isShown { return infoPopover.close() }
        guard let button = window?.toolbar?.items.first(where: { $0.itemIdentifier == .leading }) else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: PDFInfoView(info: PDFInfo(model)))
        popover.show(relativeTo: button)
        infoPopover = popover
    }
    @objc func showSearch(_ sender: Any?) { model.openSearch() }
    @objc func findNext(_ sender: Any?) { model.step(1) }
    @objc func findPrevious(_ sender: Any?) { model.step(-1) }
    @objc func toggleContents(_ sender: Any?) { model.panelOpen.toggle() }
    @objc func zoomIn(_ sender: Any?) { model.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { model.zoomOut() }
    @objc func comfortableSize(_ sender: Any?) { model.canvas.setFit(.comfortable) }
    @objc func fitWidth(_ sender: Any?) { model.canvas.setFit(.width) }
    @objc func fitPage(_ sender: Any?) { model.canvas.setFit(.page) }
    @objc func toggleTwoPages(_ sender: Any?) { model.toggleTwoPages() }
    @objc func rotatePages(_ sender: Any?) { model.rotate() }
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
        case #selector(toggleContents(_:)): item.title = model.panelOpen ? "Hide Contents" : "Show Contents"
        case #selector(toggleTwoPages(_:)): item.state = model.twoPages ? .on : .off
        case #selector(toggleNight(_:)):
            item.state = Night.shared.isOn ? .on : .off
            return true
        case #selector(fitWidth(_:)): item.state = model.fit == .width ? .on : .off
        case #selector(fitPage(_:)): item.state = model.fit == .page ? .on : .off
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
