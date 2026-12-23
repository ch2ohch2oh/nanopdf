import AppKit
import PDFKit
import SwiftUI

enum Fit: String { case comfortable, width, page }

/// The scrolling page view. Keeps the reader's place when the size or zoom changes.
@MainActor
final class Canvas: PDFView {
    weak var model: ReaderModel?
    private(set) var fit: Fit? = .comfortable
    private var changingScale = false
    private var isReady = false
    /// Where to open the file. Window layout can resize the view several times before it settles.
    private var opening: PDFDestination?
    private var isOpening = false {
        didSet { if isReady, !isOpening, oldValue { prefetch() } }
    }
    private var downPoint = CGPoint.zero
    private var awaitingMouseUp = false
    private var downPage: Int?
    private var notePlace: (point: CGPoint, page: PDFPage)?
    private var scrollObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        displayMode = .singlePageContinuous
        displaysPageBreaks = true
        autoScales = false
        limitZoom()
        wantsLayer = true
        layerUsesCoreImageFilters = true
        updateNight()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: self)
        center.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: self)
        center.addObserver(self, selector: #selector(visiblePagesChanged), name: .PDFViewVisiblePagesChanged, object: self)
        center.addObserver(self, selector: #selector(updateNight), name: Night.changed, object: nil)
        center.addObserver(self, selector: #selector(scrollBarStyleChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ pdf: PDFDocument) {
        prefetcher.reset()
        document = pdf
        limitZoom()
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        guard let scroller else { return }
        let clip = scroller.contentView
        // Let the window's own canvas color show around the pages.
        scroller.drawsBackground = false
        clip.drawsBackground = false
        // PDFKit keeps a sideways bar switched on once shown. With this it can at least be hidden.
        scroller.autohidesScrollers = true
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model?.scrolled()
                self?.prefetch()
            }
        }
        startIfReady()
    }

    /// Swaps in another copy of the PDF, keeping the zoom and the place on the page.
    func replace(with pdf: PDFDocument, page index: Int, point: CGPoint?) {
        let fit = fit, scale = scaleFactor
        show(pdf)
        guard isReady else { return }
        restore(fit: fit, scale: scale)
        finishOpening()
        applyFit()
        layoutDocumentView()
        updateSidewaysScrollBar()
        if let page = pdf.page(at: index) {
            if let point { go(to: PDFDestination(page: page, at: point)) } else { go(to: page) }
        }
        hideSystemIcons()
        model?.zoomChanged()
    }

    var scroller: NSScrollView? { documentView?.enclosingScrollView }
    var scrollOrigin: CGPoint { scroller?.contentView.bounds.origin ?? .zero }

    // MARK: Zoom

    func setFit(_ newFit: Fit) {
        fit = newFit
        keepingPlace { applyFit() }
        if newFit == .page, let currentPage { go(to: currentPage) }
        model?.zoomChanged()
    }

    static let zoomRange: ClosedRange<CGFloat> = 0.2...6

    /// PDFKit goes back to its own limits whenever a document is set.
    private func limitZoom() {
        minScaleFactor = Self.zoomRange.lowerBound
        maxScaleFactor = Self.zoomRange.upperBound
    }

    func zoom(to scale: CGFloat) {
        fit = nil
        keepingPlace { setScale(min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, scale))) }
        model?.zoomChanged()
    }

    /// Zooms so that whatever is at this point in the view stays there.
    func zoom(to scale: CGFloat, around point: CGPoint) {
        guard let page = page(for: point, nearest: true), let scroller else { return zoom(to: scale) }
        let spot = convert(point, to: page)
        zoom(to: scale)
        let clip = scroller.contentView
        let now = clip.convert(convert(spot, from: page), from: self), wanted = clip.convert(point, from: self)
        var bounds = clip.bounds
        bounds.origin.x += now.x - wanted.x
        bounds.origin.y += now.y - wanted.y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroller.reflectScrolledClipView(clip)
    }

    /// Sets the zoom a file was last read with, before it first appears.
    func restore(fit: Fit?, scale: CGFloat?) {
        self.fit = fit
        if let scale { setScale(min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, scale))) }
    }

    func applyFit() {
        guard let fit, document != nil, bounds.width > 60, bounds.height > 60 else { return }
        let wide = scaleFactorForSizeToFit
        guard wide.isFinite, wide > 0 else { return }
        switch fit {
        case .comfortable: setScale(min(1.25, wide))
        case .width: setScale(wide)
        case .page:
            guard let page = currentPage ?? document?.page(at: 0) else { return }
            let box = page.bounds(for: displayBox)
            let height = page.rotation % 180 == 0 ? box.height : box.width
            setScale(min(wide, bounds.height / (height + pageBreakMargins.top + pageBreakMargins.bottom)))
        }
        // PDFKit's own fit leaves out the scroll bar and the gap between two pages.
        layoutDocumentView()
        // The document view is measured at 100%. Its on-screen width lags behind a zoom change, so work it out.
        if let content = documentView?.frame.width, content * scaleFactor > widthBesideScrollBar {
            setScale((widthBesideScrollBar - 1) / content)
        }
    }

    /// Allows for a classic scroll bar even if it isn't showing yet. Ask the scroll view, because
    /// PDFKit doesn't always follow the system's preferred style.
    private var widthBesideScrollBar: CGFloat {
        guard scroller?.scrollerStyle == .legacy else { return bounds.width }
        return bounds.width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    /// A sideways scroll bar otherwise lingers after the page fits again. PDFKit decides from sizes
    /// that are still changing, so check again once layout has settled.
    private func updateSidewaysScrollBar() {
        fixSidewaysScrollBar()
        DispatchQueue.main.async { [weak self] in self?.fixSidewaysScrollBar() }
    }

    private func fixSidewaysScrollBar() {
        guard let scroller, let content = documentView?.frame.width else { return }
        let needed = content * scaleFactor > widthBesideScrollBar + 0.5
        if scroller.hasHorizontalScroller != needed { scroller.hasHorizontalScroller = needed }
    }

    /// macOS can switch scroll bar styles at any time, including just after launch, which changes the room for the page.
    @objc private func scrollBarStyleChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isReady else { return }
            self.keepingPlace { self.applyFit() }
            self.model?.zoomChanged()
        }
    }

    private func setScale(_ scale: CGFloat) {
        guard abs(scaleFactor - scale) > 0.0005 else { return }
        changingScale = true
        scaleFactor = scale
        changingScale = false
    }

    /// Runs a layout change, then scrolls back to whatever was at the top of the view.
    func keepingPlace(_ change: () -> Void) {
        let place = isReady && !isOpening ? currentDestination : nil
        change()
        layoutDocumentView()
        updateSidewaysScrollBar()
        if isOpening { goToOpening() } else if let place { go(to: place) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else { return }
        if isReady {
            keepingPlace {
                super.setFrameSize(newSize)
                applyFit()
            }
            if fit == .page, let currentPage { go(to: currentPage) }
        } else {
            super.setFrameSize(newSize)
            startIfReady()
        }
        model?.zoomChanged()
    }

    private func startIfReady() {
        guard !isReady, document != nil, bounds.width > 60, bounds.height > 60 else { return }
        model?.restoreView()
        applyFit()
        layoutDocumentView()
        isReady = true
        updateSidewaysScrollBar()
        isOpening = true
        opening = model?.openingPlace()
        goToOpening()
        model?.canvasReady()
        Task.after(.milliseconds(500)) { [weak self] in self?.isOpening = false }
    }

    private func goToOpening() {
        if let opening { go(to: opening) } else { goToFirstPage(nil) }
    }

    /// Call before moving on the reader's behalf, so opening doesn't pull them back.
    func finishOpening() { isOpening = false }

    private var scrollMonitor: Any?

    /// PDFKit's inner scroll view keeps scroll events to itself, so catch them on their way in.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.zooms(with: event) == true } ? nil : event
        }
    }

    /// Zooms if this is a scroll over the page with ⌘ held. Returns false if it should scroll as usual.
    private func zooms(with event: NSEvent) -> Bool {
        guard event.window === window, let content = window?.contentView,
              let target = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? .zero),
              target.isDescendant(of: self) else { return false }
        finishOpening()
        guard event.modifierFlags.contains(.command) else { return false }
        // Don't keep zooming after the fingers have left the trackpad.
        let delta = event.scrollingDeltaY
        guard delta != 0, event.momentumPhase.isEmpty else { return true }
        // A trackpad reports many small distances, a mouse wheel one notch at a time.
        let change = event.hasPreciseScrollingDeltas ? delta * 0.005 : (delta > 0 ? 0.1 : -0.1)
        zoom(to: scaleFactor * exp(change), around: convert(event.locationInWindow, from: nil))
        return true
    }

    override func keyDown(with event: NSEvent) {
        finishOpening()
        super.keyDown(with: event)
    }

    @objc private func scaleChanged() {
        // Opening sets the zoom once. Pinching sets it many times over.
        if isReady, !isOpening { settleZoom() }
        // A pinch is the user's own zoom, so stop fitting.
        if !changingScale, isReady {
            fit = nil
            updateSidewaysScrollBar()
        }
        model?.zoomChanged()
    }

    @objc private func pageChanged() { model?.scrolled() }

    /// PDFKit adds its own comment icon to files that already have comments, just after a page appears.
    /// Ours works for new and old comments alike, so hide theirs.
    @objc private func visiblePagesChanged() {
        hideSystemIcons()
        prefetch()
    }

    // MARK: Prefetching

    private let prefetcher = Prefetcher()
    /// Set while a pinch or fit is still changing the zoom, when decoding ahead would be wasted.
    private var zoomSettling: Task<Void, Never>?

    private func settleZoom() {
        prefetcher.reset()
        zoomSettling?.cancel()
        zoomSettling = .after(.milliseconds(150)) { [weak self] in
            self?.zoomSettling = nil
            self?.prefetch()
        }
    }

    /// Starts decoding the pages the reader is heading towards. Cheap to call on every scroll.
    /// Waits while the file opens, as it only competes with PDFKit for the first page.
    private func prefetch() {
        guard isReady, !isOpening, zoomSettling == nil, let document, let window else { return }
        let indices = visiblePages.map { document.index(for: $0) }.filter { $0 != NSNotFound }
        guard let first = indices.min(), let last = indices.max() else { return }
        prefetcher.update(document, visible: first...last, scale: scaleFactor * window.backingScaleFactor, box: displayBox)
    }

    /// PDFKit doesn't repaint a page when only its comments change, so our marker would turn up late.
    /// Switching the page box and back is the one thing found to make it paint again.
    func redrawMarkers() {
        let box = displayBox
        keepingPlace {
            displayBox = box == .mediaBox ? .cropBox : .mediaBox
            displayBox = box
        }
        hideSystemIcons()
    }

    private func hideSystemIcons() {
        DispatchQueue.main.async { [weak self] in
            self?.documentView?.subviews.flatMap(\.subviews).forEach { if $0 is NSImageView { $0.isHidden = true } }
        }
    }

    @objc private func updateNight() {
        let on = Night.shared.isOn
        backgroundColor = .clear
        pageShadowsEnabled = !on
        contentFilters = on ? Night.pageFilters() : []
        scroller?.drawsBackground = false
        scroller?.contentView.drawsBackground = false
    }

    // MARK: Selecting text

    override func mouseDown(with event: NSEvent) {
        finishOpening()
        downPoint = convert(event.locationInWindow, from: nil)
        awaitingMouseUp = true
        downPage = model?.pageIndex
        model?.closeBubble()
        // Handle sticky notes ourselves. PDFKit would open its own pop-up, which skips undo.
        if let page = page(for: downPoint, nearest: false), let mark = Mark.at(convert(downPoint, to: page), on: page), mark.isSticky {
            awaitingMouseUp = false
            window?.makeFirstResponder(self)
            return track(mark, from: downPoint)
        }
        super.mouseDown(with: event)
        // PDFView may track the whole drag inside mouseDown, so mouseUp might never arrive.
        if let last = NSApp.currentEvent, last.type == .leftMouseUp { finishMouse(last) }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishMouse(event)
    }

    private func finishMouse(_ event: NSEvent) {
        guard awaitingMouseUp else { return }
        awaitingMouseUp = false
        let up = convert(event.locationInWindow, from: nil)
        let moved = hypot(up.x - downPoint.x, up.y - downPoint.y) > 3
        let click = downPoint, before = downPage
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // After following a link to another page, the click isn't meant for anything on that page.
            let landed = self.currentPage.flatMap { self.document?.index(for: $0) }
            let followedLink = before != nil && landed != nil && landed != before
            if let selection = self.selectedText {
                self.model?.selected(selection)
            } else if !moved, !followedLink, let page = self.page(for: click, nearest: false),
                      let mark = Mark.at(self.convert(click, to: page), on: page) {
                self.model?.clicked(mark)
            }
        }
    }

    /// Follows the pointer until the button is released: a click opens the note, a drag moves it.
    private func track(_ mark: Mark, from start: CGPoint) {
        let frame = convert(mark.annotation.bounds, from: mark.page)
        var offset = CGSize.zero, moved = false
        let ghost = NSView(frame: frame)
        ghost.wantsLayer = true
        ghost.layer?.backgroundColor = Ink.all[0].fill.withAlphaComponent(0.6).cgColor
        ghost.layer?.cornerRadius = 4
        while let event = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let point = convert(event.locationInWindow, from: nil)
            offset = CGSize(width: point.x - start.x, height: point.y - start.y)
            if !moved, hypot(offset.width, offset.height) > 3, model?.canAnnotate == true {
                moved = true
                addSubview(ghost)
            }
            ghost.setFrameOrigin(CGPoint(x: frame.minX + offset.width, y: frame.minY + offset.height))
            if event.type == .leftMouseUp { break }
        }
        ghost.removeFromSuperview()
        guard moved else { model?.clicked(mark); return }
        // Notes stay on the page they were made on.
        let center = convert(CGPoint(x: frame.midX + offset.width, y: frame.midY + offset.height), to: mark.page)
        model?.move(mark, to: Mark.stickyBounds(around: center, on: mark.page))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        guard model?.canAnnotate == true, let page = page(for: point, nearest: false) else { return menu }
        notePlace = (convert(point, to: page), page)
        let item = NSMenuItem(title: "Add Note Here", action: #selector(addNoteHere), keyEquivalent: "")
        item.target = self
        menu.insertItem(item, at: 0)
        if menu.items.count > 1 { menu.insertItem(.separator(), at: 1) }
        return menu
    }

    @objc private func addNoteHere() {
        if let notePlace { model?.addNote(at: notePlace.point, on: notePlace.page) }
    }

    /// Draws a small badge beside annotations that carry a comment. It's for the screen only.
    override func draw(_ page: PDFPage, to context: CGContext) {
        super.draw(page, to: context)
        for annotation in page.annotations {
            guard let badge = Mark(page: page, annotation: annotation).badge else { continue }
            context.saveGState()
            page.transform(context, for: displayBox)
            context.setFillColor(CGColor(srgbRed: 0.92, green: 0.5, blue: 0.1, alpha: 1))
            let body = CGRect(x: badge.minX, y: badge.minY + 2, width: badge.width, height: badge.height - 2)
            context.addPath(CGPath(roundedRect: body, cornerWidth: 2, cornerHeight: 2, transform: nil))
            context.move(to: CGPoint(x: badge.minX + 2, y: body.minY + 1))
            context.addLine(to: CGPoint(x: badge.minX + 2, y: badge.minY))
            context.addLine(to: CGPoint(x: badge.minX + 5, y: body.minY + 1))
            context.fillPath()
            context.restoreGState()
        }
    }

    var selectedText: PDFSelection? {
        guard let selection = currentSelection, let text = selection.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return selection
    }

    /// Converts page coordinates to this view's, measured from the top left.
    func frameFromTop(_ rect: CGRect, on page: PDFPage) -> CGRect {
        var result = convert(rect, from: page)
        if !isFlipped { result.origin.y = bounds.height - result.maxY }
        return result
    }
}

struct CanvasView: NSViewRepresentable {
    let canvas: Canvas
    func makeNSView(context: Context) -> Canvas { canvas }
    func updateNSView(_ view: Canvas, context: Context) {}
}
