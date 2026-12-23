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
        window.backgroundColor = Theme.canvas
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.contentView = NSHostingView(rootView: StartView(shelf: shelf))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func present() {
        shelf.reload()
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(shelf.books.isEmpty ? "Open a PDF" : "Recent").font(.system(size: 20, weight: .semibold))
                Spacer()
                if !shelf.books.isEmpty {
                    Picker("View", selection: $list) {
                        Image(systemName: "square.grid.2x2").accessibilityLabel("Grid").tag(false)
                        Image(systemName: "list.bullet").accessibilityLabel("List").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 76)
                    .help("Show as grid or list")
                }
                Button("Open file") { Opener.choose() }.controlSize(.large).keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 20)
            if shelf.books.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.system(size: 30)).foregroundStyle(.secondary)
                    Text("Files you open will show up here").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24),
                                                 count: list ? 1 : 3), spacing: list ? 2 : 20) {
                            ForEach(shelf.books) { book in
                                BookCell(book: book, list: list) {
                                    shelf.togglePin(book)
                                    if !book.pinned, let first = shelf.books.first { scroll.scrollTo(first.id, anchor: .top) }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .frame(height: 474)
                    .padding(.horizontal, -8)
                }
            }
            Text("Or drop a PDF anywhere in this window").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.top, 16)
        }
        .padding(.horizontal, 40).padding(.top, 56).padding(.bottom, 24)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .ignoresSafeArea()
        .background(Color(nsColor: Theme.canvas).ignoresSafeArea())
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

    private var pinTitle: String { book.pinned ? "Unpin" : "Pin to top" }

    var body: some View {
        Button { Opener.open(book.url) } label: {
            let layout = list ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 8))
            layout {
                Group {
                    if let cover {
                        Image(nsImage: cover).resizable().scaledToFit()
                            .background(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .shadow(color: .black.opacity(0.16), radius: list ? 2 : 4, y: 2)
                    } else {
                        Image(systemName: "doc.text").font(.system(size: 24)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: list ? 36 : 168, height: list ? 43 : 176)
                .offset(y: hovering && !list ? -2 : 0)
                .animation(.easeOut(duration: 0.15), value: hovering)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(list ? book.status + "  ·  " + book.url.deletingLastPathComponent().path : book.status)
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 28)
            }
            .padding(list ? 6 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 7).fill(list && hovering ? Theme.hover : .clear))
        .help(book.url.path)
        .overlay(alignment: list ? .trailing : .bottomTrailing) {
            Button(action: togglePin) {
                Image(systemName: book.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(book.pinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(FlatButtonStyle(width: 26))
            .accessibilityLabel(pinTitle + " " + book.name)
            .help(pinTitle)
        }
        .onHover { hovering = $0 }
        .contextMenu { Button(pinTitle, action: togglePin) }
        .task(id: book.url) {
            let url = book.url
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let pdf = PDFDocument(url: url), !pdf.isLocked, let page = pdf.page(at: 0) else { return nil }
                return page.thumbnail(of: CGSize(width: 338, height: 438), for: .cropBox).tiffRepresentation
            }.value
            cover = data.flatMap(NSImage.init(data:))
        }
    }
}
