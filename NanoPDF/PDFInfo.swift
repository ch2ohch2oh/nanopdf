import PDFKit
import SwiftUI

/// What the PDF says about itself, for the popup. Anything it doesn't say is left out.
@MainActor
struct PDFInfo {
    let title: String
    let rows: [(name: String, value: String)]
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
        ]
        rows = found.compactMap { name, value in value.map { (name, $0) } }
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
}

struct PDFInfoView: View {
    let info: PDFInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(info.title).font(.headline).lineLimit(3).textSelection(.enabled)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 6) {
                ForEach(info.rows, id: \.name) { row in
                    GridRow {
                        Text(row.name).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(row.value).textSelection(.enabled)
                    }
                }
                if let url = info.url {
                    GridRow {
                        Text("Location").foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            let folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
                            Text(folder).lineLimit(1).truncationMode(.middle).help(folder)
                            Button("Show in Finder", systemImage: "arrow.right.circle.fill") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary).help("Show in Finder")
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }

    /// A panel, so that menu commands still go to the PDF while it's in front.
    static func makeWindow() -> NSWindow {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = .fullScreenAuxiliary
        return panel
    }
}
