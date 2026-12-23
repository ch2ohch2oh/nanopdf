import PDFKit
import SwiftUI

@MainActor
final class StartWindowController: NSWindowController {
    private let shelf = Shelf()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
                              styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "NanoPDF"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: StartView(shelf: shelf))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        shelf.reload()
        // Settle the height, which depends on the files, before centering.
        window?.layoutIfNeeded()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

@MainActor
@Observable
final class Shelf {
    struct Book: Identifiable {
        let url: URL
        let place: ReadingStore.Place
        var id: URL { url }
        var pinned: Bool { place.pinnedAt != nil }
        var name: String { url.deletingPathExtension().lastPathComponent }
        var status: String { "Page \(place.page + 1) of \(place.pageCount)" }
        /// How far through the file the reader is. Nil for one-page files, where it means nothing.
        var progress: Double? { place.pageCount > 1 ? min(1, Double(place.page + 1) / Double(place.pageCount)) : nil }
        var folder: String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }
        var opened: String { Self.describe(place.date) }

        /// "Today", "Yesterday", "3 Dec", or "3 Dec 2025" for an earlier year.
        static func describe(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
            if calendar.isDate(date, inSameDayAs: now) { return "Today" }
            if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
                return "Yesterday"
            }
            let sameYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
        }
    }

    private(set) var books: [Book] = []
    private let store: ReadingStore

    init(store: ReadingStore = .shared) { self.store = store }

    func togglePin(_ book: Book) {
        store.togglePin(for: book.url)
        reload()
    }

    func reload() {
        books = store.recent().map { Book(url: $0.url, place: $0.place) }
    }
}

struct StartView: View {
    let shelf: Shelf
    @AppStorage("recentListView") private var list = false
    @State private var targeted = false
    @State private var contentHeight: CGFloat = 0
    /// Two rows of covers with the top of a third showing, or about eight rows of the list, before it scrolls.
    private static let maxListHeight: CGFloat = 440

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(shelf.books.isEmpty ? "Open a PDF" : "Recent").font(.system(size: 17, weight: .semibold))
                Spacer()
                if !shelf.books.isEmpty {
                    Picker("View", selection: $list) {
                        Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(false)
                        Image(systemName: "list.bullet").accessibilityLabel("List").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 76)
                    .help("Show as grid or list")
                }
                Button("Open…") { Opener.choose() }.keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 20)
            if shelf.books.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("Files you open will show up here").foregroundStyle(.secondary)
                    Text("Or drop a PDF anywhere in this window").font(.callout).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: list ? 1 : 5),
                                  alignment: .leading, spacing: list ? 2 : 22) {
                            // Pinned files come first and carry a pin, so they need no heading of their own.
                            ForEach(shelf.books) { book in
                                BookCell(book: book, list: list) {
                                    shelf.togglePin(book)
                                    if !book.pinned, let first = shelf.books.first { scroll.scrollTo(first.id, anchor: .top) }
                                }
                            }
                        }
                        .padding(8)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                    }
                    // As tall as the files need, so a short list doesn't leave the window half empty.
                    .frame(height: min(contentHeight, Self.maxListHeight))
                    .scrollBounceBehavior(.basedOnSize)
                    .padding(.horizontal, -8)
                }
            }
        }
        .padding(.horizontal, 40).padding(.top, 56).padding(.bottom, shelf.books.isEmpty ? 24 : 28)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea()
        .background(Color(nsColor: Theme.chrome).ignoresSafeArea())
        .overlay { if targeted { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3).ignoresSafeArea() } }
        .onDrop(of: [.fileURL], isTargeted: $targeted, perform: PDFDrop.open)
    }
}

private struct BookCell: View {
    let book: Shelf.Book
    let list: Bool
    let togglePin: () -> Void
    @State private var cover: NSImage?
    @State private var hovering = false
    @State private var hoveringPin = false

    private var pinTitle: String { book.pinned ? "Unpin" : "Pin to top" }

    var body: some View {
        Button { Opener.open(book.url) } label: {
            Group { if list { row } else { tile } }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 7).fill(list && hovering ? Theme.hover : .clear))
        .help(book.url.path)
        // The badge sits on the cover's corner but outside the button, so clicking it pins rather than opens.
        .overlayPreferenceValue(CoverBounds.self) { anchor in
            GeometryReader { space in
                if let anchor {
                    let cover = space[anchor]
                    pinBadge.position(x: cover.maxX - (list ? 1 : 3), y: cover.minY + (list ? 1 : 3))
                }
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button(pinTitle, action: togglePin)
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([book.url]) }
        }
        .task(id: book.url) {
            let url = book.url
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let pdf = PDFDocument(url: url), !pdf.isLocked, let page = pdf.page(at: 0) else { return nil }
                return page.thumbnail(of: CGSize(width: 340, height: 352), for: .cropBox).tiffRepresentation
            }.value
            cover = data.flatMap(NSImage.init(data:))
        }
    }

    /// Covers keep their shape and stand on one line, with the title lined up under their left edge.
    private var tile: some View {
        VStack(alignment: .leading, spacing: 8) {
            picture(radius: 4)
                .shadow(color: .black.opacity(hovering ? 0.22 : 0.14), radius: hovering ? 7 : 4, y: hovering ? 4 : 2)
                .offset(y: hovering ? -2 : 0)
                .anchorPreference(key: CoverBounds.self, value: .bounds) { $0 }
                .animation(.easeOut(duration: 0.15), value: hovering)
                .frame(maxWidth: .infinity, minHeight: 124, maxHeight: 124, alignment: .bottomLeading)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.name).fontWeight(.medium).lineLimit(2)
                // One line either way, so nothing moves on hover.
                Text(hovering && book.progress != nil ? "\(book.place.page + 1) of \(book.place.pageCount)" : book.opened)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
        }
    }

    private var row: some View {
        HStack(spacing: 12) {
            picture(radius: 2).frame(width: 30, height: 38).shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
                .anchorPreference(key: CoverBounds.self, value: .bounds) { $0 }
            VStack(alignment: .leading, spacing: 2) {
                Text(book.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(book.progress == nil ? book.folder : book.folder + "  ·  " + book.status)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(book.opened).font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
        }
        .padding(.vertical, 6).padding(.horizontal, 6)
    }

    /// A small round badge on the cover's corner. Always there on pinned files, and on the others while hovering.
    private var pinBadge: some View {
        let size: CGFloat = list ? 16 : 22
        let symbol = book.pinned ? (hoveringPin ? "pin.slash.fill" : "pin.fill") : "pin"
        return Button(action: togglePin) {
            Image(systemName: symbol)
                .font(.system(size: list ? 7.5 : 10, weight: .semibold))
                .foregroundStyle(book.pinned ? Color.primary.opacity(0.75) : Color.secondary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color(nsColor: Theme.card)))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                .scaleEffect(hoveringPin ? 1.1 : 1)
                .contentShape(Circle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .onHover { hoveringPin = $0 }
        .animation(.easeOut(duration: 0.12), value: hoveringPin)
        .opacity(book.pinned ? 1 : hovering ? 0.9 : 0)
        .allowsHitTesting(book.pinned || hovering)
        .accessibilityLabel(pinTitle + " " + book.name)
        .help(pinTitle)
    }

    /// The first page, with a thin line along its foot showing how far the reader got.
    private func picture(radius: CGFloat) -> some View {
        Group {
            if let cover {
                Image(nsImage: cover).resizable().scaledToFit()
            } else {
                Image(systemName: "doc.text").font(.system(size: list ? 14 : 24)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .aspectRatio(8.5 / 11, contentMode: .fit)
            }
        }
        .background(Color(nsColor: cover == nil ? Theme.card : .white))
        .overlay(alignment: .bottomLeading) {
            if let progress = book.progress, !list {
                GeometryReader { box in
                    Rectangle().fill(Color.accentColor).frame(width: max(3, box.size.width * progress))
                }
                .frame(height: 3)
                .background(Color.black.opacity(0.1))
                .accessibilityHidden(true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
    }
}

/// Where the cover is drawn, so the pin badge can sit on its corner.
private struct CoverBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
