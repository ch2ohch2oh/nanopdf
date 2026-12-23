import AppKit
import PDFKit

@objc(PDFFileDocument)
class PDFFileDocument: NSDocument {
    nonisolated(unsafe) private(set) var pdf = PDFDocument()
    /// Rotation applied for viewing only. It's taken back out when saving.
    nonisolated(unsafe) var viewRotation = 0
    private weak var model: ReaderModel?
    /// Set once this copy's signature is gone, so the warning only appears once.
    private var signatureGivenUp = false
    private var namingCopy = false

    // Files only change when the user presses Save.
    override class var autosavesInPlace: Bool { false }

    override func read(from data: Data, ofType typeName: String) throws {
        guard let pdf = PDFDocument(data: data) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadCorruptFileError)
        }
        self.pdf = pdf
    }

    override func data(ofType typeName: String) throws -> Data {
        try PDFWriter.data(for: pdf, removingRotation: viewRotation)
    }

    override func makeWindowControllers() {
        let model = ReaderModel(document: self)
        self.model = model
        addWindowController(ReaderWindowController(model: model))
        (NSApp.delegate as? AppDelegate)?.documentOpened()
    }

    override func updateChangeCount(_ change: NSDocument.ChangeType) {
        super.updateChangeCount(change)
        refreshEdited()
    }

    /// Text still being typed, in a comment or a form, counts as a change, so closing or quitting asks about it.
    override var isDocumentEdited: Bool { super.isDocumentEdited || model?.hasDraft == true || model?.typingInForm == true }

    func refreshEdited() { model?.edited = isDocumentEdited }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        model?.typingInForm = false
        refreshEdited()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSDocument.save(_:)) { return isDocumentEdited }
        if item.action == #selector(discardChanges(_:)) { return isDocumentEdited && fileURL != nil }
        return super.validateUserInterfaceItem(item)
    }

    /// Changes after Save As, and when the file is renamed in Finder.
    override var fileURL: URL? {
        didSet { DispatchQueue.main.async { self.model?.fileName = self.displayName ?? "" } }
    }

    // MARK: Saving and closing

    /// Puts anything still being typed into the PDF, and counts it as a change right away. Left alone, AppKit waits for
    /// the current event to end, which is after a save has begun, and the document would still look unsaved afterwards.
    private func finishWriting() {
        guard let model else { return }
        guard model.hasDraft || model.typingInForm, let undoManager, undoManager.groupsByEvent,
              undoManager.groupingLevel == 0 else { return model.finishWriting() }
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        model.finishWriting()
        undoManager.endUndoGrouping()
        undoManager.groupsByEvent = true
    }

    /// Save, ⌘S and the prompt when closing all come through here.
    override func save(withDelegate delegate: Any?, didSave: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        finishWriting()
        guard !signatureGivenUp, Signature.isPresent(in: pdf), let window = windowForSheet else {
            return super.save(withDelegate: delegate, didSave: didSave, contextInfo: contextInfo)
        }
        let alert = NSAlert()
        alert.messageText = "“\(displayName ?? "This PDF")” is digitally signed"
        alert.informativeText = "Saving your changes into it will make the signature invalid. Save a copy to keep the signed original as it is."
        alert.addButton(withTitle: "Save a Copy…")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Save Anyway").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { answer in
            switch answer {
            case .alertFirstButtonReturn:
                self.namingCopy = true
                self.runModalSavePanel(for: .saveAsOperation, delegate: delegate, didSave: didSave, contextInfo: contextInfo)
            case .alertThirdButtonReturn:
                super.save(withDelegate: delegate, didSave: didSave, contextInfo: contextInfo)
            default:
                self.reportCancelled(to: delegate, didSave, contextInfo)
            }
        }
    }

    @objc func discardChanges(_ sender: Any?) {
        guard let window = windowForSheet, let url = fileURL, let type = fileType else { return }
        let alert = NSAlert()
        alert.messageText = "Discard your changes?"
        alert.informativeText = "Highlights, notes and form entries you’ve added since you last saved will be lost. You can’t undo this."
        let discard = alert.addButton(withTitle: "Discard My Changes")
        discard.hasDestructiveAction = true
        // Pressing Return shouldn't be enough to lose work.
        discard.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            do { try self.revert(toContentsOf: url, ofType: type) } catch { self.presentError(error) }
        }
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        // End any typing first. Otherwise it would count as a new change once the old ones are gone.
        finishWriting()
        try super.revert(toContentsOf: url, ofType: typeName)
        undoManager?.removeAllActions()
        model?.reload(pdf)
    }

    override func prepareSavePanel(_ savePanel: NSSavePanel) -> Bool {
        if namingCopy, let name = fileURL?.deletingPathExtension().lastPathComponent {
            savePanel.nameFieldStringValue = name + " with notes"
        }
        namingCopy = false
        return super.prepareSavePanel(savePanel)
    }

    override func save(to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        finishWriting()
        super.save(to: url, ofType: typeName, for: saveOperation) { error in
            if error == nil, saveOperation != .saveToOperation { self.signatureGivenUp = true }
            if error == nil, saveOperation == .saveOperation || saveOperation == .saveAsOperation {
                self.model?.showSaved()
            }
            completionHandler(error)
        }
    }

    override func canClose(withDelegate delegate: Any, shouldClose: Selector?, contextInfo: UnsafeMutableRawPointer?) {
        finishWriting()
        super.canClose(withDelegate: delegate, shouldClose: shouldClose, contextInfo: contextInfo)
    }

    /// Whoever asked for the save is waiting for `document(_:didSave:contextInfo:)`, even if it was cancelled.
    private func reportCancelled(to delegate: Any?, _ selector: Selector?, _ contextInfo: UnsafeMutableRawPointer?) {
        guard let selector, let target = delegate as? NSObject, target.responds(to: selector) else { return }
        typealias Reply = @convention(c) (NSObject, Selector, NSDocument, Bool, UnsafeMutableRawPointer?) -> Void
        unsafeBitCast(target.method(for: selector), to: Reply.self)(target, selector, self, false, contextInfo)
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        guard pdf.allowsPrinting,
              let operation = pdf.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw NSError(domain: "NanoPDF", code: 1, userInfo: [NSLocalizedDescriptionKey: "This PDF doesn’t allow printing."])
        }
        return operation
    }

    override func close() {
        model?.saveReadingPosition()
        windowControllers.forEach { ($0 as? ReaderWindowController)?.infoWindow?.close() }
        super.close()
        (NSApp.delegate as? AppDelegate)?.documentClosed()
    }
}

enum PDFWriter {
    static func data(for pdf: PDFDocument, removingRotation rotation: Int) throws -> Data {
        guard let data = pdf.dataRepresentation() else { throw failure }
        guard rotation % 360 != 0 else { return repaired(data) }
        guard let copy = PDFDocument(data: data) else { throw failure }
        for index in 0..<copy.pageCount { copy.page(at: index)?.rotation -= rotation }
        guard let restored = copy.dataRepresentation() else { throw failure }
        return repaired(restored)
    }

    /// After text is typed into a form, PDFKit embeds a font without its required /Length. Many apps cope,
    /// but the file is malformed, so fill it in. Anything unexpected leaves the data exactly as it was.
    static func repaired(_ data: Data) -> Data {
        var inserts: [(at: Int, text: Data)] = []
        var from = data.startIndex
        while let dictionary = data.range(of: Data("<< /Length1 ".utf8), in: from..<data.endIndex) {
            from = dictionary.upperBound
            let head = data[from..<min(from + 40, data.endIndex)]
            guard let start = head.range(of: Data("stream\n".utf8)),
                  String(decoding: head[..<start.lowerBound], as: UTF8.self).wholeMatch(of: #/\d+ >>\s*/#) != nil,
                  let end = data.range(of: Data("\nendstream\nendobj".utf8), in: start.upperBound..<data.endIndex) else { continue }
            inserts.append((dictionary.lowerBound + 3, Data("/Length \(end.lowerBound - start.upperBound) ".utf8)))
            from = end.upperBound
        }
        guard !inserts.isEmpty, let fixed = inserting(inserts, into: data),
              let before = PDFDocument(data: data), let after = PDFDocument(data: fixed),
              before.isLocked == after.isLocked, before.pageCount == after.pageCount else { return data }
        return fixed
    }

    /// Adds text to a PDF and moves the offsets in its object table to match.
    private static func inserting(_ inserts: [(at: Int, text: Data)], into data: Data) -> Data? {
        guard let marker = data.range(of: Data("startxref\n".utf8), options: .backwards),
              let table = Int(String(decoding: data[marker.upperBound...].prefix { $0 != 10 }, as: UTF8.self)),
              table < marker.lowerBound, data[table...].starts(with: Data("xref\n".utf8)),
              let trailer = data.range(of: Data("trailer".utf8), in: table..<marker.lowerBound),
              data.range(of: Data("/Prev".utf8), in: trailer.upperBound..<marker.lowerBound) == nil,
              data.range(of: Data("/XRefStm".utf8), in: trailer.upperBound..<marker.lowerBound) == nil,
              inserts.allSatisfy({ $0.at < table }) else { return nil }
        func moved(_ offset: Int) -> Int { inserts.reduce(offset) { $1.at < offset ? $0 + $1.text.count : $0 } }

        var result = Data()
        var position = 0
        for insert in inserts {
            result += data[position..<insert.at] + insert.text
            position = insert.at
        }
        result += data[position..<table]
        for line in String(decoding: data[table..<trailer.lowerBound], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false) {
            let isLast = line.endIndex == line.base.endIndex
            if let entry = line.wholeMatch(of: #/(\d{10})( \d{5} n.*)/#), let offset = Int(entry.1) {
                let digits = String(moved(offset))
                result += Data((String(repeating: "0", count: max(0, 10 - digits.count)) + digits + entry.2).utf8)
            } else {
                result += Data(line.utf8)
            }
            if !isLast { result.append(10) }
        }
        result += data[trailer.lowerBound..<marker.upperBound] + Data("\(moved(table))\n%%EOF\n".utf8)
        return result
    }

    private static var failure: NSError { NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError) }
}

enum Signature {
    /// Whether someone has signed this PDF. An empty signature box doesn't count.
    static func isPresent(in pdf: PDFDocument) -> Bool {
        guard let catalog = pdf.documentRef?.catalog else { return false }
        var permissions: CGPDFDictionaryRef?, form: CGPDFDictionaryRef?, fields: CGPDFArrayRef?
        // Certified documents are listed here.
        if CGPDFDictionaryGetDictionary(catalog, "Perms", &permissions) { return true }
        guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return false }
        return isSigned(fields, depth: 0)
    }

    private static func isSigned(_ fields: CGPDFArrayRef, depth: Int) -> Bool {
        guard depth < 12 else { return false }
        for index in 0..<CGPDFArrayGetCount(fields) {
            var field: CGPDFDictionaryRef?, value: CGPDFDictionaryRef?, range: CGPDFArrayRef?, children: CGPDFArrayRef?
            guard CGPDFArrayGetDictionary(fields, index, &field), let field else { continue }
            if CGPDFDictionaryGetDictionary(field, "V", &value), let value, CGPDFDictionaryGetArray(value, "ByteRange", &range) { return true }
            if CGPDFDictionaryGetArray(field, "Kids", &children), let children, isSigned(children, depth: depth + 1) { return true }
        }
        return false
    }
}
