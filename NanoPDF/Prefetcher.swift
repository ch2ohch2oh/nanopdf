import AppKit
import PDFKit

/// Decodes the pages on screen and just ahead of the reader in the background, so they appear sooner.
///
/// Scanned books often store each page as large JPEG 2000 and JBIG2 images, which take Core Graphics
/// about a fifth of a second a page to decode. PDFKit decodes one page at a time. Core Graphics keeps
/// what it decoded for later draws at the same scale, so drawing a page here first lets PDFKit show
/// it at once, and the work spreads over several cores. Pages on screen count too: PDFKit may still
/// be busy with one of them when the next comes in.
@MainActor
final class Prefetcher {
    /// How many pages ahead to decode, all at once.
    static let depth = 3
    /// Above this many pixels a page isn't worth a temporary bitmap (32 MiB).
    static let largestBitmap: CGFloat = 8_388_608

    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "NanoPDF.prefetch"
        queue.maxConcurrentOperationCount = depth
        queue.qualityOfService = .utility
        return queue
    }()
    private var lookahead = PageLookahead(depth: depth)
    private var drawing: (document: ObjectIdentifier, scale: CGFloat, box: PDFDisplayBox)?
    private var pending: [Int: Operation] = [:]
    /// Pages already decoded at this scale, most recent last.
    private var decoded: [Int] = []

    /// Drops all queued work, for a new document or zoom.
    func reset() {
        queue.cancelAllOperations()
        pending = [:]
        decoded = []
        drawing = nil
    }

    func update(_ document: PDFDocument, visible: ClosedRange<Int>, scale: CGFloat, box: PDFDisplayBox) {
        let now = (ObjectIdentifier(document), scale, box)
        if drawing.map({ $0 != now }) ?? true {
            reset()
            drawing = now
        }
        let targets = Array(visible) + lookahead.targets(visible: visible, count: document.pageCount)
        // Pages the reader turned away from. One already being decoded finishes anyway.
        for (index, operation) in pending where !targets.contains(index) {
            operation.cancel()
            pending[index] = nil
        }
        for index in targets where pending[index] == nil && !decoded.contains(index) {
            guard let page = document.page(at: index) else { continue }
            let size = page.bounds(for: box).size
            let width = ceil(size.width * scale), height = ceil(size.height * scale)
            guard width > 0, height > 0, width * height <= Self.largestBitmap else { continue }
            let operation = BlockOperation {
                autoreleasepool {
                    guard let context = CGContext(data: nil, width: Int(width), height: Int(height),
                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                    context.scaleBy(x: scale, y: scale)
                    page.draw(with: box, to: context)
                }
            }
            operation.completionBlock = { [weak self, weak operation] in
                DispatchQueue.main.async { self?.finished(index, operation) }
            }
            pending[index] = operation
            queue.addOperation(operation)
        }
    }

    private func finished(_ index: Int, _ operation: Operation?) {
        guard let operation, pending[index] === operation else { return }
        pending[index] = nil
        guard !operation.isCancelled else { return }
        decoded.append(index)
        // Core Graphics only keeps the last several pages, so older ones may need decoding again.
        if decoded.count > 2 * Self.depth { decoded.removeFirst() }
    }
}

/// Which pages to decode next: those just past the visible ones, in the direction of reading.
struct PageLookahead {
    let depth: Int
    private var previous: ClosedRange<Int>?
    private var direction = 1

    init(depth: Int) { self.depth = depth }

    mutating func targets(visible: ClosedRange<Int>, count: Int) -> [Int] {
        if let previous {
            if visible.lowerBound < previous.lowerBound { direction = -1 }
            else if visible.upperBound > previous.upperBound { direction = 1 }
        }
        previous = visible
        let edge = direction > 0 ? visible.upperBound : visible.lowerBound
        return (1...depth).map { edge + direction * $0 }.filter { (0..<count).contains($0) }
    }
}
