import AppKit
import PDFKit

struct Ink: Identifiable, Equatable {
    let name: String
    /// Pale, for highlighting behind text.
    let fill: NSColor
    /// Stronger, so thin lines stay visible.
    let line: NSColor
    var id: String { name }

    static let all = [
        Ink(name: "Yellow", fill: rgb(0xFFE27A), line: rgb(0xD99A00)),
        Ink(name: "Green", fill: rgb(0xBDE8A4), line: rgb(0x3F9A3A)),
        Ink(name: "Blue", fill: rgb(0xB2DAF7), line: rgb(0x2F7FD0)),
        Ink(name: "Pink", fill: rgb(0xF9C0D5), line: rgb(0xD6427E)),
    ]

    static func matching(_ color: NSColor) -> Ink? {
        all.first { near($0.fill, color) || near($0.line, color) }
    }

    private static func near(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent)
            + abs(a.blueComponent - b.blueComponent) < 0.06
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// An annotation on a page, whether made here or in another app.
struct Mark: Equatable {
    enum Kind: String, CaseIterable {
        case highlight = "Highlight", underline = "Underline", strikethrough = "StrikeOut"

        var subtype: PDFAnnotationSubtype {
            switch self {
            case .highlight: .highlight
            case .underline: .underline
            case .strikethrough: .strikeOut
            }
        }

        var title: String { self == .strikethrough ? "Strikethrough" : rawValue }

        var symbol: String {
            switch self {
            case .highlight: "highlighter"
            case .underline: "underline"
            case .strikethrough: "strikethrough"
            }
        }

        func color(_ ink: Ink) -> NSColor { self == .highlight ? ink.fill : ink.line }
    }

    let page: PDFPage
    let annotation: PDFAnnotation

    /// Nil for kinds we list but don't make, such as sticky notes from other apps.
    var kind: Kind? { annotation.type.flatMap(Kind.init) }
    /// A note placed on the page rather than on text.
    var isSticky: Bool { annotation.type == "Text" }
    var comment: String { annotation.contents?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    static func == (a: Mark, b: Mark) -> Bool { a.annotation === b.annotation }

    private static let listed: Set<String> = ["Highlight", "Underline", "StrikeOut", "Squiggly", "Text", "FreeText"]

    static func all(on page: PDFPage) -> [Mark] {
        page.annotations.filter { listed.contains($0.type ?? "") }.map { Mark(page: page, annotation: $0) }
            .sorted { $0.annotation.bounds.maxY > $1.annotation.bounds.maxY }
    }

    /// The boxes around each marked line, in page coordinates.
    var boxes: [CGRect] {
        let bounds = annotation.bounds
        guard let quads = annotation.quadrilateralPoints, quads.count >= 4 else { return [bounds] }
        return stride(from: 0, to: quads.count - 3, by: 4).map { start in
            let corners = quads[start..<start + 4].map(\.pointValue)
            let xs = corners.map(\.x), ys = corners.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .offsetBy(dx: bounds.minX, dy: bounds.minY)
        }
    }

    /// The text under the mark.
    var quote: String {
        guard kind != nil || annotation.type == "Squiggly" else { return "" }
        // Shrink each box so it doesn't pick up the lines above and below.
        return boxes.compactMap { page.selection(for: $0.insetBy(dx: 0.5, dy: $0.height * 0.3))?.string }
            .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Where the small "has a comment" badge goes.
    static func badge(for annotation: PDFAnnotation) -> CGRect? {
        guard let type = annotation.type, Kind(rawValue: type) != nil || type == "Squiggly",
              let text = annotation.contents, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let bounds = annotation.bounds
        return CGRect(x: bounds.maxX + 2, y: bounds.maxY - 9, width: 11, height: 9)
    }

    static func at(_ point: CGPoint, on page: PDFPage) -> Mark? {
        page.annotations.last { annotation in
            guard let type = annotation.type else { return false }
            if type == "Text" { return annotation.bounds.insetBy(dx: -2, dy: -2).contains(point) }
            guard Kind(rawValue: type) != nil || type == "Squiggly" else { return false }
            if let badge = badge(for: annotation), badge.insetBy(dx: -2, dy: -2).contains(point) { return true }
            return Mark(page: page, annotation: annotation).boxes.contains { $0.contains(point) }
        }.map { Mark(page: page, annotation: $0) }
    }

    /// One annotation per page, with a separate box for each line of text.
    static func make(_ kind: Kind, over selection: PDFSelection, ink: Ink) -> [Mark] {
        let lines = selection.selectionsByLine()
        return selection.pages.compactMap { page in
            let boxes = lines.filter { $0.pages.contains(page) }.map { $0.bounds(for: page) }
                .filter { $0.width > 0.5 && $0.height > 0.5 }
            guard let first = boxes.first else { return nil }
            let bounds = boxes.dropFirst().reduce(first) { $0.union($1) }
            let annotation = PDFAnnotation(bounds: bounds, forType: kind.subtype, withProperties: nil)
            annotation.color = kind.color(ink)
            annotation.modificationDate = Date()
            // PDFKit fills in the Mac user's full name. Don't put it in files people may share.
            annotation.userName = nil
            annotation.quadrilateralPoints = boxes.flatMap { box in
                [CGPoint(x: box.minX, y: box.maxY), CGPoint(x: box.maxX, y: box.maxY),
                 CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY)]
                    .map { NSValue(point: CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
            }
            return Mark(page: page, annotation: annotation)
        }
    }

    static let stickySize = CGSize(width: 22, height: 22)

    static func sticky(at point: CGPoint, on page: PDFPage) -> Mark {
        let annotation = PDFAnnotation(bounds: stickyBounds(around: point, on: page), forType: .text, withProperties: nil)
        annotation.iconType = .comment
        annotation.color = Ink.all[0].fill
        annotation.modificationDate = Date()
        annotation.userName = nil
        return Mark(page: page, annotation: annotation)
    }

    /// Centers a note on a point, but keeps it on the page.
    static func stickyBounds(around point: CGPoint, on page: PDFPage) -> CGRect {
        let box = page.bounds(for: .cropBox)
        return CGRect(x: max(box.minX, min(box.maxX - stickySize.width, point.x - stickySize.width / 2)),
                      y: max(box.minY, min(box.maxY - stickySize.height, point.y - stickySize.height / 2)),
                      width: stickySize.width, height: stickySize.height)
    }

    /// A copy in another style or color. Replacing is safer than editing in place, because
    /// annotations from other apps carry their own saved picture that would no longer match.
    func restyled(as kind: Kind, color: NSColor) -> Mark {
        let copy = PDFAnnotation(bounds: annotation.bounds, forType: kind.subtype, withProperties: nil)
        copy.color = color
        copy.contents = annotation.contents
        copy.userName = annotation.userName
        copy.modificationDate = Date()
        copy.quadrilateralPoints = annotation.quadrilateralPoints
        return Mark(page: page, annotation: copy)
    }
}

/// A row in the Notes list.
struct Note: Identifiable {
    let mark: Mark
    let page: Int
    let quote: String
    let comment: String
    var id: ObjectIdentifier { ObjectIdentifier(mark.annotation) }

    init(mark: Mark, page: Int) {
        self.mark = mark
        self.page = page
        quote = mark.quote
        comment = mark.comment
    }

    /// Markdown, ready to paste into a notes app.
    static func text(for notes: [Note], title: String) -> String {
        var lines = ["# \(title)"]
        var page: Int?
        for note in notes {
            if note.page != page {
                lines += ["", "## Page \(note.page + 1)"]
                page = note.page
            }
            lines.append("")
            if !note.quote.isEmpty { lines.append(note.mark.kind == .strikethrough ? "> ~~\(note.quote)~~" : "> \(note.quote)") }
            if !note.comment.isEmpty {
                if !note.quote.isEmpty { lines.append("") }
                lines.append(note.comment)
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
