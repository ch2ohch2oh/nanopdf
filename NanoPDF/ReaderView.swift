import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct ReaderView: View {
    @Bindable var model: ReaderModel
    let resizeToolbar: (CGFloat) -> Void
    @State private var sidebarOffset: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            if model.panelOpen, !model.isLocked {
                SidePanel(model: model).frame(width: model.panelWidth(offset: sidebarOffset))
                SidebarDivider(model: model, offset: $sidebarOffset)
                    .frame(width: 9).padding(.horizontal, -4).zIndex(1)
                    .help("Drag to resize the sidebar. Double-click to reset.")
                    .accessibilityElement()
                    .accessibilityLabel("Sidebar width")
                    .accessibilityValue("\(Int(model.panelWidth())) points")
                    .accessibilityAdjustableAction { direction in
                        model.resizePanel(by: direction == .increment ? 16 : -16)
                    }
                    .onDisappear { sidebarOffset = 0 }
            }
            GeometryReader { area in
                let origin = model.origin.flatMap { $0.page == model.pageIndex ? nil : $0 }
                ZStack(alignment: .topLeading) {
                    Color(nsColor: Theme.canvas)
                    if model.isLocked {
                        PasswordView(model: model)
                    } else {
                        CanvasView(canvas: model.canvas)
                        if let bubble = model.bubble { SelectionBubble(model: model, bubble: bubble, area: area.size) }
                    }
                }
                .overlay(alignment: .topTrailing) { if model.searchOpen { SearchBox(model: model).padding(10) } }
                .overlay {
                    BottomRow {
                        if let origin { BackButton(model: model, origin: origin).layoutValue(key: BottomRow.IsLeading.self, value: true) }
                        if let toast = model.toast { ToastView(model: model, toast: toast) }
                    }
                    .padding(14)
                    .animation(.easeOut(duration: 0.15), value: origin == nil)
                }
                .clipped()
            }
        }
        .overlay(alignment: .top) { Divider() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { resizeToolbar($0) }
        .onDrop(of: [.fileURL], isTargeted: nil, perform: PDFDrop.open)
    }
}

private struct SidebarDivider: NSViewRepresentable {
    let model: ReaderModel
    @Binding var offset: CGFloat

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.divider = self
    }

    final class Handle: NSView {
        var divider: SidebarDivider?
        private var startX: CGFloat?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .columnResize)
        }

        override func draw(_ dirtyRect: NSRect) {
            let dragging = startX != nil
            (dragging ? NSColor.controlAccentColor : .separatorColor).setFill()
            bounds.insetBy(dx: dragging ? 3 : 4, dy: 0).fill()
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                divider?.model.resetPanelWidth()
                return
            }
            startX = event.locationInWindow.x
            needsDisplay = true
        }

        override func mouseDragged(with event: NSEvent) {
            guard let startX else { return }
            divider?.offset = event.locationInWindow.x - startX
        }

        override func mouseUp(with event: NSEvent) {
            guard let startX else { return }
            divider?.model.resizePanel(by: event.locationInWindow.x - startX)
            divider?.offset = 0
            self.startX = nil
            needsDisplay = true
        }
    }
}

enum PDFDrop {
    static func open(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        for provider in files {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { Opener.open(url) }
            }
        }
        return !files.isEmpty
    }
}

private struct Floating: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
    }
}

/// The tools for selected text, or a card with what's written on an annotation.
struct SelectionBubble: View {
    @Bindable var model: ReaderModel
    let bubble: ReaderModel.Bubble
    let area: CGSize
    @State private var size = CGSize(width: 300, height: 38)
    @FocusState private var writing: Bool
    @State private var hoveringTrash = false

    var body: some View {
        content
            .fixedSize()
            .background {
                RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: Theme.card)).shadow(color: .black.opacity(0.14), radius: 10, y: 4)
            }
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .offset(x: x, y: y)
            .onExitCommand { model.escape() }
    }

    @ViewBuilder private var content: some View {
        if !bubble.isWriting {
            tools.padding(.leading, hasStyles ? 10 : 4).padding(.trailing, 4).frame(height: 38)
        } else if !model.canAnnotate {
            Text(model.draft).textSelection(.enabled).frame(width: 242, alignment: .leading).padding(14)
        } else if hasStyles {
            VStack(spacing: 2) {
                editor.padding(.horizontal, 14).padding(.top, 12)
                tools.foregroundStyle(.secondary).padding(.leading, 10).padding(.trailing, 6).frame(height: 38)
            }
            .frame(width: 270)
        } else {
            HStack(alignment: .top, spacing: 2) {
                editor.padding(.leading, 14).padding(.vertical, 12)
                removeButton.padding([.top, .trailing], 5)
            }
            .frame(width: 270)
        }
    }

    /// Only text can be highlighted, underlined or struck through.
    private var hasStyles: Bool { bubble.mark == nil || bubble.mark?.kind != nil }

    private var tools: some View {
        HStack(spacing: 2) {
            if hasStyles {
                InkRow(current: bubble.mark.flatMap { Ink.matching($0.annotation.color) }) { model.choose($0) }
                if bubble.isWriting { Spacer(minLength: 8) } else { Color.clear.frame(width: 8, height: 1) }
                button(.underline)
                button(.strikethrough)
            }
            if !bubble.isWriting {
                Button("Comment", systemImage: "text.bubble") { model.startComment() }.help("Comment (⌃⌘M)")
            }
            if bubble.mark == nil {
                Button("Copy", systemImage: "doc.on.doc") { model.copySelection() }.help("Copy (⌘C)")
            } else {
                removeButton
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FlatButtonStyle())
    }

    private var removeButton: some View {
        Button("Remove", systemImage: "trash") { model.removeBubbleMark() }
            .labelStyle(.iconOnly)
            .buttonStyle(FlatButtonStyle())
            .foregroundStyle(hoveringTrash ? Color.red : Color.secondary)
            .onHover { hoveringTrash = $0 }
            .help(bubble.mark?.isSticky == true ? "Remove note" : "Remove annotation and any comment")
    }

    /// Pressing the style it already has turns it back into a highlight.
    private func button(_ kind: Mark.Kind) -> some View {
        let isOn = bubble.mark?.kind == kind
        return Button(kind.title, systemImage: kind.symbol) { model.apply(isOn ? .highlight : kind) }
            .buttonStyle(FlatButtonStyle(isOn: isOn))
            .help(isOn ? "Change to highlight" : "\(kind.title) (⌃⌘\(kind == .underline ? "U" : "S"))")
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// As tall as its text, up to ten lines. The hidden text sets the height; five points match the editor's own margin.
    private var editor: some View {
        Text(model.draft.isEmpty || model.draft.hasSuffix("\n") ? model.draft + " " : model.draft)
            .font(.system(size: 13))
            .lineLimit(10)
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hidden()
            .overlay {
                TextEditor(text: $model.draft)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.never)
                    .focused($writing)
                    .accessibilityLabel(bubble.mark?.isSticky == true ? "Note" : "Comment")
            }
            .overlay(alignment: .topLeading) {
                if model.draft.isEmpty {
                    Text(bubble.mark?.isSticky == true ? "Write a note" : "Add a comment")
                        .font(.system(size: 13)).foregroundStyle(.secondary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .padding(.horizontal, -5)
            .background {
                Button("Done") { model.closeBubble() }.keyboardShortcut(.return, modifiers: .command).opacity(0).accessibilityHidden(true)
            }
            .onAppear { if model.draft.isEmpty { writing = true } }
    }

    private var x: CGFloat { max(8, min(area.width - size.width - 16, bubble.frame.midX - size.width / 2)) }
    private var y: CGFloat {
        let above = bubble.frame.minY - size.height - 8, below = bubble.frame.maxY + 8
        return above >= 8 ? above : max(8, min(area.height - size.height - 8, below))
    }
}

/// Puts the Back button in the bottom left corner and the toast in the middle, moving the toast up when they would touch.
private struct BottomRow: Layout {
    struct IsLeading: LayoutValueKey { static let defaultValue = false }
    private let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offer = ProposedViewSize(width: bounds.width, height: nil)
        var back = CGRect.null
        for view in subviews where view[IsLeading.self] {
            let size = view.sizeThatFits(offer)
            back = CGRect(x: bounds.minX, y: bounds.maxY - size.height, width: size.width, height: size.height)
            view.place(at: back.origin, proposal: ProposedViewSize(size))
        }
        for view in subviews where !view[IsLeading.self] {
            let size = view.sizeThatFits(offer)
            let x = bounds.midX - size.width / 2
            let bottom = !back.isNull && x < back.maxX + gap ? back.minY - gap : bounds.maxY
            view.place(at: CGPoint(x: x, y: bottom - size.height), proposal: ProposedViewSize(size))
        }
    }
}

/// Offers the way back after following a link or jumping to a section.
struct BackButton: View {
    let model: ReaderModel
    let origin: ReaderModel.Origin

    var body: some View {
        HStack(spacing: 2) {
            Button { model.goBack() } label: {
                Label("Back to page \(origin.page + 1)", systemImage: "arrow.uturn.backward").padding(.leading, 12).frame(height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button("Dismiss", systemImage: "xmark") { model.dismissBack() }
                .labelStyle(.iconOnly).buttonStyle(FlatButtonStyle(width: 28)).font(.caption).help("Dismiss")
        }
        .padding(.trailing, 3)
        .modifier(Floating())
    }
}

struct ToastView: View {
    let model: ReaderModel
    let toast: ReaderModel.Toast

    var body: some View {
        HStack(spacing: 12) {
            Text(toast.text)
            if toast.canUndo {
                Button("Undo") { model.undoLast() }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 36)
        .modifier(Floating())
        .onAppear { AccessibilityNotification.Announcement(toast.text).post() }
    }
}

struct SearchBox: View {
    @Bindable var model: ReaderModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $model.query)
                .textFieldStyle(.plain)
                .frame(minWidth: model.width > 700 ? 170 : 70, maxWidth: 180)
                .padding(.leading, 4)
                .focused($focused)
                .onSubmit {
                    model.step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1)
                    focused = true
                }
                .onExitCommand { model.closeSearch() }
            Text(status).foregroundStyle(.secondary).monospacedDigit().fixedSize()
            Rectangle().fill(Color.primary.opacity(0.13)).frame(width: 1, height: 18).padding(.horizontal, 4)
            Group {
                Button("Previous match", systemImage: "chevron.up") { model.step(-1) }.help("Previous match (⇧⌘G)")
                    .disabled(model.matches.isEmpty)
                Button("Next match", systemImage: "chevron.down") { model.step(1) }.help("Next match (⌘G)")
                    .disabled(model.matches.isEmpty)
                Button("Close search", systemImage: "xmark") { model.closeSearch() }.help("Close search (esc)")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(FlatButtonStyle(width: 28))
        }
        .padding(.leading, 12).padding(.trailing, 5).frame(height: 42)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 420, alignment: .trailing)
        .fixedSize(horizontal: model.width > 700, vertical: false)
        .modifier(Floating())
        .onChange(of: model.searchFocus, initial: true) {
            focused = true
            NSText.selectAllInFocusedField()
        }
    }

    private var status: String {
        if let index = model.matchIndex { return "\(index + 1) of \(model.matches.count)" }
        if model.searching { return "Searching…" }
        return model.query.trimmingCharacters(in: .whitespaces).isEmpty ? "" : "No matches"
    }
}

struct PasswordView: View {
    let model: ReaderModel
    @State private var password = ""
    @State private var wrong = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock").font(.system(size: 26)).foregroundStyle(.secondary)
            Text("This PDF needs a password").font(.headline)
            SecureField("Password", text: $password).textFieldStyle(.roundedBorder).frame(width: 220)
                .focused($focused).onSubmit(open).onChange(of: password) { wrong = false }
            Text("That password didn’t work. Try another.").foregroundStyle(.red).opacity(wrong ? 1 : 0)
            Button("Open", action: open).keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { focused = true }
    }

    private func open() {
        if !model.unlock(with: password) { wrong = true }
        password = ""
    }
}
