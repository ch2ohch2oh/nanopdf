import AppKit
import PDFKit

/// What the PDF says about itself, for the popup. Anything it doesn't say is left out.
@MainActor
struct PDFInfo {
    let title: String
    let lines: [String]
    let url: URL?

    init(_ model: ReaderModel) {
        let pdf = model.pdf
        let url = model.document?.fileURL
        self.url = url

        func text(_ key: PDFDocumentAttribute) -> String? {
            guard let value = pdf.documentAttributes?[key] as? String else { return nil }
            let words = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return words.isEmpty ? nil : words.count > 120 ? words.prefix(120) + "…" : words
        }
        func date(_ key: PDFDocumentAttribute) -> String? {
            (pdf.documentAttributes?[key] as? Date)?.formatted(date: .long, time: .omitted)
        }
        let bytes = url.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
        let limits = [
            Signature.isPresent(in: pdf) ? "digitally signed" : nil,
            model.canAnnotate ? nil : "can’t be annotated",
            pdf.allowsPrinting ? nil : "can’t be printed",
        ].compactMap { $0 }.joined(separator: ", ")

        title = text(.titleAttribute) ?? model.fileName
        let found: [(String, String?)] = [
            ("Author", text(.authorAttribute)),
            ("Subject", text(.subjectAttribute)),
            ("Pages", [String(pdf.pageCount), Self.pageSize(model)].compactMap { $0 }.joined(separator: ", ")),
            ("Size", bytes.map { Int64($0).formatted(.byteCount(style: .file)) }),
            ("Created", date(.creationDateAttribute)),
            ("Modified", date(.modificationDateAttribute)),
            ("Made with", text(.creatorAttribute)),
            ("Protection", limits.isEmpty ? nil : limits.prefix(1).uppercased() + limits.dropFirst()),
            ("Location", url.map { ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }),
        ]
        lines = found.compactMap { name, value in value.map { "\(name): \($0)" } }
    }

    /// The size of the first page, such as "8.5 × 11 in".
    private static func pageSize(_ model: ReaderModel) -> String? {
        guard let page = model.pdf.page(at: 0) else { return nil }
        let box = page.bounds(for: .cropBox)
        let isTurned = (page.rotation - model.rotation) % 180 != 0
        let metric = Locale.current.measurementSystem != .us
        let sides = (isTurned ? [box.height, box.width] : [box.width, box.height]).map { points in
            Double(points / 72 * (metric ? 25.4 : 1)).formatted(.number.precision(.fractionLength(0...(metric ? 0 : 1))))
        }
        return "\(sides[0]) × \(sides[1]) \(metric ? "mm" : "in")"
    }

    func show(in window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = title
        // Alerts center their own text on some versions of macOS, which makes a list hard to read.
        let list = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n"))
        list.frame.size = list.sizeThatFits(NSSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        list.frame.size.width = 280
        alert.accessoryView = list
        alert.addButton(withTitle: "OK")
        if url != nil { alert.addButton(withTitle: "Show in Finder") }
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertSecondButtonReturn, let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}
