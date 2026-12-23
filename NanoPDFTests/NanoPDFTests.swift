import PDFKit
import XCTest
@testable import NanoPDF

/// Makes a real PDF with selectable text, one line per entry.
func makePDF(pages: [[String]], password: String? = nil, outline: [String: Any]? = nil) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    var options: [CFString: Any] = [:]
    if let password {
        options[kCGPDFContextUserPassword] = password
        options[kCGPDFContextOwnerPassword] = password + "-owner"
    }
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, options as CFDictionary)!
    for lines in pages {
        context.beginPDFPage(nil)
        for (row, text) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [.font: NSFont(name: "Helvetica", size: 14)!]))
            context.textPosition = CGPoint(x: 72, y: 700 - CGFloat(row) * 22)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
    }
    if let outline { CGPDFContextSetOutline(context, outline as CFDictionary) }
    context.closePDF()
    return data as Data
}

@MainActor
final class NanoPDFTests: XCTestCase {
    override class func setUp() { _ = NSApplication.shared }

    private func open(_ data: Data) throws -> (PDFFileDocument, ReaderModel) {
        let document = PDFFileDocument()
        try document.read(from: data, ofType: "com.adobe.pdf")
        let model = ReaderModel(document: document)
        model.canvas.setFrameSize(NSSize(width: 900, height: 700))
        return (document, model)
    }

    private func highlights(in pdf: PDFDocument) -> [PDFAnnotation] {
        (0..<pdf.pageCount).flatMap { pdf.page(at: $0)!.annotations }.filter { $0.type == "Highlight" }
    }

    func testHighlightSurvivesSavingAndReopening() throws {
        let (document, model) = try open(makePDF(pages: [["The first line of text", "The second line of text"], ["Other page"]]))
        let page = document.pdf.page(at: 0)!
        model.canvas.setCurrentSelection(page.selection(for: NSRange(location: 4, length: 30)), animate: false)
        model.choose(Ink.all[1])
        XCTAssertEqual(highlights(in: document.pdf).count, 1)

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let found = try XCTUnwrap(highlights(in: saved).first)
        XCTAssertEqual(found.quadrilateralPoints?.count, 8, "one box for each of the two lines")
        XCTAssertEqual(Ink.matching(found.color)?.name, "Green")
        XCTAssertEqual(saved.string, document.pdf.string)
    }

    /// Runs each step as its own undo step, as separate clicks would be.
    private func steps(_ document: PDFFileDocument) throws -> (UndoManager, (() -> Void) -> Void) {
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        return (undo, { work in undo.beginUndoGrouping(); work(); undo.endUndoGrouping() })
    }

    private func marks(in pdf: PDFDocument) -> [Mark] {
        (0..<pdf.pageCount).flatMap { Mark.all(on: pdf.page(at: $0)!) }
    }

    func testAnnotationCanBeFoundRestyledRemovedAndUndone() throws {
        let (document, model) = try open(makePDF(pages: [["Click on these words"]]))
        let (undo, step) = try steps(document)
        let page = document.pdf.page(at: 0)!
        let words = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 8)))
        step { model.canvas.setCurrentSelection(words, animate: false); model.choose(Ink.all[0]) }
        let box = words.bounds(for: page)
        func current() throws -> Mark { try XCTUnwrap(Mark.at(CGPoint(x: box.midX, y: box.midY), on: page)) }
        XCTAssertNil(Mark.at(CGPoint(x: 400, y: 200), on: page))

        step { model.clicked(try! current()); model.choose(Ink.all[2]) }
        XCTAssertEqual(Ink.matching(try current().annotation.color)?.name, "Blue")
        step { model.clicked(try! current()); model.apply(.strikethrough) }
        XCTAssertEqual(try current().kind, .strikethrough)
        XCTAssertEqual(Ink.matching(try current().annotation.color)?.name, "Blue", "changing style keeps the color")
        step { model.clicked(try! current()); model.removeBubbleMark() }
        XCTAssertTrue(marks(in: document.pdf).isEmpty)
        undo.undo()
        XCTAssertEqual(try current().kind, .strikethrough)
        undo.undo()
        XCTAssertEqual(try current().kind, .highlight)
        undo.undo()
        XCTAssertEqual(Ink.matching(try current().annotation.color)?.name, "Yellow")
        undo.undo()
        XCTAssertTrue(marks(in: document.pdf).isEmpty)
        undo.redo()
        XCTAssertEqual(marks(in: document.pdf).count, 1)
    }

    func testEveryKindAndCommentIsSavedInAStandardForm() throws {
        let (document, model) = try open(makePDF(pages: [["Highlight me", "Underline me", "Strike me", "Comment on me"]]))
        let page = document.pdf.page(at: 0)!
        let text = try XCTUnwrap(page.string) as NSString
        func select(_ words: String) { model.canvas.setCurrentSelection(page.selection(for: text.range(of: words)), animate: false) }
        select("Highlight me"); model.apply(.highlight)
        select("Underline me"); model.apply(.underline)
        select("Strike me"); model.apply(.strikethrough)
        select("Comment on me"); model.startComment()
        model.draft = "  Très utile, 重要  "
        model.closeBubble()
        XCTAssertTrue(document.isDocumentEdited || document.undoManager?.canUndo == true)

        let data = try document.data(ofType: "com.adobe.pdf")
        let saved = try XCTUnwrap(PDFDocument(data: data))
        let notes = marks(in: saved).map { Note(mark: $0, page: 0) }
        XCTAssertEqual(notes.map(\.mark.kind), [.highlight, .underline, .strikethrough, .highlight])
        XCTAssertEqual(notes.map(\.quote), ["Highlight me", "Underline me", "Strike me", "Comment on me"])
        XCTAssertEqual(notes.last?.comment, "Très utile, 重要")
        XCTAssertEqual(marks(in: saved).compactMap(\.annotation.userName), [], "the reader's name stays out of the file")

        // Read the raw file without PDFKit, the way another app would.
        let file = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        defer { withExtendedLifetime(file) {} }
        let raw = try XCTUnwrap(file.page(at: 1)?.dictionary)
        var list: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(raw, "Annots", &list))
        guard list != nil else { return }
        var seen: [String] = []
        for index in 0..<CGPDFArrayGetCount(list!) {
            var entry: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?, quads: CGPDFArrayRef?, picture: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(list!, index, &entry), CGPDFDictionaryGetName(entry!, "Subtype", &name) else { continue }
            let kind = String(cString: name!)
            guard Mark.Kind(rawValue: kind) != nil else { continue }
            seen.append(kind)
            XCTAssertTrue(CGPDFDictionaryGetArray(entry!, "QuadPoints", &quads), "\(kind) has no text boxes")
            XCTAssertTrue(CGPDFDictionaryGetDictionary(entry!, "AP", &picture), "\(kind) has no drawing for other apps")
        }
        XCTAssertEqual(seen.sorted(), ["Highlight", "Highlight", "StrikeOut", "Underline"])
    }

    func testCommentCanBeEditedClearedAndUndone() throws {
        let (document, model) = try open(makePDF(pages: [["Some words"]]))
        let (undo, step) = try steps(document)
        let page = document.pdf.page(at: 0)!
        step {
            model.canvas.setCurrentSelection(page.selection(for: NSRange(location: 0, length: 4)), animate: false)
            model.startComment()
            model.draft = "First"
            model.closeBubble()
        }
        let mark = try XCTUnwrap(marks(in: document.pdf).first)
        XCTAssertEqual(mark.comment, "First")
        step { model.clicked(mark); XCTAssertEqual(model.draft, "First"); model.draft = ""; model.closeBubble() }
        XCTAssertEqual(mark.comment, "")
        XCTAssertNil(mark.badge)
        undo.undo()
        XCTAssertEqual(mark.comment, "First")
        XCTAssertNotNil(mark.badge)
    }

    func testMarkingTheSameWordsAgainDoesNotStack() throws {
        let (document, model) = try open(makePDF(pages: [["Some words"]]))
        let page = document.pdf.page(at: 0)!
        func select() { model.canvas.setCurrentSelection(page.selection(for: NSRange(location: 0, length: 4)), animate: false) }
        select(); model.startComment(); model.draft = "Keep this"; model.closeBubble()
        select(); model.choose(Ink.all[3])
        XCTAssertEqual(marks(in: document.pdf).count, 1)
        XCTAssertEqual(marks(in: document.pdf).first?.comment, "Keep this")
        select(); model.apply(.underline)
        XCTAssertEqual(marks(in: document.pdf).count, 2, "an underline can sit on top of a highlight")
    }

    func testSavingKeepsAnnotationsAndLinksFromOtherApps() throws {
        let original = try XCTUnwrap(PDFDocument(data: makePDF(pages: [["Linked words"], ["Two"]])))
        let first = original.page(at: 0)!
        let link = PDFAnnotation(bounds: CGRect(x: 72, y: 690, width: 60, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com/a")
        let sticky = PDFAnnotation(bounds: CGRect(x: 300, y: 500, width: 20, height: 20), forType: .text, withProperties: nil)
        sticky.contents = "From another app"
        first.addAnnotation(link); first.addAnnotation(sticky)

        let (document, model) = try open(XCTUnwrap(original.dataRepresentation()))
        let second = document.pdf.page(at: 1)!
        model.canvas.setCurrentSelection(second.selection(for: NSRange(location: 0, length: 3)), animate: false)
        model.apply(.underline)
        model.loadNotes()
        XCTAssertEqual(model.notes.map(\.page), [0, 1])
        XCTAssertEqual(model.notes.first?.comment, "From another app")

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let kept = saved.page(at: 0)!.annotations
        XCTAssertEqual(kept.first { $0.type == "Link" }?.url?.absoluteString, "https://example.com/a")
        XCTAssertEqual(kept.first { $0.type == "Text" }?.contents, "From another app")
    }

    func testNotesListFollowsChangesAndCopiesAsText() throws {
        let (document, model) = try open(makePDF(pages: [["Alpha beta"], ["Gamma delta"]]))
        model.loadNotes()
        XCTAssertTrue(model.notes.isEmpty)
        func select(_ index: Int, _ length: Int) {
            model.canvas.setCurrentSelection(document.pdf.page(at: index)!.selection(for: NSRange(location: 0, length: length)), animate: false)
        }
        select(1, 5); model.apply(.strikethrough)
        select(0, 5); model.startComment(); model.draft = "Why?"; model.closeBubble()
        XCTAssertEqual(model.notes.map(\.quote), ["Alpha", "Gamma"])
        XCTAssertEqual(Note.text(for: model.notes, title: "Greek.pdf"),
                       "# Greek.pdf\n\n## Page 1\n\n> Alpha\n\nWhy?\n\n## Page 2\n\n> ~~Gamma~~\n")
    }

    func testFittedPagesNeverScrollSideways() throws {
        let (_, model) = try open(makePDF(pages: (1...9).map { ["Page \($0)"] }))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = model.canvas
        for twoPages in [false, true] {
            if twoPages { model.toggleTwoPages() }
            for width in [520.0, 640, 901, 1400] {
                window.setContentSize(CGSize(width: width, height: 640))
                for fit in [Fit.comfortable, .width, .page] {
                    model.canvas.setFit(fit)
                    // Scroll bars settle over a few turns of the run loop, so wait for that, but not for long.
                    let deadline = Date() + 1
                    repeat { RunLoop.main.run(until: Date() + 0.01) }
                    while Date() < deadline && model.canvas.scroller?.horizontalScroller?.isHidden == false
                    let scroller = try XCTUnwrap(model.canvas.scroller), page = try XCTUnwrap(model.canvas.documentView)
                    XCTAssertLessThanOrEqual(page.frame.width, scroller.contentView.bounds.width + 0.01, "\(fit) at \(width)")
                    XCTAssertFalse(scroller.hasHorizontalScroller && scroller.horizontalScroller?.isHidden == false, "sideways scroll bar: \(fit) at \(width), two pages \(twoPages)")
                }
            }
        }
        model.canvas.zoom(to: 4)
        XCTAssertTrue(model.canvas.scroller!.hasHorizontalScroller, "zoomed in, the page can still be scrolled sideways")
    }

    // MARK: Forms

    private func makeForm(password: String? = nil) throws -> Data {
        let pdf = try XCTUnwrap(PDFDocument(data: makePDF(pages: [["Your name"], ["Two"]], outline: [
            kCGPDFOutlineChildren as String: [[kCGPDFOutlineTitle as String: "Second", kCGPDFOutlineDestination as String: 2]]])))
        let field = PDFAnnotation(bounds: CGRect(x: 72, y: 600, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        pdf.page(at: 0)!.addAnnotation(field)
        guard let password else { return try XCTUnwrap(pdf.dataRepresentation()) }
        return try XCTUnwrap(pdf.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: password, PDFDocumentWriteOption.ownerPasswordOption: "o"]))
    }

    /// Fonts whose only entry is /Length1. Healthy ones also have /Length.
    private func brokenFonts(in data: Data) -> Int {
        String(decoding: data, as: UTF8.self).matches(of: #/<< \/Length1 \d+ >>/#).count
    }

    func testFilledFormIsSavedWithoutAMalformedFont() throws {
        for password in [nil, "pw"] {
            let (document, model) = try open(makeForm(password: password))
            if let password { XCTAssertTrue(model.unlock(with: password)) }
            document.pdf.page(at: 0)!.annotations.first { $0.type == "Widget" }!.widgetStringValue = "Ada Lovelace"
            if password == nil {
                XCTAssertGreaterThan(brokenFonts(in: document.pdf.dataRepresentation()!), 0, "PDFKit no longer needs the repair")
            }
            let saved = try document.data(ofType: "com.adobe.pdf")
            XCTAssertEqual(brokenFonts(in: saved), 0)
            let reopened = try XCTUnwrap(PDFDocument(data: saved))
            XCTAssertEqual(reopened.isLocked, password != nil, "protection is kept")
            if let password { XCTAssertTrue(reopened.unlock(withPassword: password)) }
            XCTAssertEqual(reopened.pageCount, 2)
            XCTAssertEqual(reopened.page(at: 0)!.annotations.first { $0.type == "Widget" }?.widgetStringValue, "Ada Lovelace")
            XCTAssertEqual(reopened.outlineRoot?.child(at: 0)?.label, "Second")
            if let folder = ProcessInfo.processInfo.environment["NANOPDF_SAMPLES"] {
                try saved.write(to: URL(fileURLWithPath: folder).appending(path: password == nil ? "form.pdf" : "form-pw.pdf"))
            }
        }
    }

    func testTypingInAFormCountsAsAChangeStraightAway() throws {
        let (document, model) = try open(makeForm())
        let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor)
        XCTAssertFalse(model.typingInForm, "typing elsewhere doesn't count")
        model.canvas.addSubview(editor)
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: editor)
        XCTAssertTrue(model.typingInForm)
        NotificationCenter.default.post(name: NSText.didEndEditingNotification, object: editor)
        XCTAssertFalse(model.typingInForm)
        _ = document
    }

    func testSaveButtonSavesWhileAFieldIsStillBeingTyped() throws {
        final class Spy: PDFFileDocument {
            var saves = 0
            override func save(_ sender: Any?) { saves += 1 }
        }
        let document = Spy()
        try document.read(from: makeForm(), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        model.canvas.addSubview(editor)
        XCTAssertEqual(model.canvas.window?.makeFirstResponder(editor), true)
        editor.insertText("Ada", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(model.edited)
        model.save()
        XCTAssertEqual(document.saves, 1)
    }

    func testSavingAnUnfinishedNoteLeavesNothingUnsaved() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "nanopdf-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Words"]]), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        model.canvas.setFrameSize(NSSize(width: 900, height: 700))
        model.addNote(at: CGPoint(x: 300, y: 400), on: document.pdf.page(at: 0)!)
        model.draft = "Half a thought"
        let saved = expectation(description: "saved")
        document.save(to: url, ofType: "com.adobe.pdf", for: .saveAsOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 10)
        RunLoop.main.run(until: Date() + 0.1)
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertFalse(model.edited, "the Save icon goes away")
        XCTAssertTrue(model.showingSaved, "Save As confirms the completed write")
        XCTAssertEqual(marks(in: try XCTUnwrap(PDFDocument(url: url))).map(\.comment), ["Half a thought"])
        document.undoManager?.undo()
        XCTAssertTrue(marks(in: document.pdf).isEmpty, "undo still works after saving")
    }

    func testSaveConfirmationExpiresAndYieldsToEdits() throws {
        let (document, model, _) = try openFile(makePDF(pages: [["Words"]]))
        defer { document.close() }
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        XCTAssertFalse(model.showingSaved)
        model.addNote(at: CGPoint(x: 300, y: 400), on: page)
        model.draft = "First"
        model.save()
        wait { model.showingSaved }
        XCTAssertTrue(model.showingSaved)
        model.addNote(at: CGPoint(x: 150, y: 400), on: page)
        model.draft = "Second"
        XCTAssertTrue(model.edited)
        XCTAssertFalse(model.showingSaved)
        document.save(nil)
        wait { model.showingSaved }
        XCTAssertTrue(model.showingSaved)
        wait(upTo: 2.5) { !model.showingSaved }
        XCTAssertFalse(model.showingSaved)
        XCTAssertFalse(model.edited)
    }

    func testRepairLeavesOtherFilesAlone() throws {
        let plain = makePDF(pages: [["Nothing to fix"]])
        XCTAssertEqual(PDFWriter.repaired(plain), plain)
        let odd = Data("junk << /Length1 5 >> \nstream\nabcde\nendstream\nendobj junk".utf8)
        XCTAssertEqual(PDFWriter.repaired(odd), odd)
    }

    // MARK: Signatures

    private func makeFormPDF(signature: String) -> Data {
        let objects = ["<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [4 0 R] >> >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                       "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] >>", "<< /T (Group) /Kids [5 0 R] >>",
                       "<< /FT /Sig /T (Signature1) /Parent 4 0 R \(signature) >>"]
        var text = "%PDF-1.7\n", offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let table = text.utf8.count
        text += "xref\n0 6\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        return Data((text + "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(table)\n%%EOF\n").utf8)
    }

    func testOnlySignedPDFsAreTreatedAsSigned() throws {
        let signed = try XCTUnwrap(PDFDocument(data: makeFormPDF(signature: "/V << /Type /Sig /ByteRange [0 1 2 3] /Contents <00> >>")))
        XCTAssertTrue(Signature.isPresent(in: signed))
        XCTAssertFalse(Signature.isPresent(in: try XCTUnwrap(PDFDocument(data: makeFormPDF(signature: "")))), "an empty signature box")
        XCTAssertFalse(Signature.isPresent(in: try XCTUnwrap(PDFDocument(data: makeForm()))))
        XCTAssertFalse(Signature.isPresent(in: try XCTUnwrap(PDFDocument(data: makePDF(pages: [["Plain"]])))))
    }

    // MARK: Sticky notes

    func testStickyNoteIsAddedMovedSavedAndUndone() throws {
        let (document, model) = try open(makePDF(pages: [["Words"]]))
        let (undo, step) = try steps(document)
        let page = document.pdf.page(at: 0)!
        model.loadNotes()
        step { model.addNote(at: CGPoint(x: 300, y: 400), on: page); model.draft = "Look here"; model.finishWriting() }
        XCTAssertEqual(model.notes.map(\.comment), ["Look here"])
        let mark = try XCTUnwrap(Mark.at(CGPoint(x: 300, y: 400), on: page))
        XCTAssertTrue(mark.isSticky)
        step { model.move(mark, to: Mark.stickyBounds(around: CGPoint(x: 5000, y: -50), on: page)) }
        XCTAssertTrue(page.bounds(for: .cropBox).contains(mark.annotation.bounds), "can't be dragged off the page")

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let note = try XCTUnwrap(marks(in: saved).first)
        XCTAssertTrue(note.isSticky)
        XCTAssertEqual(note.comment, "Look here")
        XCTAssertNil(note.annotation.userName)

        undo.undo()
        XCTAssertEqual(mark.annotation.bounds.midX, 300)
        undo.undo()
        XCTAssertTrue(marks(in: document.pdf).isEmpty)
        undo.redo()
        XCTAssertEqual(marks(in: document.pdf).map(\.comment), ["Look here"])
    }

    func testEscapeCancelsOnlyAnnotationText() throws {
        let (document, model) = try open(makePDF(pages: [["Words"]]))
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        model.addNote(at: CGPoint(x: 300, y: 400), on: page)
        model.draft = "Never mind"
        model.escape()
        XCTAssertNil(model.bubble)
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertFalse(document.undoManager?.canUndo ?? false)

        model.canvas.setCurrentSelection(page.selection(for: NSRange(location: 0, length: 5)), animate: false)
        model.startComment()
        model.draft = "Original"
        model.closeBubble()
        let mark = try XCTUnwrap(marks(in: document.pdf).first)
        model.clicked(mark)
        model.draft = "Replacement"
        model.escape()
        XCTAssertEqual(mark.comment, "Original")
        XCTAssertFalse(model.hasDraft)
        XCTAssertNil(model.bubble)
    }

    func testEscapeKeepsExistingNoteAndTrashOffersUndo() throws {
        let (document, model) = try open(makePDF(pages: [["Words"]]))
        let (_, step) = try steps(document)
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        step {
            model.addNote(at: CGPoint(x: 300, y: 400), on: page)
            model.draft = "Keep me"
            model.closeBubble()
        }
        let note = try XCTUnwrap(Mark.all(on: page).first)
        model.clicked(note)
        model.draft = ""
        model.escape()
        XCTAssertEqual(Mark.all(on: page).first?.comment, "Keep me")
        XCTAssertNil(model.toast)
        step { model.clicked(note); model.removeBubbleMark() }
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertEqual(model.toast?.text, "Note removed")
        XCTAssertEqual(model.toast?.canUndo, true)
        model.undoLast()
        XCTAssertEqual(Mark.all(on: page).first?.comment, "Keep me")
    }

    func testEmptyStickyNoteLeavesNoTrace() throws {
        let (document, model) = try open(makePDF(pages: [["Words"]]))
        let page = document.pdf.page(at: 0)!
        model.addNote(at: CGPoint(x: 300, y: 400), on: page)
        model.finishWriting()
        XCTAssertTrue(page.annotations.isEmpty)
        model.addNote(at: CGPoint(x: 300, y: 400), on: page)
        model.draft = "Never mind"
        model.removeBubbleMark()
        XCTAssertTrue(page.annotations.isEmpty)
        XCTAssertFalse(document.undoManager?.canUndo ?? false)
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testClearingAStickyNoteRemovesItAndUndoBringsItBack() throws {
        let (document, model) = try open(makePDF(pages: [["Words"]]))
        let (undo, step) = try steps(document)
        let page = document.pdf.page(at: 0)!
        step { model.addNote(at: CGPoint(x: 300, y: 400), on: page); model.draft = "Text"; model.finishWriting() }
        step { model.clicked(Mark.all(on: page)[0]); model.draft = " "; model.finishWriting() }
        XCTAssertTrue(page.annotations.isEmpty)
        undo.undo()
        XCTAssertEqual(Mark.all(on: page).map(\.comment), ["Text"])
    }

    func testCommentBeingWrittenCountsAsAChange() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Words"]]), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        model.canvas.setFrameSize(NSSize(width: 900, height: 700))
        XCTAssertFalse(document.isDocumentEdited)
        model.addNote(at: CGPoint(x: 300, y: 400), on: document.pdf.page(at: 0)!)
        XCTAssertFalse(model.edited)
        model.draft = "Half a thou"
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertTrue(model.edited, "the Save button shows")
        model.finishWriting()
        XCTAssertEqual(Mark.all(on: document.pdf.page(at: 0)!).map(\.comment), ["Half a thou"])

        document.fileURL = URL(fileURLWithPath: "/tmp/Renamed copy.pdf")
        RunLoop.main.run(until: Date() + 0.05)
        XCTAssertTrue(model.fileName.hasPrefix("Renamed copy"))
        document.fileURL = nil
        document.close()
    }

    func testCommandScrollZoomsAroundThePointer() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: (1...9).map { ["Page \($0)"] }), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        let canvas = model.canvas, window = try XCTUnwrap(canvas.window)
        window.setContentSize(NSSize(width: 900, height: 700))
        window.layoutIfNeeded()
        func settle() { RunLoop.main.run(until: Date() + 0.2) }
        settle()
        model.go(toPage: 4)
        canvas.zoom(to: 2)
        settle()

        let pointer = CGPoint(x: canvas.bounds.midX + 120, y: canvas.bounds.midY + 90)
        let page = try XCTUnwrap(canvas.page(for: pointer, nearest: true))
        let spot = canvas.convert(pointer, to: page)
        for scale in [2.2, 3, 2.5] {
            canvas.zoom(to: scale, around: pointer)
            settle()
            let now = canvas.convert(spot, from: page)
            XCTAssertEqual(now.x, pointer.x, accuracy: 2, "at \(scale)")
            XCTAssertEqual(now.y, pointer.y, accuracy: 2, "at \(scale)")
        }

        // Sent through the app, as real events are. Only a private call can say where in the window they happened.
        typealias SetLocation = @convention(c) (CGEvent, CGPoint) -> Void
        let symbol = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation"))
        let setLocation = unsafeBitCast(symbol, to: SetLocation.self)
        func scroll(_ lines: Int32, _ flags: CGEventFlags, until done: () -> Bool) throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
            event.flags = flags
            event.setIntegerValueField(try XCTUnwrap(CGEventField(rawValue: 51)), value: Int64(window.windowNumber))
            let place = canvas.convert(pointer, to: nil)
            setLocation(event, CGPoint(x: place.x, y: window.frame.height - place.y))
            let scroll = try XCTUnwrap(NSEvent(cgEvent: event))
            XCTAssertTrue(scroll.window === window)
            XCTAssertEqual(scroll.locationInWindow.x, place.x, accuracy: 2)
            XCTAssertEqual(scroll.locationInWindow.y, place.y, accuracy: 2)
            NSApp.sendEvent(scroll)
            let deadline = Date() + 2
            while !done() && Date() < deadline { RunLoop.main.run(until: Date() + 0.005) }
        }
        try scroll(1, .maskCommand) { model.zoom > 2.6 }
        XCTAssertEqual(model.zoom, 2.5 * exp(0.1), accuracy: 0.01, "up zooms in by one step")
        try scroll(-1, .maskCommand) { model.zoom < 2.6 }
        XCTAssertEqual(model.zoom, 2.5, accuracy: 0.01, "down zooms back out")
        // PDFKit only scrolls in a window that's showing.
        window.orderFront(nil)
        let before = canvas.scrollOrigin
        try scroll(-5, []) { canvas.scrollOrigin != before }
        XCTAssertNotEqual(canvas.scrollOrigin, before, "plain scrolling still scrolls")
        XCTAssertEqual(model.zoom, 2.5, accuracy: 0.01, "and doesn't zoom")
    }

    func testBubbleGrowsWithItsText() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Some words to mark"]]), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        let window = try XCTUnwrap(model.canvas.window)
        window.setContentSize(NSSize(width: 900, height: 700))
        window.layoutIfNeeded()
        let frame = try XCTUnwrap(window.contentView?.superview)
        func settle() { RunLoop.main.run(until: Date() + 0.2) }
        func editors(_ view: NSView) -> [NSTextView] { view.subviews.flatMap { ($0 as? NSTextView).map { [$0] } ?? editors($0) } }
        func height() throws -> CGFloat { try XCTUnwrap(editors(frame).first?.enclosingScrollView).frame.height }
        func picture(_ name: String) throws {
            settle()
            guard let folder = ProcessInfo.processInfo.environment["NANOPDF_SAMPLES"], let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { return }
            frame.cacheDisplay(in: frame.bounds, to: image)
            try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "bubble-\(name).png"))
        }
        settle()
        let page = document.pdf.page(at: 0)!
        model.addNote(at: CGPoint(x: 300, y: 600), on: page)
        try picture("1-empty")
        let one = try height()
        model.draft = "Ask about clause two"
        try picture("2-note")
        XCTAssertEqual(try height(), one, accuracy: 1)
        model.draft = "Compare this with the figures on page 12 before the meeting, and check the totals"
        settle()
        let some = try height()
        XCTAssertGreaterThan(some, one + 10)
        model.draft = String(repeating: "A long note. ", count: 120)
        try picture("3-long")
        XCTAssertGreaterThan(try height(), some)
        XCTAssertLessThan(try height(), one * 11, "stops growing and scrolls instead")
        model.finishWriting()

        let words = try XCTUnwrap(document.pdf.findString("words to mark", withOptions: []).first)
        model.canvas.setCurrentSelection(words, animate: false)
        model.selected(words)
        try picture("6-selection")
        model.choose(Ink.all[1])
        model.clicked(try XCTUnwrap(Mark.all(on: page).first { $0.kind == .highlight }))
        try picture("7-highlight")
        model.removeBubbleMark()
        model.canvas.setCurrentSelection(words, animate: false)
        model.startComment()
        model.draft = "Compare this with the figures on page 12 before the meeting"
        try picture("4-comment")
        model.apply(.underline)
        let underlined = try XCTUnwrap(Mark.all(on: page).first { $0.kind == .underline })
        XCTAssertEqual(underlined.comment, "Compare this with the figures on page 12 before the meeting")
        model.clicked(underlined)
        window.appearance = NSAppearance(named: .darkAqua)
        try picture("5-dark")
    }

    func testSidebarRestoresPreferredWidthAfterResizeAndReopen() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Words"]]), ofType: "com.adobe.pdf")
        let model = ReaderModel(document: document, defaults: defaults)
        XCTAssertEqual(model.panelWidth(), 240)
        XCTAssertEqual(model.panelWidth(offset: 900), 400)
        model.resizePanel(by: 120)
        model.width = 520
        XCTAssertEqual(model.panelWidth(), 212)
        model.width = 640
        XCTAssertEqual(model.panelWidth(offset: -20), 300)
        model.width = 1080
        XCTAssertEqual(model.panelWidth(), 360)
        let reopened = ReaderModel(document: document, defaults: defaults)
        XCTAssertEqual(reopened.panelWidth(), 360)
        reopened.resizePanel(by: -900)
        XCTAssertEqual(reopened.panelWidth(), 212)
        reopened.resetPanelWidth()
        XCTAssertEqual(reopened.panelWidth(), 240)
        XCTAssertEqual(ReaderModel(document: document, defaults: defaults).panelWidth(), 240)
    }

    func testDragSidebarDivider() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Words"]]), ofType: "com.adobe.pdf")
        let model = ReaderModel(document: document, defaults: defaults)
        model.panelOpen = true
        let controller = ReaderWindowController(model: model)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 960, height: 600))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date() + 0.2)
        let handle = try XCTUnwrap(window.contentView?.hitTest(NSPoint(x: 238, y: 310)))
        func send(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1) throws {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 310),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
            switch type {
            case .leftMouseDown: handle.mouseDown(with: event)
            case .leftMouseDragged: handle.mouseDragged(with: event)
            case .leftMouseUp: handle.mouseUp(with: event)
            default: XCTFail("Unexpected mouse event")
            }
            RunLoop.main.run(until: Date() + 0.05)
        }
        try send(.leftMouseDown, x: 238)
        try send(.leftMouseDragged, x: 258)
        try send(.leftMouseDragged, x: 318)
        XCTAssertEqual(model.canvas.convert(model.canvas.bounds, to: nil).minX, 321, accuracy: 1)
        try send(.leftMouseUp, x: 318)
        XCTAssertEqual(model.panelWidth(), 320, accuracy: 1)
        try send(.leftMouseDown, x: 318, clicks: 2)
        XCTAssertEqual(model.panelWidth(), 240)
    }

    func testToolbarFitsAtCompactAndRegularWidths() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["Words"]]), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let window = try XCTUnwrap(document.windowControllers.first?.window)
        let toolbar = try XCTUnwrap(window.toolbar)
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        model.fileName = "A long document name that needs truncation.pdf"
        func leading() throws -> CGRect {
            let view = try XCTUnwrap(toolbar.items.first { $0.view != nil }?.view)
            return view.convert(view.bounds, to: nil)
        }
        var start: CGRect?
        for width in [1080, 900, 520, 600, 720, 756, 520, 1080] {
            window.setContentSize(NSSize(width: width, height: 600))
            window.layoutIfNeeded()
            // AppKit lays out the toolbar again after SwiftUI reports the new content width.
            RunLoop.main.run(until: Date() + 0.25)
            wait(upTo: 2) {
                model.width == CGFloat(width) && toolbar.visibleItems?.filter { $0.view != nil }.count == 3
            }
            XCTAssertEqual(model.width, CGFloat(width))
            let visible = try XCTUnwrap(toolbar.visibleItems)
            XCTAssertEqual(visible.filter { $0.view != nil }.count, 3, "Toolbar overflow at \(width)")
            let now = try leading()
            XCTAssertEqual(now.minX, start?.minX ?? now.minX, accuracy: 1, "The sidebar button moved at \(width)")
            if start == nil { start = now }
        }
        XCTAssertEqual(try leading().width, try XCTUnwrap(start).width, accuracy: 1, "The title gets its space back")
        model.fileName = "A.pdf"
        RunLoop.main.run(until: Date() + 0.25)
        let short = try leading().width
        model.fileName = "A much longer name.pdf"
        RunLoop.main.run(until: Date() + 0.25)
        XCTAssertGreaterThan(try leading().width, short + 60, "A new name isn't squeezed into the old one's space")
    }

    func testTypingInThePageFieldOfTheToolbar() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: (1...9).map { ["Page \($0)"] }), ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        defer { document.close() }
        let model = try XCTUnwrap((document.windowControllers.first as? ReaderWindowController)?.model)
        let window = try XCTUnwrap(model.canvas.window)
        window.setContentSize(NSSize(width: 1080, height: 700))
        func settle() { RunLoop.main.run(until: Date() + 0.2) }
        func fields(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields($0) } }
        window.layoutIfNeeded()
        settle()
        let frame = try XCTUnwrap(window.contentView?.superview)
        let field = try XCTUnwrap(fields(frame).first { $0.isEditable && $0.stringValue == "1" })

        func type(_ text: String, then command: Selector) throws {
            XCTAssertTrue(window.makeFirstResponder(field))
            settle()
            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
            XCTAssertEqual(editor.selectedRange().length, (field.stringValue as NSString).length, "typing replaces the old value")
            editor.insertText(text, replacementRange: editor.selectedRange())
            settle()
            if let folder = ProcessInfo.processInfo.environment["NANOPDF_SAMPLES"], let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: image)
                try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appending(path: "page-\(text).png"))
            }
            editor.doCommand(by: command)
            settle()
        }
        try type("4", then: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(model.pageIndex, 3)
        XCTAssertEqual(field.stringValue, "4")
        let responder = try XCTUnwrap(window.firstResponder as? NSView, "\(String(describing: window.firstResponder))")
        XCTAssertTrue(responder.isDescendant(of: model.canvas), "the arrow keys scroll again, not \(responder)")
        try type("7", then: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(model.pageIndex, 3, "Esc stays on the page")
        XCTAssertEqual(field.stringValue, "4")
        try type("huge", then: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(field.stringValue, "4")
        XCTAssertTrue((window.firstResponder as? NSView)?.isDescendant(of: model.canvas) == true)
        for _ in 0..<2 {
            (window.windowController as? ReaderWindowController)?.goToPage(nil)
            settle()
            let editor = try XCTUnwrap(field.currentEditor(), "Go to Page starts typing, each time")
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            settle()
            XCTAssertNil(field.currentEditor())
        }

        window.makeKeyAndOrderFront(nil)
        settle()
        let box = try XCTUnwrap(window.toolbar?.items.first { $0.view.map(field.isDescendant) == true }?.view)
        let bounds = box.convert(box.bounds, to: nil)
        func click(_ x: CGFloat) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: bounds.midY), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            }
            settle()
        }
        let zoom = model.zoom
        try click(bounds.minX + 85)
        XCTAssertGreaterThan(model.zoom, zoom, "The zoom button takes the click")
        XCTAssertNil(field.currentEditor())
        try click(bounds.maxX - 12)
        XCTAssertNotNil(field.currentEditor(), "Clicking the page count starts typing too")
    }

    func testDockClosesAllWindowsAndAsksAboutChanges() throws {
        let app = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let controller = NSDocumentController.shared
        func settle() { RunLoop.main.run(until: Date() + 0.4) }
        func open(_ name: String) throws -> PDFFileDocument {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name).pdf")
            try makePDF(pages: [[name]]).write(to: url)
            addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            let document = try PDFFileDocument(contentsOf: url, ofType: "com.adobe.pdf")
            controller.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            return document
        }
        func windows() -> [NSWindow] { NSApp.windows.filter { ($0.isVisible || $0.isMiniaturized) && $0.styleMask.contains(.closable) } }
        func buttons(_ view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) } }

        _ = try open("One")
        _ = try open("Two")
        settle()
        let item = try XCTUnwrap(app.applicationDockMenu(NSApp)?.items.first)
        XCTAssertEqual(item.title, "Close All Windows")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        settle()
        XCTAssertTrue(controller.documents.isEmpty)
        XCTAssertEqual(windows().map(\.title), [], "not even the recent files window")
        XCTAssertNil(app.applicationDockMenu(NSApp), "nothing left to close")

        let edited = try open("Edited")
        edited.updateChangeCount(.changeDone)
        settle()
        let window = try XCTUnwrap(edited.windowControllers.first?.window)
        func answer(_ title: String) throws {
            app.closeAllWindows(nil)
            settle()
            let sheet = try XCTUnwrap(window.attachedSheet, "asks about the changes")
            let all = buttons(try XCTUnwrap(sheet.contentView))
            try XCTUnwrap(all.first { $0.title.hasPrefix(title) }, "\(all.map(\.title))").performClick(nil)
            settle()
        }
        try answer("Cancel")
        XCTAssertEqual(controller.documents, [edited], "Cancel keeps it open")
        XCTAssertTrue(edited.isDocumentEdited)
        try answer("Don")
        XCTAssertTrue(controller.documents.isEmpty)
        XCTAssertEqual(windows().map(\.title), [])

        try open("Last").close()
        settle()
        XCTAssertEqual(windows().count, 1, "closing one PDF the usual way still shows recent files")
        windows().forEach { $0.close() }
    }

    func testBackReturnsToThePlaceBeforeAJump() throws {
        let (_, model) = try open(makePDF(pages: (1...9).map { ["Page \($0)"] }))
        let controller = ReaderWindowController(model: model)
        let window = try XCTUnwrap(controller.window)
        window.orderFront(nil)
        defer { window.close() }
        func settle() { RunLoop.main.run(until: Date() + 0.1) }
        let canvas = model.canvas
        let link = PDFActionGoTo(destination: PDFDestination(page: model.pdf.page(at: 6)!, at: CGPoint(x: 0, y: 700)))
        let match = try XCTUnwrap(model.pdf.findString("Page 8", withOptions: []).first)
        settle()
        for (name, jump) in [("page", { model.go(toPage: 5) }), ("link", { canvas.perform(link) }), ("match", { canvas.go(to: match) })] {
            canvas.go(to: PDFDestination(page: model.pdf.page(at: 2)!, at: CGPoint(x: 0, y: 500)))
            settle()
            let place = canvas.scrollOrigin
            jump()
            settle()
            XCTAssertGreaterThan(model.pageIndex, 3, name)
            controller.goBackInHistory(nil)
            settle()
            XCTAssertEqual(model.pageIndex, 2, name)
            XCTAssertEqual(canvas.scrollOrigin.y, place.y, accuracy: 1, name)
        }
    }

    func testUndoToastWaitsForThePointer() throws {
        let (_, model) = try open(makePDF(pages: [["One"]]))
        model.undoToastTime = .milliseconds(100)
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date() + seconds) }

        model.showMessage("Note removed", canUndo: true)
        model.toastHovered(true)
        wait(0.4)
        XCTAssertNotNil(model.toast, "stays while the pointer is on it")
        model.showMessage("Annotation removed", canUndo: true)
        wait(0.4)
        XCTAssertEqual(model.toast?.text, "Annotation removed", "a newer one under the same pointer stays too")
        model.toastHovered(false)
        XCTAssertNotNil(model.toast, "leaving starts the time again")
        wait(0.4)
        XCTAssertNil(model.toast)

        model.showMessage("Copied")
        model.toastHovered(true)
        wait(3)
        XCTAssertNil(model.toast, "a message without Undo leaves on time")
    }

    func testUndoToastOnlyUndoesWhatItSays() throws {
        let (document, model) = try open(makePDF(pages: [["One line of text"]]))
        let (undo, step) = try steps(document)
        let page = document.pdf.page(at: 0)!
        func highlight(at start: Int) {
            model.canvas.setCurrentSelection(page.selection(for: NSRange(location: start, length: 3)), animate: false)
            model.choose(Ink.all[0])
        }
        func remove() { model.clicked(marks(in: document.pdf)[0]); model.removeBubbleMark() }

        step { highlight(at: 0) }
        step { remove() }
        XCTAssertEqual(model.toast?.canUndo, true)
        undo.undo()
        XCTAssertEqual(marks(in: document.pdf).count, 1)
        XCTAssertNil(model.toast, "already undone")

        step { remove() }
        step { highlight(at: 9) }
        XCTAssertNil(model.toast, "Undo would now take away the new highlight")

        step { remove() }
        model.undoLast()
        XCTAssertEqual(marks(in: document.pdf).count, 1)
        XCTAssertNil(model.toast)
    }

    func testArrowKeysMoveThroughTheSidebar() throws {
        func node(_ title: String, _ page: Int, _ children: [[String: Any]] = []) -> [String: Any] {
            var node: [String: Any] = [kCGPDFOutlineTitle as String: title, kCGPDFOutlineDestination as String: page]
            if !children.isEmpty { node[kCGPDFOutlineChildren as String] = children }
            return node
        }
        let outline = [kCGPDFOutlineChildren as String: [node("Start", 1), node("Part", 2, [node("One", 3), node("Two", 4)]), node("End", 5)]]
        let (document, model) = try open(makePDF(pages: (1...5).map { ["Page \($0)"] }, outline: outline))
        func current() -> String? { model.currentChapter(in: model.visibleChapters).map { model.chapters[$0].title } }

        model.show(.contents)
        XCTAssertTrue(model.panelOpen)
        model.go(to: model.chapters[0])
        model.movePanel(by: -1)
        XCTAssertEqual(current(), "Start", "stops at the top")
        model.movePanel(by: 1); model.movePanel(by: 1)
        XCTAssertEqual(current(), "One")
        model.expandPanel(false)
        XCTAssertEqual(current(), "Part", "left goes out to the parent")
        XCTAssertTrue(model.collapsed.isEmpty)
        model.expandPanel(false)
        XCTAssertEqual(model.visibleChapters.map(\.title), ["Start", "Part", "End"], "then closes it")
        model.movePanel(by: 1)
        XCTAssertEqual(current(), "End", "skips what's hidden")
        model.movePanel(by: 1)
        XCTAssertEqual(current(), "End", "stops at the bottom")
        model.movePanel(by: -1); model.expandPanel(true)
        XCTAssertTrue(model.collapsed.isEmpty)
        XCTAssertEqual(current(), "Part", "right opens it first")
        model.expandPanel(true)
        XCTAssertEqual(current(), "One")

        model.show(.pages)
        model.movePanel(by: 1)
        XCTAssertEqual(model.pageIndex, 3)

        for index in [0, 4] {
            model.canvas.setCurrentSelection(document.pdf.page(at: index)!.selection(for: NSRange(location: 0, length: 4)), animate: false)
            model.choose(Ink.all[0])
        }
        model.loadNotes()
        model.closeBubble()
        model.show(.notes)
        model.movePanel(by: 1)
        XCTAssertEqual(model.pickedNote, model.notes[1].id, "starts from the page being read")
        model.movePanel(by: -1)
        XCTAssertEqual(model.pickedNote, model.notes[0].id)
        XCTAssertEqual(model.pageIndex, 0)
        XCTAssertNil(model.bubble, "moving doesn't open notes")
    }

    func testRotatingTheViewIsNotSaved() throws {
        let (document, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        document.pdf.page(at: 1)!.rotation = 180
        model.rotate()
        XCTAssertEqual(document.pdf.page(at: 0)!.rotation, 90)
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertEqual((0..<2).map { saved.page(at: $0)!.rotation }, [0, 180])
        XCTAssertEqual(document.pdf.page(at: 0)!.rotation, 90, "the view itself stays rotated")
    }

    func testRotatingLeftIsNotSaved() throws {
        let (document, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        document.pdf.page(at: 1)!.rotation = 180
        model.rotate(clockwise: false)
        XCTAssertEqual((0..<2).map { document.pdf.page(at: $0)!.rotation }, [270, 90])
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertEqual((0..<2).map { saved.page(at: $0)!.rotation }, [0, 180])
    }

    func testRotatingKeepsAChosenZoomButRefitsAFit() throws {
        let (_, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        model.canvas.zoom(to: 2)
        model.rotate()
        XCTAssertEqual(model.zoom, 2, accuracy: 0.001, "a zoom the reader chose stays")
        XCTAssertNil(model.canvas.fit)
        model.rotate(clockwise: false)
        XCTAssertEqual(model.zoom, 2, accuracy: 0.001, "either way")

        model.canvas.setFit(.page)
        let upright = model.zoom
        model.rotate()
        XCTAssertEqual(model.canvas.fit, .page, "the fit stays on")
        XCTAssertNotEqual(model.zoom, upright, accuracy: 0.001, "and is worked out for the turned page")
    }

    func testRotatingRightThenLeftRestoresPages() throws {
        let (document, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        document.pdf.page(at: 1)!.rotation = 90
        model.rotate()
        model.rotate(clockwise: false)
        XCTAssertEqual((0..<2).map { document.pdf.page(at: $0)!.rotation }, [0, 90])
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertEqual((0..<2).map { saved.page(at: $0)!.rotation }, [0, 90])
    }

    func testContentsKeepNestingPagesAndSurviveSaving() throws {
        func node(_ title: String, _ page: Int, _ children: [[String: Any]] = []) -> [String: Any] {
            var node: [String: Any] = [kCGPDFOutlineTitle as String: title, kCGPDFOutlineDestination as String: page]
            if !children.isEmpty { node[kCGPDFOutlineChildren as String] = children }
            return node
        }
        let outline = [kCGPDFOutlineChildren as String: [node("Part", 1, [node("Section", 2)]), node("End", 3)]]
        let (document, model) = try open(makePDF(pages: [["One"], ["Two"], ["Three"]], outline: outline))
        let page = document.pdf.page(at: 0)!
        model.canvas.setCurrentSelection(page.selection(for: page.bounds(for: .cropBox)), animate: false)
        model.choose(Ink.all[0])
        model.rotate()

        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        for (name, pdf) in [("open", document.pdf), ("saved", saved)] {
            let chapters = Chapter.list(from: pdf)
            XCTAssertEqual(chapters.map(\.title), ["Part", "Section", "End"], name)
            guard chapters.count == 3 else { continue }
            XCTAssertEqual(chapters.map(\.page), [0, 1, 2])
            XCTAssertEqual(chapters.map(\.depth), [0, 1, 0])
            XCTAssertEqual(chapters.map(\.hasChildren), [true, false, false])
            XCTAssertEqual(chapters[1].parent, 0)
        }
    }

    func testPageBoxRejectsPagesThatDoNotExist() throws {
        let (_, model) = try open(makePDF(pages: (1...5).map { ["Page \($0)"] }))
        for bad in ["0", "6", "", "two", "-1"] { XCTAssertFalse(model.go(toPageText: bad), bad) }
        XCTAssertEqual(model.toast?.text, "Enter a page from 1 to 5")
        XCTAssertTrue(model.go(toPageText: " 5 "))
        XCTAssertEqual(model.pageIndex, 4)
    }

    func testFitSettings() throws {
        let (_, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        XCTAssertEqual(model.zoom, 1.25, accuracy: 0.01)
        model.canvas.setFit(.width)
        XCTAssertEqual(model.fit, .width)
        XCTAssertGreaterThan(model.zoom, 1.35)
        model.canvas.setFit(.page)
        XCTAssertEqual(model.fit, .page)
        XCTAssertLessThan(model.zoom * 792, 700)
        model.zoomIn()
        XCTAssertNil(model.fit)
        for _ in 0..<70 { model.zoomIn() }
        XCTAssertEqual(model.zoomText, "600%")
        for _ in 0..<70 { model.zoomOut() }
        XCTAssertEqual(model.zoomText, "20%")
    }

    func testSearchFindsEveryMatchAndStepsAround() async throws {
        let (_, model) = try open(makePDF(pages: [["Tide and tide"], ["nothing"], ["the TIDE table"]]))
        model.openSearch()
        model.query = "tide"
        let done = expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { !model.searching } }, evaluatedWith: nil)
        await fulfillment(of: [done], timeout: 10)
        XCTAssertEqual(model.matches.count, 3)
        XCTAssertEqual(model.matchIndex, 0)
        model.step(-1)
        XCTAssertEqual(model.matchIndex, 2)
        model.step(1)
        XCTAssertEqual(model.matchIndex, 0)
        model.closeSearch()
        XCTAssertTrue(model.matches.isEmpty)
    }

    func testClosingARunningSearchStaysOnThePage() throws {
        let (document, model) = try open(makePDF(pages: (0..<400).map { _ in Array(repeating: "banana", count: 25) }))
        model.go(toPage: 390)
        model.openSearch()
        model.query = "banana"
        let deadline = Date() + 10
        while model.matches.isEmpty && Date() < deadline { RunLoop.main.run(until: Date() + 0.002) }
        XCTAssertTrue(document.pdf.isFinding, "still searching")
        XCTAssertNil(model.matchIndex, "only earlier pages have matched so far")
        model.closeSearch()
        XCTAssertEqual(model.pageIndex, 390)
    }

    func testLockedPDFOpensWithTheRightPasswordAndStaysReadOnly() throws {
        let (_, model) = try open(makePDF(pages: [["Secret"]], password: "tide"))
        XCTAssertTrue(model.isLocked)
        XCTAssertFalse(model.unlock(with: "wrong"))
        XCTAssertTrue(model.unlock(with: "tide"))
        XCTAssertEqual(model.pageCount, 1)
        XCTAssertFalse(model.canAnnotate)
    }

    func testReadingPlaceIsRememberedPerFile() throws {
        let name = "NanoPDFTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = ReadingStore(defaults: defaults)
        let a = URL(fileURLWithPath: "/tmp/a.pdf"), b = URL(fileURLWithPath: "/tmp/b.pdf")
        let place = ReadingStore.Place(page: 159, pageCount: 337, x: 0, y: 500)
        store.save(place, for: a)
        XCTAssertEqual(ReadingStore(defaults: defaults).place(for: a), place)
        XCTAssertNil(store.place(for: b))
        let old = Data(#"{"page":3,"pageCount":9,"date":0}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ReadingStore.Place.self, from: old).page, 3, "older saves still load")
    }

    func testRecentFilesAreNewestFirstAndCanBeCleared() throws {
        XCTAssertTrue(NSDocumentController.shared is DocumentController, "Clear Menu reaches our own list")
        let suite = "nanopdf-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = ReadingStore(defaults: defaults)
        func read(_ name: String, at date: Date) { store.save(.init(page: 2, pageCount: 9, date: date), for: folder.appending(path: name)) }
        func recent(_ count: Int = 6) -> [String] { store.recent(count).map(\.url.lastPathComponent) }
        for name in ["a.pdf", "b.pdf", "c.pdf"] { try Data().write(to: folder.appending(path: name)) }
        read("b.pdf", at: Date() - 10)
        read("gone.pdf", at: Date() - 20)
        read("a.pdf", at: Date() - 30)
        read("c.pdf", at: Date() - 40)
        XCTAssertEqual(recent(), ["b.pdf", "a.pdf", "c.pdf"], "files that are gone are left out")
        XCTAssertEqual(recent(2), ["b.pdf", "a.pdf"])
        store.clearRecent()
        XCTAssertEqual(recent(), [])
        XCTAssertEqual(store.place(for: folder.appending(path: "a.pdf"))?.page, 2, "the place is still remembered")
        read("c.pdf", at: Date() + 1)
        XCTAssertEqual(recent(), ["c.pdf"], "reading a file again brings it back")
    }

    func testPinnedFilesSurviveReadingAndClearingHistory() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = ReadingStore(defaults: defaults)
        let files = (1...8).map { folder.appending(path: "\($0).pdf") }
        for (index, url) in files.enumerated() {
            try Data().write(to: url)
            store.save(.init(page: 0, pageCount: 5, date: Date() - Double(20 - index)), for: url)
        }
        let first = files[0]
        let shelf = Shelf(store: store)
        shelf.reload()
        XCTAssertEqual(shelf.books.count, 8)
        shelf.togglePin(try XCTUnwrap(shelf.books.last))
        XCTAssertEqual(shelf.books.first?.url, first)
        XCTAssertEqual(shelf.books.first?.pinned, true)
        XCTAssertEqual(store.recent(2).map(\.url), [first, files[7]])
        store.save(.init(page: 3, pageCount: 5), for: first)
        let reopened = ReadingStore(defaults: defaults)
        reopened.clearRecent()
        XCTAssertEqual(reopened.recent(6).map(\.url), [first])
        reopened.togglePin(for: first)
        XCTAssertTrue(reopened.recent(6).isEmpty)
        XCTAssertEqual(reopened.place(for: first)?.page, 3)
    }

    func testPinnedMenuListsPinnedFiles() throws {
        let suite = "nanopdf-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        for sub in ["a", "b"] {
            try FileManager.default.createDirectory(at: folder.appending(path: sub), withIntermediateDirectories: true)
        }
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let store = ReadingStore(defaults: defaults)
        let pinnedMenu = PinnedMenu(store: store)
        let menu = NSMenu()
        func titles() -> [String] {
            pinnedMenu.menuNeedsUpdate(menu)
            return menu.items.map(\.title)
        }

        let files = ["a/Notes.pdf", "b/Notes.pdf", "a/Tide.pdf", "a/Other.pdf"].map { folder.appending(path: $0) }
        for (index, url) in files.enumerated() {
            try Data().write(to: url)
            store.save(.init(page: 0, pageCount: 2, date: Date() - Double(index)), for: url)
        }
        XCTAssertEqual(titles(), ["No Pinned PDFs"])
        XCTAssertFalse(menu.items[0].isEnabled)

        for url in files.prefix(3) { store.togglePin(for: url) }
        XCTAssertEqual(Set(titles()), ["Notes — a", "Notes — b", "Tide"], "only pinned files, same names told apart by folder")
        XCTAssertTrue(menu.items.allSatisfy { $0.isEnabled && $0.image != nil && $0.representedObject is URL })

        store.togglePin(for: files[2])
        XCTAssertFalse(titles().contains("Tide"), "unpinning shows the next time it opens")
    }

    func testPinnedSitsUnderOpenRecent() throws {
        let file = try XCTUnwrap(NSApp.mainMenu?.items.first { $0.title == "File" }?.submenu)
        let titles = file.items.map(\.title)
        let open = try XCTUnwrap(titles.firstIndex(of: "Open…"))
        XCTAssertEqual(titles[open + 1], "Open Recent")
        XCTAssertEqual(titles[open + 2], "Pinned")
    }

    func testInfoListsOnlyWhatThePDFSays() throws {
        let (document, model) = try open(makePDF(pages: [["One"], ["Two"]]))
        document.pdf.documentAttributes = [:]
        XCTAssertEqual(PDFInfo(model).title, model.fileName)
        XCTAssertEqual(PDFInfo(model).rows.map(\.name), ["Pages"])

        let made = Date(timeIntervalSince1970: 1_500_000_000)
        document.pdf.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: " A\n title ", PDFDocumentAttribute.authorAttribute: "Ada",
            PDFDocumentAttribute.subjectAttribute: String(repeating: "x", count: 500), PDFDocumentAttribute.creationDateAttribute: made,
        ]
        let url = FileManager.default.temporaryDirectory.appending(path: "nanopdf-\(UUID().uuidString).pdf")
        try Data(count: 2000).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        document.fileURL = url
        let info = PDFInfo(model)
        XCTAssertEqual(info.title, "A title")
        XCTAssertEqual(info.rows.map(\.name), ["Author", "Subject", "Pages", "Size", "Created"])
        XCTAssertEqual(info.rows[1].value.count, 121, "long text is cut short")
        XCTAssertTrue(info.rows[2].value.hasPrefix("2, "))
        XCTAssertEqual(info.rows[4].value, made.formatted(date: .long, time: .omitted))
        model.rotate()
        XCTAssertEqual(PDFInfo(model).rows[2].value, info.rows[2].value, "turning the view doesn't change the page size")

        let (_, locked) = try open(makePDF(pages: [["Secret"]], password: "pw"))
        XCTAssertTrue(locked.unlock(with: "pw"))
        XCTAssertTrue(PDFInfo(locked).rows.contains { $0.name == "Protection" && $0.value.hasPrefix("Can’t be annotated") })
    }

    func testInfoWindowClosesWithItsPDF() throws {
        let document = PDFFileDocument()
        try document.read(from: makePDF(pages: [["One"]]), ofType: "com.adobe.pdf")
        document.fileURL = URL(fileURLWithPath: "/tmp/nanopdf-info.pdf")
        document.makeWindowControllers()
        let controller = try XCTUnwrap(document.windowControllers.first as? ReaderWindowController)
        controller.showInfo(nil)
        let info = try XCTUnwrap(controller.infoWindow)
        if NSApp.isFullKeyboardAccessEnabled { XCTAssertTrue(info.firstResponder === info, "no button starts out focused") }
        XCTAssertTrue(info.isVisible)
        XCTAssertEqual(info.frame.width, 320, "sized before it shows")
        let place = NSPoint(x: info.frame.minX, y: info.frame.maxY)
        XCTAssertFalse(info.canBecomeMain, "menu commands still go to the PDF")
        info.cancelOperation(nil)
        XCTAssertFalse(info.isVisible, "Esc closes it")
        controller.showInfo(nil)
        XCTAssertTrue(info.isVisible, "the same window comes back")
        XCTAssertEqual(NSPoint(x: info.frame.minX, y: info.frame.maxY), place, "where it was")
        document.close()
        XCTAssertFalse(info.isVisible)
    }

    // MARK: Discarding changes

    /// Opens a real file in a window, as the app does.
    private func openFile(_ data: Data) throws -> (PDFFileDocument, ReaderModel, NSWindow) {
        let url = FileManager.default.temporaryDirectory.appending(path: "nanopdf-\(UUID().uuidString).pdf")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let document = try PDFFileDocument(contentsOf: url, ofType: "com.adobe.pdf")
        document.makeWindowControllers()
        let controller = try XCTUnwrap(document.windowControllers.first as? ReaderWindowController)
        let window = try XCTUnwrap(controller.window)
        window.setContentSize(NSSize(width: 900, height: 700))
        window.layoutIfNeeded()
        return (document, controller.model, window)
    }

    private func wait(upTo seconds: Double = 5, until done: () -> Bool) {
        let deadline = Date() + seconds
        while !done() && Date() < deadline { RunLoop.main.run(until: Date() + 0.005) }
    }

    func testDiscardingChangesGoesBackToTheLastSaveInTheSamePlace() throws {
        let source = try XCTUnwrap(PDFDocument(data: makePDF(pages: (1...9).map { ["Page \($0) has words"] })))
        source.page(at: 5)!.addAnnotation(Mark.make(.highlight, over: source.page(at: 5)!.selection(for: NSRange(location: 0, length: 4))!, ink: Ink.all[1])[0].annotation)
        let (document, model, window) = try openFile(XCTUnwrap(source.dataRepresentation()))
        defer { document.close() }
        let item = NSMenuItem(title: "", action: #selector(PDFFileDocument.discardChanges(_:)), keyEquivalent: "")
        XCTAssertFalse(document.validateUserInterfaceItem(item), "nothing to discard")
        model.loadNotes()
        model.rotate()
        model.go(toPage: 5)
        model.canvas.zoom(to: 1.5)
        // PDFKit nudges the page a moment after a zoom, so wait until it's still.
        var origin = model.canvas.scrollOrigin, since = Date()
        wait {
            if model.canvas.scrollOrigin != origin { origin = model.canvas.scrollOrigin; since = Date() }
            return Date().timeIntervalSince(since) > 0.25
        }
        XCTAssertEqual(model.pageIndex, 5)
        let place = try XCTUnwrap(model.canvas.currentDestination).point, page = model.pageIndex

        // Each as its own undo step, as clicks would be.
        let (undo, step) = try steps(document)
        step {
            model.canvas.setCurrentSelection(document.pdf.page(at: 5)!.selection(for: NSRange(location: 7, length: 3)), animate: false)
            model.choose(Ink.all[0])
        }
        step {
            model.addNote(at: CGPoint(x: 300, y: 400), on: document.pdf.page(at: 5)!)
            model.draft = "Half a thought"
            model.closeBubble()
        }
        undo.groupsByEvent = true
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertTrue(document.validateUserInterfaceItem(item))

        func answer(_ response: NSApplication.ModalResponse) throws {
            document.discardChanges(nil)
            wait { window.attachedSheet != nil }
            window.endSheet(try XCTUnwrap(window.attachedSheet), returnCode: response)
            wait { window.attachedSheet == nil }
        }
        try answer(.alertSecondButtonReturn)
        XCTAssertEqual(marks(in: document.pdf).count, 3, "Cancel leaves everything alone")
        XCTAssertTrue(marks(in: document.pdf).contains { $0.comment == "Half a thought" })
        XCTAssertTrue(document.isDocumentEdited)

        model.addNote(at: CGPoint(x: 200, y: 300), on: document.pdf.page(at: 5)!)
        model.draft = "Still being written"
        try answer(.alertFirstButtonReturn)
        wait { !document.isDocumentEdited }
        RunLoop.main.run(until: Date() + 0.1)
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertFalse(model.edited)
        XCTAssertFalse(document.undoManager?.canUndo == true)
        XCTAssertTrue(model.pdf === document.pdf)
        XCTAssertTrue(model.canvas.document === document.pdf)
        XCTAssertEqual(marks(in: document.pdf).count, 1, "the saved highlight stays")
        XCTAssertEqual(model.notes.count, 1)
        XCTAssertNil(model.bubble)
        XCTAssertEqual(model.pageIndex, page)
        XCTAssertEqual(model.zoom, 1.5, accuracy: 0.001)
        let now = try XCTUnwrap(model.canvas.currentDestination).point
        XCTAssertEqual(now.x, place.x, accuracy: 2)
        XCTAssertEqual(now.y, place.y, accuracy: 2)
        XCTAssertEqual(document.pdf.page(at: 0)!.rotation, 90, "still turned")

        model.openSearch()
        model.query = "words"
        wait { model.matches.count == 9 && !model.searching }
        XCTAssertEqual(model.matches.count, 9, "search uses the new copy")
        model.closeSearch()
        model.addNote(at: CGPoint(x: 300, y: 400), on: document.pdf.page(at: 5)!)
        model.draft = "Another"
        model.closeBubble()
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertEqual(marks(in: saved).count, 2)
        XCTAssertEqual(saved.page(at: 0)!.rotation, 0)
    }

    func testDiscardingFormEntriesKeepsAProtectedPDFOpen() throws {
        let (document, model, _) = try openFile(makeForm(password: "pw"))
        defer { document.close() }
        XCTAssertTrue(model.unlock(with: "pw"))
        wait { model.canvas.window != nil }
        XCTAssertNotNil(model.canvas.window)
        func field() -> PDFAnnotation? { document.pdf.page(at: 0)?.annotations.first { $0.type == "Widget" } }
        let before = field()?.widgetStringValue
        field()?.widgetStringValue = "Ada Lovelace"
        model.typingInForm = true
        XCTAssertTrue(document.isDocumentEdited)
        try document.revert(toContentsOf: XCTUnwrap(document.fileURL), ofType: "com.adobe.pdf")
        XCTAssertFalse(model.isLocked, "doesn't ask for the password again")
        XCTAssertFalse(document.pdf.isLocked)
        XCTAssertEqual(field()?.widgetStringValue, before)
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testDiscardingWhenTheFileIsGoneKeepsTheChanges() throws {
        let (document, model, _) = try openFile(makePDF(pages: [["Words"]]))
        defer { document.close() }
        let url = try XCTUnwrap(document.fileURL)
        model.addNote(at: CGPoint(x: 300, y: 400), on: document.pdf.page(at: 0)!)
        model.draft = "Keep me"
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try document.revert(toContentsOf: url, ofType: "com.adobe.pdf"))
        XCTAssertEqual(marks(in: document.pdf).map(\.comment), ["Keep me"])
    }

    func testDamagedFileIsRejected() {
        XCTAssertThrowsError(try PDFFileDocument().read(from: Data("not a pdf".utf8), ofType: "com.adobe.pdf"))
    }
}

final class PageLookaheadTests: XCTestCase {
    func testNavigation() {
        var plan = PageLookahead(depth: 2)
        XCTAssertEqual(plan.targets(visible: 0...1, count: 8), [2, 3])
        XCTAssertEqual(plan.targets(visible: 5...6, count: 8), [7])
        XCTAssertEqual(plan.targets(visible: 6...7, count: 8), [])
        XCTAssertEqual(plan.targets(visible: 4...6, count: 8), [3, 2])
        XCTAssertEqual(plan.targets(visible: 4...5, count: 8), [3, 2])
        XCTAssertEqual(plan.targets(visible: 0...0, count: 8), [])
        XCTAssertEqual(plan.targets(visible: 1...2, count: 8), [3, 4])
    }

    func testDepth() {
        var plan = PageLookahead(depth: 3)
        XCTAssertEqual(plan.targets(visible: 10...11, count: 228), [12, 13, 14])
        XCTAssertEqual(plan.targets(visible: 9...10, count: 228), [8, 7, 6])
        XCTAssertEqual(plan.targets(visible: 1...1, count: 228), [0])
    }
}
