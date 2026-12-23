import SwiftUI

private struct Separator: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.13)).frame(width: 1, height: 18).padding(.horizontal, 6)
    }
}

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
        HStack(spacing: 2) {
            Button("Zoom out", systemImage: "minus") { model.zoomOut() }.help("Zoom out (⌘−)")
                .disabled(model.zoom <= Canvas.zoomRange.lowerBound)
            ZoomControl(model: model)
            Button("Zoom in", systemImage: "plus") { model.zoomIn() }.help("Zoom in (⌘+)")
                .disabled(model.zoom >= Canvas.zoomRange.upperBound)
            if !model.compact {
                Button(model.fit == .width ? "Fit whole page" : "Fit to width",
                       systemImage: model.fit == .width ? "arrow.up.and.down.square" : "arrow.left.and.right.square") { model.toggleFit() }
                    .help(model.fit == .width ? "Fit whole page (⌘8)" : "Fit to width (⌘9)")
            }
            Separator()
            PageField(model: model)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(FlatButtonStyle())
        .disabled(model.isLocked)
    }
}

/// The zoom level and its presets, as one control. Narrow windows leave out typing a level.
private struct ZoomControl: View {
    let model: ReaderModel
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        if model.compact {
            presets(width: 64) {
                HStack(spacing: 4) {
                    Text(model.zoomText).font(.body).monospacedDigit()
                    chevron
                }
            }
        } else {
            HStack(spacing: 0) {
                ZoomField(model: model, focused: $focused)
                presets(width: 24) { chevron }
            }
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering && !focused ? Theme.hover : .clear))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor, lineWidth: focused ? 2 : 0).allowsHitTesting(false))
            .onHover { hovering = $0 }
        }
    }

    private var chevron: some View { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)) }

    private func presets(width: CGFloat, @ViewBuilder label: () -> some View) -> some View {
        Menu {
            choice("Comfortable Size", isOn: model.fit == .comfortable) { model.canvas.setFit(.comfortable) }
            choice("Fit to Width", isOn: model.fit == .width) { model.canvas.setFit(.width) }
            choice("Fit Whole Page", isOn: model.fit == .page) { model.canvas.setFit(.page) }
            Divider()
            ForEach([50, 75, 100, 125, 150, 200, 300, 400], id: \.self) { percent in
                choice("\(percent)%", isOn: model.fit == nil && model.zoomText == "\(percent)%") { model.canvas.zoom(to: CGFloat(percent) / 100) }
            }
        } label: {
            label()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatButtonStyle(width: width))
        .fixedSize()
        .accessibilityLabel("Zoom presets")
        .accessibilityValue(model.zoomText)
        .help("Zoom presets and page fitting")
    }

    private func choice(_ title: String, isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in
            choose()
            model.focusPage()
        }))
    }
}

/// Looks like a label until it's being typed in.
private struct ZoomField: View {
    let model: ReaderModel
    @FocusState.Binding var focused: Bool
    @State private var text = ""

    var body: some View {
        TextField("Zoom", text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .monospacedDigit()
            .foregroundStyle(Theme.fieldText)
            .frame(width: 46, height: 30)
            .focused($focused)
            .help("Type a zoom level")
            .accessibilityLabel("Zoom")
            .onSubmit {
                model.zoom(toText: text)
                finish()
            }
            .onExitCommand { finish() }
            .onChange(of: model.zoomText, initial: true) { if !focused { text = model.zoomText } }
            .onChange(of: focused) {
                if focused {
                    NSText.selectAllInFocusedField()
                } else {
                    text = model.zoomText
                }
            }
    }

    private func finish() {
        text = model.zoomText
        model.focusPage()
    }
}

private struct PageField: View {
    let model: ReaderModel
    @State private var text = "1"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            TextField("Page", text: $text)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .foregroundStyle(Theme.fieldText)
                .frame(width: max(30, CGFloat(String(model.pageCount).count) * 9 + 12), height: 26)
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(focused ? Color.accentColor : Color.primary.opacity(0.28), lineWidth: focused ? 2 : 1))
                .focused($focused)
                .accessibilityLabel("Page number")
                .onSubmit {
                    _ = model.go(toPageText: text)
                    finish()
                }
                .onExitCommand { finish() }
            Text("of \(model.pageCount)").monospacedDigit().fixedSize()
        }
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
