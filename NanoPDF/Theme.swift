import AppKit
import CoreImage
import SwiftUI

enum Theme {
    static let chrome = dynamic(light: 0.984, dark: 0.161)
    static let canvas = dynamic(light: 0.898, dark: 0.086)
    /// Cards that float over the page.
    static let card = dynamic(light: 1, dark: 0.2)
    static let hover = Color.primary.opacity(0.07)
    static let pressed = Color.primary.opacity(0.12)
    /// Matches the labels beside it. The usual color would fade in inactive windows and look disabled.
    static let fieldText = Color.primary.opacity(0.85)
    static let toolbarCompactWidth: CGFloat = 750

    private static func dynamic(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(srgbRed: isDark ? dark : light, green: isDark ? dark : light,
                           blue: isDark ? dark + 0.004 : light - 0.004, alpha: 1)
        }
    }
}

/// Dark pages, for the whole app. The choice is remembered between launches.
@MainActor
@Observable
final class Night {
    static let shared = Night()
    private static let key = "nightMode"

    var isOn = UserDefaults.standard.bool(forKey: Night.key) {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Night.key)
            Night.apply()
            NotificationCenter.default.post(name: Night.changed, object: nil)
        }
    }

    static let changed = Notification.Name("NanoPDFNightChanged")

    static func apply() {
        NSApp.appearance = shared.isOn ? NSAppearance(named: .darkAqua) : nil
    }

    /// Flips lightness but keeps hues, so white paper turns dark grey and blue stays blue.
    static func pageFilters() -> [CIFilter] {
        let span: CGFloat = 0.72, paper: CGFloat = 0.13
        let r = -2 * 0.299 * span, g = -2 * 0.587 * span, b = -2 * 0.114 * span
        let flip = CIFilter(name: "CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r + span, y: g, z: b, w: 0),
            "inputGVector": CIVector(x: r, y: g + span, z: b, w: 0),
            "inputBVector": CIVector(x: r, y: g, z: b + span, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: paper + span, y: paper + span, z: paper + span, w: 0),
        ])
        // Core Image works in linear light, so step into ordinary color values and back.
        return [CIFilter(name: "CILinearToSRGBToneCurve"), flip, CIFilter(name: "CISRGBToneCurveToLinear")].compactMap { $0 }
    }
}

/// Flat toolbar button used across the app.
struct FlatButtonStyle: ButtonStyle {
    var isOn = false
    var width: CGFloat = 30

    func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, isOn: isOn, width: width) }

    private struct Content: View {
        let configuration: Configuration
        let isOn: Bool
        let width: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 14))
                .frame(width: width, height: 30)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(configuration.isPressed || isOn ? Theme.pressed : hovering && isEnabled ? Theme.hover : .clear))
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
        }
    }
}
