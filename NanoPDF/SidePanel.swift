import PDFKit
import SwiftUI

struct SidePanel: View {
    @Bindable var model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            Picker("Panel", selection: $model.panel) {
                Text("Contents").tag(ReaderModel.Panel.contents)
                Text("Pages").tag(ReaderModel.Panel.pages)
                Text("Notes").tag(ReaderModel.Panel.notes)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.top, 10)
            // One stack around all tabs, so the keyboard stays when the tab changes.
            VStack(spacing: 0) {
                switch model.panel {
                case .contents: ChapterList(model: model, focused: focused)
                case .pages: PageList(model: model)
                case .notes: NoteList(model: model, focused: focused)
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .escape]) { press in
                switch press.key {
                case .upArrow: model.movePanel(by: -1)
                case .downArrow: model.movePanel(by: 1)
                case .leftArrow: model.expandPanel(false)
                case .rightArrow: model.expandPanel(true)
                case .return: model.choosePanelRow()
                default: model.focusPage()
                }
                return .handled
            }
            .onChange(of: model.panelWantsFocus, initial: true) {
                guard model.panelWantsFocus else { return }
                model.panelWantsFocus = false
                // The tab may only just have opened, and can't take the keyboard until it's in the window.
                DispatchQueue.main.async { focused = true }
            }
        }
        .background(Color(nsColor: Theme.chrome))
    }
}

/// The background of a row in the sidebar. The current one gets a ring while the arrow keys move it.
private struct RowBackground: View {
    let isCurrent: Bool
    let hovering: Bool
    let focused: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 6).fill(isCurrent ? Theme.pressed : hovering ? Theme.hover : .clear)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: isCurrent && focused ? 2 : 0))
    }
}

private struct EmptyPanel<Action: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder var action: Action

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center)
            action
        }
        .padding(.horizontal, 20).padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct ChapterList: View {
    let model: ReaderModel
    let focused: Bool

    var body: some View {
        if model.chapters.isEmpty {
            EmptyPanel(symbol: "list.bullet", text: "This PDF has no table of contents.") {
                Button("Show Pages") { model.panel = .pages }
            }
        } else {
            let rows = model.visibleChapters, current = model.currentChapter(in: rows)
            let nested = model.chapters.contains(where: \.hasChildren)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows) { chapter in
                            ChapterRow(model: model, chapter: chapter, isCurrent: chapter.id == current, nested: nested, focused: focused)
                                .id(chapter.id)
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
    /// Whether any chapter has sections, so all titles line up beside the arrows.
    let nested: Bool
    let focused: Bool
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if nested {
                Button {
                    if model.collapsed.remove(chapter.id) == nil { model.collapsed.insert(chapter.id) }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(model.collapsed.contains(chapter.id) ? 0 : 90)).frame(width: 12, height: 14)
                        .contentShape(Rectangle().inset(by: -6))
                }
                .buttonStyle(.plain).opacity(chapter.hasChildren ? 1 : 0).disabled(!chapter.hasChildren)
                .accessibilityLabel((model.collapsed.contains(chapter.id) ? "Expand " : "Collapse ") + chapter.title)
                .accessibilityHidden(!chapter.hasChildren)
            }
            Button { model.clickPanelRow { model.go(to: chapter) } } label: {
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
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }
        .padding(.vertical, 5).padding(.horizontal, 6).padding(.leading, CGFloat(min(chapter.depth, 4)) * 12)
        .background(RowBackground(isCurrent: isCurrent, hovering: hovering, focused: focused))
        .onHover { hovering = $0 }
    }
}

private struct PageList: View {
    let model: ReaderModel
    /// The whole list, and what's left of it beside a scroll bar that's always shown.
    @State private var fullWidth: CGFloat = 240
    @State private var openWidth: CGFloat = 240

    /// A little over half the sidebar, so a few pages always fit.
    private var thumbnailWidth: CGFloat { max(110, (fullWidth * 0.55).rounded()) }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(0..<model.pageCount, id: \.self) { index in
                        Thumbnail(model: model, index: index, width: thumbnailWidth).id(index)
                    }
                }
                .padding(.vertical, 6)
                .padding(.leading, max(0, fullWidth - openWidth))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { openWidth = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { fullWidth = $0 }
            // Pages above change height too, which would leave the list somewhere else entirely.
            .onChange(of: thumbnailWidth) { scroll.scrollTo(model.pageIndex, anchor: .center) }
            .onChange(of: model.pageIndex) { scroll.scrollTo(model.pageIndex) }
            .onAppear { scroll.scrollTo(model.pageIndex, anchor: .center) }
        }
    }
}

private struct Thumbnail: View {
    let model: ReaderModel
    let index: Int
    let width: CGFloat
    @State private var image: NSImage?

    private struct Version: Equatable { var edits: Int, rotation: Int, width: CGFloat }
    /// Drawn in steps, and scaled in between, so dragging the divider stays smooth.
    private var drawnWidth: CGFloat { (width / 64).rounded(.up) * 64 }
    private var isCurrent: Bool { model.pageIndex == index }
    private var isNight: Bool { Night.shared.isOn }

    var body: some View {
        Button { model.clickPanelRow { model.go(toPage: index) } } label: {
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
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .task(id: Version(edits: model.pageVersions[index, default: 0], rotation: model.rotation, width: drawnWidth)) {
            await Task.yield()
            guard !Task.isCancelled, let page = model.pdf.page(at: index) else { return }
            let scale = 2 * drawnWidth / width
            image = page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .cropBox)
        }
    }

    @ViewBuilder private var picture: some View {
        let base = ZStack {
            Color.white
            if let image { Image(nsImage: image).resizable() }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        if isNight { base.colorInvert().hueRotation(.degrees(180)).brightness(0.1) } else { base }
    }

    private var size: CGSize {
        guard let page = model.pdf.page(at: index) else { return CGSize(width: width, height: width * 1.3) }
        let box = page.bounds(for: .cropBox)
        guard box.width > 0, box.height > 0 else { return CGSize(width: width, height: width * 1.3) }
        let ratio = page.rotation % 180 == 0 ? box.height / box.width : box.width / box.height
        return CGSize(width: width, height: min(width * ratio, width * 2))
    }
}

private struct NoteList: View {
    let model: ReaderModel
    let focused: Bool

    var body: some View {
        let notes = model.notes
        Group {
            if notes.isEmpty {
                EmptyPanel(symbol: "highlighter", text: "Select text to highlight, underline or comment on it, or right-click anywhere to add a note. They’ll be listed here.") {}
            } else {
                let open = notes.first { $0.mark == model.bubble?.mark }?.id
                VStack(spacing: 0) {
                    ScrollViewReader { scroll in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
                                    let startsPage = index == 0 || notes[index - 1].page != note.page
                                    VStack(alignment: .leading, spacing: 2) {
                                        if startsPage {
                                            Text("Page \(note.page + 1)").font(.subheadline).fontWeight(.medium).foregroundStyle(.secondary)
                                                .padding(.leading, 8).padding(.top, index == 0 ? 2 : 12)
                                                .accessibilityAddTraits(.isHeader)
                                        }
                                        NoteRow(model: model, note: note, isCurrent: note.id == open || focused && note.id == model.pickedNote,
                                                focused: focused)
                                    }
                                }
                            }
                            .padding(.horizontal, 10).padding(.bottom, 10)
                        }
                        .onChange(of: open) { if let open { scroll.scrollTo(open) } }
                        .onChange(of: model.pickedNote) { if let note = model.pickedNote { scroll.scrollTo(note) } }
                    }
                    Divider()
                    Button("Copy All Notes") { model.copyNotes() }.padding(10)
                }
            }
        }
        .onAppear { model.loadNotes() }
    }
}

private struct NoteRow: View {
    let model: ReaderModel
    let note: Note
    let isCurrent: Bool
    let focused: Bool
    @State private var hovering = false

    /// The stronger shade of the color, since the pale one is hard to see on a light sidebar.
    private var tint: Color {
        let color = note.mark.annotation.color
        return Color(nsColor: Ink.matching(color)?.line ?? color)
    }

    var body: some View {
        Button { model.clickPanelRow { model.go(to: note) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: note.mark.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint).frame(width: 16)
                    .accessibilityLabel(note.mark.kind?.title ?? "Note")
                VStack(alignment: .leading, spacing: 4) {
                    if !note.quote.isEmpty {
                        Text("“\(note.quote)”").lineLimit(3).foregroundStyle(note.comment.isEmpty ? .primary : .secondary)
                    }
                    if !note.comment.isEmpty { Text(note.comment).lineLimit(5) }
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .background(RowBackground(isCurrent: isCurrent, hovering: hovering, focused: focused))
        .onHover { hovering = $0 }
    }
}
