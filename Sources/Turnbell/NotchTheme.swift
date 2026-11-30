import AppKit
import SwiftUI

/// The preference uses an opaque, six-digit sRGB value so it is independent of the display profile.
private struct RGB: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(hex: String) {
        guard hex.utf8.count == 6, hex.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), let value = Int(hex, radix: 16) else { return nil }
        self.init(Double(value >> 16) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255)
    }

    init?(color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        guard channels.allSatisfy(\.isFinite) else { return nil }
        // Wide-gamut picker colors can fall outside sRGB. Clamp and store at the same precision as the preference.
        let bytes = channels.map { round(min(1, max(0, $0)) * 255) / 255 }
        self.init(bytes[0], bytes[1], bytes[2])
    }

    var hex: String {
        String(format: "%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }
    var native: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    var onDarkSurface: Self {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        func encoded(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        let r = linear(red), g = linear(green), b = linear(blue)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        // A luminance of .25 gives small labels at least 4.5:1 against the notch's dark cards.
        let minimum = 0.25
        guard luminance < minimum else { return self }
        let mix = (minimum - luminance) / (1 - luminance)
        return Self(encoded(r + (1 - r) * mix), encoded(g + (1 - g) * mix), encoded(b + (1 - b) * mix))
    }

    static let originalBlue = RGB(107.0 / 255, 173.0 / 255, 1)
}

@MainActor
final class NotchTheme: ObservableObject {
    static let shared = NotchTheme()
    static let defaultHex = RGB.originalBlue.hex
    static let defaultColor = RGB.originalBlue.color
    static let preferenceKey = "notchAccentRGB"
    private static let motionKey = "notchAnimatePlayback"

    private let defaults: UserDefaults
    @Published private var selection: RGB
    @Published var animatePlayback: Bool {
        didSet {
            guard oldValue != animatePlayback else { return }
            if animatePlayback { defaults.removeObject(forKey: Self.motionKey) }
            else { defaults.set(false, forKey: Self.motionKey) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = defaults.string(forKey: Self.preferenceKey).flatMap(RGB.init(hex:)) ?? .originalBlue
        animatePlayback = defaults.object(forKey: Self.motionKey) as? Bool ?? true
    }

    static func color(forHex hex: String) -> Color { (RGB(hex: hex) ?? .originalBlue).color }

    var hex: String { selection.hex }
    var accentColor: Color { selection.onDarkSurface.color }
    var accentNSColor: NSColor { selection.onDarkSurface.native }
    var isDefault: Bool { selection == .originalBlue && animatePlayback }

    var pickerColor: Color {
        get { selection.color }
        set {
            guard let next = RGB(color: newValue), next != selection else { return }
            selection = next
            if next == .originalBlue { defaults.removeObject(forKey: Self.preferenceKey) }
            else { defaults.set(next.hex, forKey: Self.preferenceKey) }
        }
    }

    func reset() {
        if selection != .originalBlue { selection = .originalBlue }
        if !animatePlayback { animatePlayback = true }
        defaults.removeObject(forKey: Self.preferenceKey)
        defaults.removeObject(forKey: Self.motionKey)
    }
}

private struct NotchAccentKey: EnvironmentKey {
    static let defaultValue = RGB.originalBlue.color
}

private struct PlaybackMotionKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var notchAccent: Color {
        get { self[NotchAccentKey.self] }
        set { self[NotchAccentKey.self] = newValue }
    }

    var notchAnimatesPlayback: Bool {
        get { self[PlaybackMotionKey.self] }
        set { self[PlaybackMotionKey.self] = newValue }
    }
}

private struct NotchThemeModifier: ViewModifier {
    @ObservedObject var theme: NotchTheme

    func body(content: Content) -> some View {
        content
            .environment(\.notchAccent, theme.accentColor)
            .environment(\.notchAnimatesPlayback, theme.animatePlayback)
            .tint(theme.accentColor)
    }
}

extension View {
    func notchTheme(_ theme: NotchTheme) -> some View { modifier(NotchThemeModifier(theme: theme)) }
}
