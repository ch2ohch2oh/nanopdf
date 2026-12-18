import PDFKit
import SwiftUI

struct SidePanel: View {
    @Bindable var model: ReaderModel

    var body: some View {
        VStack(spacing: 8) {
            Picker("Panel", selection: $model.panel) {
                Text("Contents").tag(ReaderModel.Panel.contents)
                Text("Pages").tag(ReaderModel.Panel.pages)
                Text("Notes").tag(ReaderModel.Panel.notes)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.top, 10)
            switch model.panel {
            case .contents: ChapterList(model: model)
            case .pages: PageList(model: model)
            case .notes: NoteList(model: model)
            }
        }
        .background(Color(nsColor: Theme.chrome))
    }
}

private struct ChapterList: View {
    let model: ReaderModel

    /// Rows whose parents are all expanded.
    private var rows: [Chapter] {
        var hidden: Set<Int> = []
        return model.chapters.filter { chapter in
            guard let parent = chapter.parent else { return true }
            if hidden.contains(parent) || model.collapsed.contains(parent) {
                hidden.insert(chapter.id)
                return false
            }
            return true
        }
    }

    /// The current section, or its nearest visible parent.
    private func current(in rows: [Chapter]) -> Int? {
        let visible = Set(rows.map(\.id))
        var id = model.chapterIndex
        while let now = id, !visible.contains(now) { id = model.chapters[now].parent }
        return id
    }

    var body: some View {
        if model.chapters.isEmpty {
            VStack(spacing: 10) {
                Text("This PDF has no table of contents.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Show pages") { model.panel = .pages }
            }
            .padding(16).frame(maxHeight: .infinity, alignment: .top)
        } else {
            let rows = rows, current = current(in: rows)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { chapter in
                            ChapterRow(model: model, chapter: chapter, isCurrent: chapter.id == current).id(chapter.id)
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
                .onChange(of: current, initial: true) { if let current { scroll.scrollTo(current) } }
            }
        }
    }
}

private struct ChapterRow: View {
    let model: ReaderModel
    let chapter: Chapter
    let isCurrent: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if model.chapters.contains(where: \.hasChildren) {
                Button {
                    if model.collapsed.remove(chapter.id) == nil { model.collapsed.insert(chapter.id) }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(model.collapsed.contains(chapter.id) ? 0 : 90)).frame(width: 12, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).opacity(chapter.hasChildren ? 1 : 0).disabled(!chapter.hasChildren)
                .accessibilityLabel(model.collapsed.contains(chapter.id) ? "Expand" : "Collapse")
            }
            Button { model.go(to: chapter) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(chapter.title).fontWeight(isCurrent ? .medium : .regular)
                        .foregroundStyle(chapter.depth == 0 || isCurrent ? .primary : .secondary)
                        .multilineTextAlignment(.leading).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(chapter.page + 1)").foregroundStyle(.secondary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 5).padding(.horizontal, 6).padding(.leading, CGFloat(min(chapter.depth, 4)) * 12)
        .background(RoundedRectangle(cornerRadius: 6).fill(isCurrent ? Theme.pressed : hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
    }
}

private struct PageList: View {
    let model: ReaderModel

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(0..<model.pageCount, id: \.self) { index in
                        Thumbnail(model: model, index: index).id(index)
                    }
                }
                .padding(.vertical, 6)
            }
            .onChange(of: model.pageIndex) { scroll.scrollTo(model.pageIndex) }
            .onAppear { scroll.scrollTo(model.pageIndex, anchor: .center) }
        }
    }
}

private struct Thumbnail: View {
    let model: ReaderModel
    let index: Int
    @State private var image: NSImage?

    private struct Version: Equatable { var edits: Int, rotation: Int }
    private var isCurrent: Bool { model.pageIndex == index }
    private var isNight: Bool { Night.shared.isOn }

    var body: some View {
        Button { model.go(toPage: index) } label: {
            VStack(spacing: 5) {
                picture
                    .overlay(RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isCurrent ? 2.5 : 0.5)
                        .padding(isCurrent ? -2.5 : 0))
                Text("\(index + 1)").monospacedDigit().fontWeight(isCurrent ? .medium : .regular)
                    .foregroundStyle(isCurrent ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Page \(index + 1)")
        .task(id: Version(edits: model.pageVersions[index, default: 0], rotation: model.rotation)) {
            await Task.yield()
            guard !Task.isCancelled, let page = model.pdf.page(at: index) else { return }
            let size = size
            image = page.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .cropBox)
        }
    }

    @ViewBuilder private var picture: some View {
        let base = ZStack {
            Color.white
            if let image { Image(nsImage: image).resizable() }
        }
        .frame(width: size.width, height: size.height)
        if isNight { base.colorInvert().hueRotation(.degrees(180)).brightness(0.1) } else { base }
    }

    private var size: CGSize {
        let width = min(122, model.panelWidth - 44)
        guard let page = model.pdf.page(at: index) else { return CGSize(width: width, height: width * 1.3) }
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return CGSize(width: width, height: width * 1.3) }
        let ratio = page.rotation % 180 == 0 ? box.height / box.width : box.width / box.height
        return CGSize(width: width, height: min(width * ratio, width * 2))
    }
}

private struct NoteList: View {
    let model: ReaderModel

    var body: some View {
        let notes = model.notes
        Group {
            if notes.isEmpty {
                Text("Select text to highlight, underline or comment on it, or right-click anywhere to add a note. They’ll be listed here.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                VStack(spacing: 0) {
                    ScrollView {
                        LazyVStack(spacing: 2) { ForEach(notes) { NoteRow(model: model, note: $0) } }
                            .padding(.horizontal, 10).padding(.bottom, 10)
                    }
                    Divider()
                    Button("Copy all notes") { model.copyNotes() }.padding(10)
                }
            }
        }
        .onAppear { model.loadNotes() }
    }
}

private struct NoteRow: View {
    let model: ReaderModel
    let note: Note
    @State private var hovering = false

    private var isOpen: Bool { model.bubble?.mark == note.mark }

    var body: some View {
        Button { model.go(to: note) } label: {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: note.mark.annotation.color)).frame(width: 3)
                VStack(alignment: .leading, spacing: 4) {
                    if !note.quote.isEmpty {
                        Text(note.quote).lineLimit(3)
                            .underline(note.mark.kind == .underline).strikethrough(note.mark.kind == .strikethrough)
                            .foregroundStyle(note.comment.isEmpty ? .primary : .secondary)
                    }
                    if !note.comment.isEmpty { Text(note.comment).lineLimit(5) }
                    Text("Page \(note.page + 1)").font(.caption).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6).fill(isOpen ? Theme.pressed : hovering ? Theme.hover : .clear))
        .onHover { hovering = $0 }
    }
}
