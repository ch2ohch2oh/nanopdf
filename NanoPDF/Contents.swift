import PDFKit

/// One line of the PDF's table of contents.
struct Chapter: Identifiable {
    let id: Int
    let title: String
    let depth: Int
    let page: Int
    /// Where on the page the section starts, if the PDF says.
    let top: CGFloat?
    let parent: Int?
    var hasChildren = false

    static func list(from pdf: PDFDocument) -> [Chapter] {
        var chapters: [Chapter] = []
        func visit(_ node: PDFOutline, depth: Int, parent: Int?) {
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { continue }
                var next = parent
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                let title = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if let destination, let page = destination.page, !title.isEmpty {
                    let y = destination.point.y
                    let known = y != CGFloat(kPDFDestinationUnspecifiedValue) && y.isFinite
                    next = chapters.count
                    if let parent { chapters[parent].hasChildren = true }
                    chapters.append(Chapter(id: chapters.count, title: title, depth: depth, page: pdf.index(for: page),
                                            top: known ? y : nil, parent: parent))
                }
                visit(child, depth: next == parent ? depth : depth + 1, parent: next)
            }
        }
        if let root = pdf.outlineRoot { visit(root, depth: 0, parent: nil) }
        return chapters
    }
}
