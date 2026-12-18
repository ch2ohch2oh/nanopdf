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
        let place: ReadingStore.Place?
        var id: URL { url }
        var status: String {
            guard let place else { return "Not started" }
            return "Page \(place.page + 1) of \(place.pageCount)"
        }
    }

    private(set) var books: [Book] = []

    func reload() {
        books = NSDocumentController.shared.recentDocumentURLs
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .prefix(6)
            .map { Book(url: $0, place: ReadingStore.shared.place(for: $0)) }
    }
}

struct StartView: View {
    let shelf: Shelf
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(shelf.books.isEmpty ? "Open a PDF" : "Recent").font(.system(size: 20, weight: .semibold))
                Spacer()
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
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 26), count: 3), spacing: 24) {
                    ForEach(shelf.books) { BookCell(book: $0) }
                }
            }
            Text("Or drop a PDF anywhere in this window").font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.top, 26)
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
    @State private var cover: NSImage?
    @State private var hovering = false

    var body: some View {
        Button { Opener.open(book.url) } label: {
            VStack(alignment: .leading, spacing: 2) {
                ZStack {
                    Color.white
                    if let cover {
                        Image(nsImage: cover).resizable().scaledToFill()
                    } else {
                        Image(systemName: "doc.text").font(.system(size: 26)).foregroundStyle(.gray)
                    }
                }
                .frame(width: 169, height: 219)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .shadow(color: .black.opacity(hovering ? 0.26 : 0.16), radius: hovering ? 9 : 4, y: hovering ? 5 : 2)
                .offset(y: hovering ? -2 : 0)
                .padding(.bottom, 9)
                Text(book.url.deletingPathExtension().lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(book.status).font(.callout).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
        .help(book.url.path)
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
