import SwiftUI

struct LeadingControls: View {
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 2) {
            Button("Sidebar", systemImage: "sidebar.left") { model.panelOpen.toggle() }
                .buttonStyle(FlatButtonStyle(isOn: model.panelOpen))
                .help(model.panelOpen ? "Hide sidebar (⌥⌘S)" : "Show sidebar (⌥⌘S)")
                .layoutPriority(1)
            if model.showsToolbarTitle {
                Text(model.fileName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: model.toolbarTitleWidth, alignment: .leading)
                    .padding(.leading, 8)
                    .help(model.fileName)
            }
        }
        // AppKit makes narrower items this wide and centers them, which would nudge the button when the title goes.
        .frame(minWidth: 36, alignment: .leading)
        .labelStyle(.iconOnly)
        .disabled(model.isLocked)
    }
}

struct InkRow: View {
    var current: Ink?
    let choose: (Ink) -> Void

    var body: some View {
        HStack(spacing: 7) {
            ForEach(Ink.all) { ink in
                Button { choose(ink) } label: {
                    Circle().fill(Color(nsColor: ink.fill))
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.15)))
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.secondary, lineWidth: ink == current ? 1.5 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ink.name)
                .help(ink.name)
            }
        }
    }
}

struct CenterControls: View {
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 7) {
            ZoomControl(model: model)
            Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: 16)
            PageField(model: model)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FlatButtonStyle())
        .disabled(model.isLocked)
    }
}

/// Zoom out, the level and zoom in. The level opens a menu of fits and presets.
private struct ZoomControl: View {
    let model: ReaderModel

    var body: some View {
        HStack(spacing: 0) {
            Button("Zoom out", systemImage: "minus") { model.zoomOut() }.help("Zoom out (⌘−)")
                .disabled(model.zoom <= Canvas.zoomRange.lowerBound)
            Menu {
                choice("Comfortable Size", isOn: model.fit == .comfortable) { model.canvas.setFit(.comfortable) }
                choice("Fit to Width", isOn: model.fit == .width) { model.canvas.setFit(.width) }
                choice("Fit Whole Page", isOn: model.fit == .page) { model.canvas.setFit(.page) }
                Divider()
                ForEach([50, 75, 100, 125, 150, 200, 300, 400], id: \.self) { percent in
                    choice("\(percent)%", isOn: model.fit == nil && model.zoomText == "\(percent)%") { model.canvas.zoom(to: CGFloat(percent) / 100) }
                }
            } label: {
                Text(model.zoomText).font(.body).monospacedDigit()
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(FlatButtonStyle(width: 46))
            .fixedSize()
            .accessibilityLabel("Zoom")
            .accessibilityValue(model.zoomText)
            .help("Choose a zoom level or fit the page")
            Button("Zoom in", systemImage: "plus") { model.zoomIn() }.help("Zoom in (⌘+)")
                .disabled(model.zoom >= Canvas.zoomRange.upperBound)
        }
        .imageScale(.small)
        .buttonStyle(FlatButtonStyle(width: 26))
    }

    private func choice(_ title: String, isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in
            choose()
            model.focusPage()
        }))
    }
}

/// The page and the page count in one box. Clicking anywhere in it starts typing a page.
private struct PageField: View {
    let model: ReaderModel
    @State private var text = "1"
    @State private var hovering = false
    @FocusState private var focused: Bool

    private var digits: Int { String(model.pageCount).count }

    var body: some View {
        HStack(spacing: 3) {
            TextField("Page", text: $text, prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .foregroundStyle(Theme.fieldText)
                .frame(width: CGFloat(min(max(text.count, 1), digits)) * 8.5 + 6)
                .focused($focused)
                .accessibilityLabel("Page number, of \(model.pageCount)")
                .onSubmit {
                    _ = model.go(toPageText: text)
                    finish()
                }
                .onExitCommand { finish() }
            Text("/ \(String(model.pageCount))").monospacedDigit().foregroundStyle(Color.primary.opacity(0.55)).fixedSize()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(.trailing, 5) // Evens out the space inside the text field's left edge.
        // Fits the longest page number, so the box keeps its size as pages go by.
        .frame(width: CGFloat(digits) * 17 + 26, height: 30)
        .background {
            // A button, because a tap gesture in the toolbar never gets the click.
            Button { focused = true } label: {
                RoundedRectangle(cornerRadius: 7).fill(hovering && !focused ? Theme.hover : .clear).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(Color.accentColor, lineWidth: focused ? 2 : 0)
            .allowsHitTesting(false))
        .onHover { hovering = $0 }
        .pointerStyle(.horizontalText)
        .help("Go to a page (⌥⌘G)")
        .onChange(of: model.pageRequests) { focused = true }
        .onChange(of: model.pageIndex, initial: true) { if !focused { text = String(model.pageIndex + 1) } }
        .onChange(of: focused) {
            if focused {
                NSText.selectAllInFocusedField()
            } else {
                text = String(model.pageIndex + 1)
            }
        }
    }

    private func finish() {
        text = String(model.pageIndex + 1)
        model.focusPage()
    }
}

struct TrailingControls: View {
    let model: ReaderModel
    let showInfo: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            // Reserve one slot for Save and its confirmation so Search never moves.
            Button { model.save() } label: { SaveIcon() }
                .accessibilityLabel("Save")
                .help("Save (⌘S)")
                .opacity(model.edited ? 1 : 0)
                .disabled(!model.edited)
                .accessibilityHidden(!model.edited)
                .overlay {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.green.opacity(0.8))
                        .opacity(model.showingSaved ? 1 : 0)
                        .animation(model.edited || model.showingSaved ? nil : .easeOut(duration: 0.2),
                                   value: model.showingSaved)
                        .accessibilityLabel("Saved")
                        .accessibilityHidden(!model.showingSaved)
                        .allowsHitTesting(false)
                }
            Button("Search", systemImage: "magnifyingglass") { model.searchOpen ? model.closeSearch() : model.openSearch() }
                .buttonStyle(FlatButtonStyle(isOn: model.searchOpen))
                .help("Search (⌘F)")
            Menu {
                Toggle("Dark Pages", isOn: Bindable(Night.shared).isOn)
                Toggle("Two Pages", isOn: Binding(get: { model.twoPages }, set: { enabled in
                    if enabled != model.twoPages { model.toggleTwoPages() }
                }))
                Divider()
                Button("PDF Info…", action: showInfo)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("More options")
            .help("More options")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FlatButtonStyle())
        .disabled(model.isLocked)
    }
}

/// A floppy disk, drawn to match the system's outline icons, which don't include one.
struct SaveIcon: View {
    var body: some View {
        Path { path in
            // Body, with the top right corner cut off.
            path.move(to: CGPoint(x: 2.5, y: 0.5))
            path.addLine(to: CGPoint(x: 10, y: 0.5))
            path.addLine(to: CGPoint(x: 13.5, y: 4))
            path.addArc(tangent1End: CGPoint(x: 13.5, y: 13.5), tangent2End: CGPoint(x: 0.5, y: 13.5), radius: 2)
            path.addArc(tangent1End: CGPoint(x: 0.5, y: 13.5), tangent2End: CGPoint(x: 0.5, y: 0.5), radius: 2)
            path.addArc(tangent1End: CGPoint(x: 0.5, y: 0.5), tangent2End: CGPoint(x: 10, y: 0.5), radius: 2)
            path.closeSubpath()
            // Shutter and label.
            path.addLines([CGPoint(x: 4, y: 0.5), CGPoint(x: 4, y: 4.5), CGPoint(x: 9, y: 4.5), CGPoint(x: 9, y: 0.5)])
            path.addLines([CGPoint(x: 3.5, y: 13.5), CGPoint(x: 3.5, y: 8.5), CGPoint(x: 10.5, y: 8.5), CGPoint(x: 10.5, y: 13.5)])
        }
        .stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        .frame(width: 14, height: 14)
    }
}
