import AppKit
import PDFKit
import SwiftUI

@MainActor
@Observable
final class ReaderModel {
    enum Panel { case contents, pages, notes }

    struct Bubble {
        var frame: CGRect
        /// Set when the bubble belongs to an existing annotation.
        var mark: Mark?
        var isWriting = false
    }

    struct Toast: Equatable {
        var text: String
        var canUndo = false
        var id = UUID()
    }

    @ObservationIgnored weak var document: PDFFileDocument?
    @ObservationIgnored private(set) var pdf: PDFDocument
    /// Needed again if the file is read from disk a second time.
    @ObservationIgnored private var password: String?
    @ObservationIgnored let canvas = Canvas(frame: .zero)

    private(set) var chapters: [Chapter] = []
    private(set) var pageCount = 0
    private(set) var pageIndex = 0
    private(set) var chapterIndex: Int?
    private(set) var zoom: CGFloat = 1
    private(set) var fit: Fit? = .comfortable
    private(set) var twoPages = false
    var width: CGFloat = 1000
    var isLocked = false
    var edited = false {
        didSet {
            if edited && showingSaved {
                savedIndicatorTask?.cancel()
                showingSaved = false
            }
        }
    }
    private(set) var showingSaved = false
    @ObservationIgnored private var savedIndicatorTask: Task<Void, Never>?

    var panelOpen = false {
        // The keyboard may have been in the sidebar. Hand it back, unless something is being typed elsewhere.
        didSet { if !panelOpen, !(canvas.window?.firstResponder is NSText) { focusPage() } }
    }
    /// Set to move the keyboard into the sidebar, which clears it.
    var panelWantsFocus = false
    /// The note last opened from the sidebar, where the arrow keys carry on from.
    private(set) var pickedNote: Note.ID?
    var panel = Panel.contents
    var collapsed: Set<Int> = []
    /// Bumped when a page's highlights change so its thumbnail redraws.
    private(set) var pageVersions: [Int: Int] = [:]
    private(set) var rotation = 0

    private(set) var bubble: Bubble?
    /// The comment being written in the bubble.
    var draft = "" { didSet { if draft != oldValue { document?.refreshEdited() } } }
    /// A sticky note that's on the page but has no text yet. It goes away again if it stays empty.
    @ObservationIgnored private var pendingNote: Mark?
    @ObservationIgnored var typingInForm = false
    private var notesByPage: [Int: [Note]] = [:]
    @ObservationIgnored private var notesLoaded = false
    private(set) var toast: Toast?
    var ink = Ink.all[0]

    private(set) var searching = false
    private(set) var searchOpen = false
    private(set) var searchFocus = 0
    var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    private(set) var matches: [PDFSelection] = []
    private(set) var matchIndex: Int?

    /// What the reader last picked. It stays current until they scroll.
    @ObservationIgnored private var picked: (page: Int, chapter: Int?, origin: CGPoint)?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var paintTask: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var toastHovered = false
    @ObservationIgnored var undoToastTime = Duration.seconds(6)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var searchStart = 0

    private let defaults: UserDefaults
    private static let sidebarKey = "sidebarWidth"
    private var preferredPanelWidth: CGFloat?

    init(document: PDFFileDocument, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferredPanelWidth = (defaults.object(forKey: Self.sidebarKey) as? Double).map { CGFloat($0) }
        self.document = document
        pdf = document.pdf
        fileName = document.displayName ?? ""
        canvas.model = self
        isLocked = pdf.isLocked
        observeSearch()
        observeForms()
        if !isLocked { load() }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// The space between the sidebar button and the zoom controls, which take less of it in narrow windows.
    var toolbarTitleWidth: CGFloat { min(260, width / 2 - (compact ? 260 : 280)) }
    /// Any shorter and the name is cut down to a few meaningless letters.
    var showsToolbarTitle: Bool { toolbarTitleWidth >= 90 }
    var compact: Bool { width < Theme.toolbarCompactWidth }

    // Keep space for the search box and annotation controls, even in the smallest window.
    private func boundedPanelWidth(_ value: CGFloat) -> CGFloat {
        max(212, min(value, 400, width / 2, width - 308))
    }

    func panelWidth(offset: CGFloat = 0) -> CGFloat {
        let preferred = preferredPanelWidth ?? min(240, width * 0.3)
        // Start a drag at the visible divider even when the saved size is currently constrained.
        return boundedPanelWidth(boundedPanelWidth(preferred) + offset)
    }

    func resizePanel(by offset: CGFloat) {
        let newWidth = panelWidth(offset: offset)
        guard newWidth != panelWidth() else { return }
        preferredPanelWidth = newWidth
        defaults.set(Double(newWidth), forKey: Self.sidebarKey)
    }

    func resetPanelWidth() {
        preferredPanelWidth = nil
        defaults.removeObject(forKey: Self.sidebarKey)
    }

    /// Shown in the toolbar. The document updates it when the file gets a new name.
    var fileName: String { didSet { if fileName != oldValue { titleChanged?() } } }
    @ObservationIgnored var titleChanged: (() -> Void)?

    private func load() {
        pageCount = pdf.pageCount
        chapters = Chapter.list(from: pdf)
        if chapters.isEmpty { panel = .pages }
        if chapters.count > 60 { collapsed = Set(chapters.filter(\.hasChildren).map(\.id)) }
        canvas.show(pdf)
    }

    func unlock(with password: String) -> Bool {
        guard pdf.unlock(withPassword: password), !pdf.isLocked else { return false }
        self.password = password
        isLocked = false
        load()
        return true
    }

    /// Shows a fresh copy of the file in the same place. Anything not saved is gone, including what's being written.
    func reload(_ fresh: PDFDocument) {
        bubble = nil
        pendingNote = nil
        typingInForm = false
        closeSearch()
        toast = nil
        picked = nil
        let page = pageIndex, point = canvas.currentDestination?.point

        pdf = fresh
        if pdf.isLocked, let password { pdf.unlock(withPassword: password) }
        isLocked = pdf.isLocked
        notesByPage = [:]
        guard !isLocked else { return }
        pageCount = pdf.pageCount
        chapters = Chapter.list(from: pdf)
        for index in 0..<pageCount {
            pdf.page(at: index)?.rotation += rotation
            pageVersions[index, default: 0] += 1
        }
        canvas.replace(with: pdf, page: min(page, pageCount - 1), point: point)
        if notesLoaded {
            notesLoaded = false
            loadNotes()
        }
        document?.refreshEdited()
    }

    // MARK: Place in the document

    /// Where the reader left off, or nil for the start.
    func openingPlace() -> PDFDestination? {
        guard let url = document?.fileURL, let place = ReadingStore.shared.place(for: url),
              let page = pdf.page(at: place.page) else { return nil }
        let box = page.bounds(for: canvas.displayBox)
        return PDFDestination(page: page, at: CGPoint(x: place.x ?? box.minX, y: place.y ?? box.maxY))
    }

    /// Brings back the zoom and page layout this file was last read with.
    func restoreView() {
        guard let url = document?.fileURL, let place = ReadingStore.shared.place(for: url) else { return }
        if place.twoPages == true {
            twoPages = true
            canvas.displayMode = .twoUpContinuous
        }
        if let name = place.fit, let fit = Fit(rawValue: name) { canvas.restore(fit: fit, scale: nil) }
        else if let scale = place.scale { canvas.restore(fit: nil, scale: scale) }
    }

    func canvasReady() {
        zoomChanged()
        scrolled()
    }

    func scrolled() {
        guard !isLocked, pageCount > 0 else { return }
        let origin = canvas.scrollOrigin
        closeBubble()
        if let picked, abs(picked.origin.y - origin.y) < 3, abs(picked.origin.x - origin.x) < 3 {
            setPlace(page: picked.page, chapter: picked.chapter)
        } else {
            picked = nil
            if let page = canvas.currentPage { setPlace(page: pdf.index(for: page), chapter: nil) }
        }
        saveTask?.cancel()
        saveTask = .after(.milliseconds(600)) { [weak self] in self?.saveReadingPosition() }
    }

    private func setPlace(page: Int, chapter: Int?) {
        if pageIndex != page { pageIndex = page }
        let current = chapter ?? chapters.last { $0.page <= page && ($0.page < page || isPast($0)) }?.id
            ?? chapters.first { $0.page == page }?.id
        if chapterIndex != current { chapterIndex = current }
    }

    /// Whether a section on the current page starts above the upper third of the view.
    private func isPast(_ chapter: Chapter) -> Bool {
        guard let top = chapter.top, let page = pdf.page(at: chapter.page) else { return true }
        if chapters.first(where: { $0.page == chapter.page })?.id == chapter.id { return true }
        return canvas.frameFromTop(CGRect(x: 0, y: top, width: 1, height: 1), on: page).minY < canvas.bounds.height * 0.35
    }

    func go(toPage index: Int) {
        guard let page = pdf.page(at: index) else { return }
        canvas.finishOpening()
        canvas.go(to: page)
        pick(page: index, chapter: nil)
    }

    func go(to chapter: Chapter) {
        guard let page = pdf.page(at: chapter.page) else { return }
        scroll(to: chapter.top.map { $0 + 12 }, on: page)
        pick(page: chapter.page, chapter: chapter.id)
    }

    /// Brings a height on the page to the top of the view. Without one, or on a turned page, goes to the page itself.
    private func scroll(to y: CGFloat?, on page: PDFPage) {
        canvas.finishOpening()
        guard let y, page.rotation % 360 == 0 else { return canvas.go(to: page) }
        let box = page.bounds(for: canvas.displayBox)
        canvas.go(to: PDFDestination(page: page, at: CGPoint(x: box.minX, y: min(box.maxY, y))))
    }

    private func pick(page: Int, chapter: Int?) {
        picked = (page, chapter, canvas.scrollOrigin)
        setPlace(page: page, chapter: chapter)
    }

    // MARK: Sidebar

    /// Opens the sidebar on a tab, ready for the arrow keys.
    func show(_ panel: Panel) {
        guard !isLocked else { return }
        self.panel = panel
        panelOpen = true
        panelWantsFocus = true
    }

    /// Rows whose parents are all expanded.
    var visibleChapters: [Chapter] {
        var hidden: Set<Int> = []
        return chapters.filter { chapter in
            guard let parent = chapter.parent else { return true }
            if hidden.contains(parent) || collapsed.contains(parent) {
                hidden.insert(chapter.id)
                return false
            }
            return true
        }
    }

    /// The current section, or its nearest visible parent.
    func currentChapter(in rows: [Chapter]) -> Int? {
        let visible = Set(rows.map(\.id))
        var id = chapterIndex
        while let now = id, !visible.contains(now) { id = chapters[now].parent }
        return id
    }

    /// Up and down in the sidebar.
    func movePanel(by step: Int) {
        func next(_ current: Int?, _ count: Int) -> Int? {
            guard let current else { return count > 0 ? 0 : nil }
            let index = current + step
            return (0..<count).contains(index) ? index : nil
        }
        switch panel {
        case .contents:
            let rows = visibleChapters, current = currentChapter(in: rows)
            if let index = next(rows.firstIndex { $0.id == current }, rows.count) { go(to: rows[index]) }
        case .pages:
            if let index = next(pageIndex, pageCount) { go(toPage: index) }
        case .notes:
            let notes = notes
            if let current = notes.firstIndex(where: { $0.id == pickedNote }) {
                if let index = next(current, notes.count) { go(to: notes[index], opening: false) }
            } else if let note = notes.first(where: { $0.page >= pageIndex }) ?? notes.last {
                go(to: note, opening: false)
            }
        }
    }

    /// Leaves the keyboard with the page after a click, so Space and the arrows scroll what was just opened.
    func clickPanelRow(_ go: () -> Void) {
        // First, because opening a note may then move the keyboard into its comment.
        focusPage()
        go()
    }

    /// Return in the sidebar: opens the note, or gives the keyboard back to the page.
    func choosePanelRow() {
        if panel == .notes, let note = notes.first(where: { $0.id == pickedNote }) { go(to: note) } else { focusPage() }
    }

    /// Right and left in the contents: open or close a chapter, or step into it or out of it.
    func expandPanel(_ open: Bool) {
        guard panel == .contents, let id = currentChapter(in: visibleChapters) else { return }
        let chapter = chapters[id], isOpen = chapter.hasChildren && !collapsed.contains(id)
        if open {
            if isOpen { movePanel(by: 1) } else { collapsed.remove(id) }
        } else if isOpen {
            collapsed.insert(id)
        } else if let parent = chapter.parent {
            go(to: chapters[parent])
        }
    }

    /// Returns false and explains why if the text isn't a page in this document.
    func go(toPageText text: String) -> Bool {
        guard let number = Int(text.trimmingCharacters(in: .whitespaces)), (1...max(1, pageCount)).contains(number) else {
            showMessage("Enter a page from 1 to \(pageCount)")
            return false
        }
        go(toPage: number - 1)
        return true
    }

    func saveReadingPosition() {
        guard !isLocked, pageCount > 0, let url = document?.fileURL else { return }
        var place = ReadingStore.Place(page: pageIndex, pageCount: pageCount)
        place.fit = fit?.rawValue
        place.scale = fit == nil ? Double(zoom) : nil
        place.twoPages = twoPages
        if rotation % 360 == 0, let destination = canvas.currentDestination, let page = destination.page {
            place.page = pdf.index(for: page)
            place.x = destination.point.x
            place.y = destination.point.y
        }
        ReadingStore.shared.save(place, for: url)
    }

    // MARK: View

    func zoomChanged() {
        if zoom != canvas.scaleFactor { zoom = canvas.scaleFactor }
        if fit != canvas.fit { fit = canvas.fit }
        closeBubble()
    }

    /// Gives the keyboard back to the page after typing in the toolbar, so the arrow keys scroll.
    /// This also ends the typing. Clearing the field's own focus as well would take the keyboard away again.
    func focusPage() {
        DispatchQueue.main.async { [canvas] in canvas.window?.makeFirstResponder(canvas) }
    }

    var zoomText: String { "\(Int((zoom * 100).rounded()))%" }

    /// Accept a number with an optional trailing percent sign. Keep automatic fit on unchanged input.
    func zoom(toText text: String) {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasSuffix("%") {
            digits.removeLast()
            digits = digits.trimmingCharacters(in: .whitespaces)
        }
        digits = digits.replacingOccurrences(of: ",", with: ".")
        let range = Canvas.zoomRange
        guard digits.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let percent = Double(digits), percent.isFinite, percent > 0 else {
            showMessage("Enter a zoom from \(Int(range.lowerBound * 100))% to \(Int(range.upperBound * 100))%")
            return
        }
        guard digits + "%" != zoomText else { return }
        let scale = percent / 100
        if !range.contains(scale) {
            let limit = scale < range.lowerBound ? range.lowerBound : range.upperBound
            showMessage("Zoom limited to \(Int(limit * 100))%")
        }
        canvas.zoom(to: scale)
    }

    func zoomIn() { canvas.zoom(to: ((zoom * 10).rounded() + 1) / 10) }
    func zoomOut() { canvas.zoom(to: ((zoom * 10).rounded() - 1) / 10) }
    func toggleFit() { canvas.setFit(fit == .width ? .page : .width) }

    func toggleTwoPages() {
        let page = pageIndex
        twoPages.toggle()
        canvas.displayMode = twoPages ? .twoUpContinuous : .singlePageContinuous
        canvas.setFit(fit ?? .comfortable)
        go(toPage: page)
    }

    /// Turns every page a quarter turn, for viewing only. Left is three turns right, so angles stay positive.
    func rotate(clockwise: Bool = true) {
        let page = pageIndex, turn = clockwise ? 90 : 270
        rotation = (rotation + turn) % 360
        document?.viewRotation = rotation
        for index in 0..<pageCount { pdf.page(at: index)?.rotation += turn }
        canvas.layoutDocumentView()
        // A fit is worked out again for the turned pages. A zoom the reader chose stays as it is.
        if let fit = canvas.fit { canvas.setFit(fit) }
        go(toPage: page)
    }

    // MARK: Annotations

    var canAnnotate: Bool { !pdf.isEncrypted && pdf.allowsCommenting }
    var hasTarget: Bool { canvas.selectedText != nil || bubble?.mark != nil }

    func selected(_ selection: PDFSelection) {
        guard let page = selection.pages.first else { return }
        closeBubble()
        bubble = Bubble(frame: canvas.frameFromTop(selection.bounds(for: page), on: page))
    }

    func clicked(_ mark: Mark) {
        guard canAnnotate || !mark.comment.isEmpty else { return }
        open(mark)
    }

    private func open(_ mark: Mark, writing: Bool = false) {
        closeBubble()
        draft = mark.comment
        bubble = Bubble(frame: canvas.frameFromTop(mark.annotation.bounds, on: mark.page), mark: mark,
                        isWriting: writing || !mark.comment.isEmpty)
    }

    /// Closes the bubble, if one is open, and puts what was written in it into the PDF.
    func closeBubble() {
        guard let closing = bubble else { return }
        bubble = nil
        if let mark = closing.mark { saveComment(on: mark) }
    }

    /// Colors the clicked annotation, or highlights the selected text.
    func choose(_ ink: Ink) {
        self.ink = ink
        if let mark = bubble?.mark, let kind = mark.kind {
            restyle(mark, as: kind, ink: ink)
        } else {
            annotate(.highlight)
        }
    }

    /// Marks the selected text, or changes the style of the clicked annotation.
    func apply(_ kind: Mark.Kind) {
        if let mark = bubble?.mark {
            if mark.kind != nil { restyle(mark, as: kind, ink: Ink.matching(mark.annotation.color) ?? ink) }
        } else {
            annotate(kind)
        }
    }

    /// PDFKit reports a form change only once the reader leaves the field.
    private func observeForms() {
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ typing: Bool) {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let editor = note.object as? NSView, editor.isDescendant(of: self.canvas) else { return }
                    self.typingInForm = typing
                    self.document?.refreshEdited()
                }
            })
        }
        watch(NSText.didChangeNotification, true)
        watch(NSText.didEndEditingNotification, false)
    }

    /// Whether the open bubble holds text that isn't in the PDF yet.
    var hasDraft: Bool {
        guard canAnnotate, let bubble, bubble.isWriting, let mark = bubble.mark else { return false }
        return draft.trimmingCharacters(in: .whitespacesAndNewlines) != mark.comment
    }

    /// Puts anything still being typed into the PDF.
    func finishWriting() {
        closeBubble()
        if let window = canvas.window, let editor = window.firstResponder as? NSView,
           editor !== canvas, editor.isDescendant(of: canvas) { window.makeFirstResponder(canvas) }
    }

    func addNote(at point: CGPoint, on page: PDFPage) {
        closeBubble()
        guard canAnnotate else { return showMessage("This PDF is protected, so it can’t be annotated") }
        canvas.clearSelection()
        let mark = Mark.sticky(at: point, on: page)
        page.addAnnotation(mark.annotation)
        touched([mark])
        pendingNote = mark
        open(mark, writing: true)
    }

    /// For the menu command, which has no pointer position to go by.
    func addNoteInView() {
        let middle = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        guard let page = canvas.page(for: middle, nearest: true) else { return }
        addNote(at: canvas.convert(middle, to: page), on: page)
    }

    func move(_ mark: Mark, to bounds: CGRect) {
        let old = mark.annotation.bounds
        guard bounds != old else { return }
        mark.page.removeAnnotation(mark.annotation)
        mark.annotation.bounds = bounds
        mark.page.addAnnotation(mark.annotation)
        registerUndo("Move Note") { $0.move(mark, to: old) }
        touched([mark])
    }

    func startComment() {
        if bubble?.mark != nil {
            bubble?.isWriting = true
        } else if let mark = annotate(.highlight) {
            open(mark, writing: true)
        }
    }

    @discardableResult
    private func annotate(_ kind: Mark.Kind) -> Mark? {
        guard let selection = canvas.selectedText else { return nil }
        guard canAnnotate else {
            closeBubble()
            showMessage("This PDF is protected, so it can’t be annotated")
            return nil
        }
        let marks = Mark.make(kind, over: selection, ink: ink)
        // Marking the same words the same way again should recolor them, not stack up.
        let same = marks.flatMap { new in
            Mark.all(on: new.page).filter { $0.kind == kind && $0.annotation.bounds.insetBy(dx: -1, dy: -1).contains(new.annotation.bounds)
                && new.annotation.bounds.insetBy(dx: -1, dy: -1).contains($0.annotation.bounds) }
        }
        for mark in marks {
            mark.annotation.contents = same.first { $0.page === mark.page && !$0.comment.isEmpty }?.annotation.contents
        }
        canvas.clearSelection()
        closeBubble()
        if !marks.isEmpty { replace(same, with: marks, named: kind.title) }
        return marks.first
    }

    private func restyle(_ mark: Mark, as kind: Mark.Kind, ink: Ink) {
        closeBubble()
        replace([mark], with: [mark.restyled(as: kind, color: kind.color(ink))], named: "Change Annotation")
    }

    func removeBubbleMark() {
        guard let mark = bubble?.mark else { return }
        if pendingNote == mark {
            // Closing an empty note takes it off the page.
            draft = ""
            return closeBubble()
        }
        // The annotation is going away, so don't save what was being written.
        bubble = nil
        replace([mark], with: [], named: mark.isSticky ? "Remove Note" : "Remove Annotation")
        showMessage(mark.isSticky ? "Note removed" : mark.comment.isEmpty ? "Annotation removed" : "Annotation and comment removed", canUndo: true)
    }

    func copySelection() {
        canvas.copy(nil)
        closeBubble()
        showMessage("Copied")
    }

    private var undo: UndoManager? { document?.undoManager }

    private func registerUndo(_ name: String, _ work: @escaping @MainActor (ReaderModel) -> Void) {
        // Every edit and undo passes through here. After one, the toast's Undo would no longer undo what the toast says.
        if toast?.canUndo == true { toast = nil }
        undo?.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated {
                model.closeBubble()
                work(model)
            }
        }
        undo?.setActionName(name)
    }

    private func replace(_ old: [Mark], with new: [Mark], named name: String) {
        old.forEach { $0.page.removeAnnotation($0.annotation) }
        new.forEach { $0.page.addAnnotation($0.annotation) }
        registerUndo(name) { $0.replace(new, with: old, named: name) }
        touched(old + new, markersChanged: (old + new).contains { !$0.isSticky && !$0.comment.isEmpty })
    }

    private func saveComment(on mark: Mark) {
        guard canAnnotate, mark.page.annotations.contains(where: { $0 === mark.annotation }) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if pendingNote == mark {
            pendingNote = nil
            mark.page.removeAnnotation(mark.annotation)
            if text.isEmpty { return touched([mark]) }
            mark.annotation.contents = text
            replace([], with: [mark], named: "Add Note")
        } else if mark.isSticky, text.isEmpty, !mark.comment.isEmpty {
            replace([mark], with: [], named: "Remove Note")
            showMessage("Note removed", canUndo: true)
        } else {
            setComment(text, on: mark)
        }
    }

    private func setComment(_ text: String, on mark: Mark) {
        let old = mark.comment
        guard text != old else { return }
        mark.annotation.contents = text.isEmpty ? nil : text
        mark.annotation.modificationDate = Date()
        // PDFKit only redraws the page when an annotation comes or goes, and the comment marker must update.
        mark.page.removeAnnotation(mark.annotation)
        mark.page.addAnnotation(mark.annotation)
        registerUndo("Comment") { $0.setComment(old, on: mark) }
        touched([mark], markersChanged: !mark.isSticky && old.isEmpty != text.isEmpty)
    }

    private func touched(_ marks: [Mark], markersChanged: Bool = false) {
        for index in Set(marks.map { pdf.index(for: $0.page) }) {
            guard let page = pdf.page(at: index) else { continue }
            canvas.annotationsChanged(on: page)
            pageVersions[index, default: 0] += 1
            if notesLoaded { notesByPage[index] = notes(on: page, index: index) }
        }
        if markersChanged { canvas.redrawMarkers() }
    }

    // MARK: Notes

    var notes: [Note] { notesByPage.keys.sorted().flatMap { notesByPage[$0] ?? [] } }

    func loadNotes() {
        guard !notesLoaded, !isLocked else { return }
        notesLoaded = true
        var found: [Int: [Note]] = [:]
        for index in 0..<pageCount {
            if let page = pdf.page(at: index) { found[index] = notes(on: page, index: index) }
        }
        notesByPage = found
    }

    private func notes(on page: PDFPage, index: Int) -> [Note]? {
        let notes = Mark.all(on: page).map { Note(mark: $0, page: index) }.filter { !$0.quote.isEmpty || !$0.comment.isEmpty }
        return notes.isEmpty ? nil : notes
    }

    func go(to note: Note, opening: Bool = true) {
        pickedNote = note.id
        scroll(to: note.mark.annotation.bounds.maxY + 110, on: note.mark.page)
        pick(page: note.page, chapter: nil)
        guard opening else { return }
        // Scrolling closes the bubble, so open it once the view has settled.
        DispatchQueue.main.async { self.clicked(note.mark) }
    }

    func copyNotes() {
        closeBubble()
        loadNotes()
        let notes = notes
        guard !notes.isEmpty else { return showMessage("There are no notes to copy") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Note.text(for: notes, title: fileName), forType: .string)
        showMessage(notes.count == 1 ? "Copied 1 note" : "Copied \(notes.count) notes")
    }

    func undoLast() {
        undo?.undo()
        toast = nil
    }

    func showSaved() {
        guard !edited else { return }
        savedIndicatorTask?.cancel()
        showingSaved = true
        savedIndicatorTask = .after(.milliseconds(1500)) { [weak self] in
            self?.showingSaved = false
        }
    }

    func save() {
        // Saving puts in whatever is still being typed. Doing that here first would briefly clear `edited`.
        if edited { document?.save(nil) } else { closeBubble() }
    }

    // MARK: Messages

    func showMessage(_ text: String, canUndo: Bool = false) {
        toast = Toast(text: text, canUndo: canUndo)
        startToastTimer()
    }

    /// Undo stays within reach while the pointer is on it. Other messages leave on time, so one never gets stuck under a resting pointer.
    func toastHovered(_ hovering: Bool) {
        toastHovered = hovering
        if toast?.canUndo == true { startToastTimer() }
    }

    private func startToastTimer() {
        toastTask?.cancel()
        guard let toast, !(toast.canUndo && toastHovered) else { return }
        toastTask = .after(toast.canUndo ? undoToastTime : .seconds(2.6)) { [weak self] in self?.toast = nil }
    }

    /// Escape closes whatever is on top.
    func escape() {
        if let bubble {
            // Cancel only the draft. A new sticky note has no saved annotation to keep.
            if let mark = bubble.mark, mark == pendingNote {
                removeBubbleMark()
            } else {
                self.bubble = nil
                draft = bubble.mark?.comment ?? ""
            }
            canvas.clearSelection()
            if bubble.isWriting { focusPage() }
        } else if searchOpen {
            closeSearch()
        }
    }

    // MARK: Search

    func openSearch() {
        guard !isLocked else { return }
        searchOpen = true
        searchFocus += 1
        if !query.isEmpty, matches.isEmpty { scheduleSearch() }
    }

    func closeSearch() {
        searchOpen = false
        stopSearch()
        canvas.window?.makeFirstResponder(canvas)
    }

    private func stopSearch() {
        searchTask?.cancel()
        // Cancelling reports the end of the search at once. By then it mustn't count as running, or we'd jump to a match.
        searching = false
        if pdf.isFinding { pdf.cancelFindString() }
        matches = []
        matchIndex = nil
        paintTask?.cancel()
        canvas.highlightedSelections = nil
    }

    private func scheduleSearch() {
        stopSearch()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searching = true
        searchTask = .after(.milliseconds(200)) { [weak self] in
            guard let self else { return }
            self.searchStart = self.pageIndex
            self.pdf.beginFindString(text, withOptions: [.caseInsensitive, .diacriticInsensitive])
        }
    }

    private func observeSearch() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .PDFDocumentDidFindMatch, object: nil, queue: nil) { [weak self] note in
            guard let match = note.userInfo?[PDFDocumentFoundSelectionKey] as? PDFSelection else { return }
            MainActor.assumeIsolated { if let self, note.object as? PDFDocument === self.pdf { self.found(match) } }
        })
        observers.append(center.addObserver(forName: .PDFDocumentDidEndFind, object: nil, queue: nil) { [weak self] note in
            MainActor.assumeIsolated { if let self, note.object as? PDFDocument === self.pdf { self.searchEnded() } }
        })
    }

    private func found(_ match: PDFSelection) {
        guard searching, searchOpen else { return }
        matches.append(match)
        // Start from the page being read, not from the front of the file.
        if matchIndex == nil, let page = match.pages.first, pdf.index(for: page) >= searchStart {
            goToMatch(matches.count - 1)
        } else {
            paintMatchesSoon()
        }
    }

    private func searchEnded() {
        guard searching else { return }
        searching = false
        if matchIndex == nil, !matches.isEmpty { goToMatch(0) } else { paintMatches() }
    }

    func step(_ direction: Int) {
        guard !matches.isEmpty else { return }
        goToMatch(((matchIndex ?? 0) + direction + matches.count) % matches.count)
    }

    private func goToMatch(_ index: Int) {
        matchIndex = index
        picked = nil
        canvas.finishOpening()
        paintMatches()
        canvas.go(to: matches[index])
    }

    private func paintMatchesSoon() {
        guard paintTask == nil || paintTask?.isCancelled == true else { return }
        paintTask = .after(.milliseconds(150)) { [weak self] in self?.paintMatches() }
    }

    private func paintMatches() {
        paintTask = nil
        // Drawing thousands of matches is slow, so only color those around the current one.
        let middle = matchIndex ?? 0
        let range = max(0, middle - 400)..<min(matches.count, middle + 400)
        for index in range {
            matches[index].color = index == matchIndex
                ? NSColor(srgbRed: 1, green: 0.6, blue: 0.1, alpha: 1) : NSColor(srgbRed: 1, green: 0.87, blue: 0.4, alpha: 1)
        }
        canvas.highlightedSelections = range.isEmpty ? nil : Array(matches[range])
    }
}
