// Carbon visual system for the native app: graphite surfaces, one blue accent, native type.
import SwiftUI
import AppKit
import GoftarKit

extension Color {
    init(hex: String, alpha: Double = 1) {
        let s = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255.0
        let g = Double((v >> 8) & 0xFF) / 255.0
        let b = Double(v & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

struct Theme {
    let scheme: ColorScheme
    let accent: Color
    let accentSoft: Color
    let accentText: Color
    let window: Color
    let sidebar: Color
    let content: Color
    let panel: Color
    let raised: Color
    let control: Color
    let overlay: Color
    let hover: Color
    let hairline: Color
    let hairlineStrong: Color
    let text: Color
    let text2: Color
    let text3: Color
    let green: Color
    let greenSoft: Color
    let amber: Color
    let amberSoft: Color
    let red: Color
    let redSoft: Color
    let record: Color
    let isDark: Bool

    init(scheme: ColorScheme, accentChoice: AccentChoice = .blue) {
        let dark = scheme == .dark
        self.scheme = scheme
        self.isDark = dark
        let accentHex: String
        switch accentChoice {
        case .blue: accentHex = dark ? "#5A8BFF" : "#2E68E0"
        case .graphite: accentHex = dark ? "#A7B0BE" : "#475263"
        case .green: accentHex = dark ? "#4FC287" : "#23895A"
        case .pink: accentHex = dark ? "#F472B6" : "#C43B7A"
        case .amber: accentHex = dark ? "#E2A84A" : "#A66A0E"
        case .ink: accentHex = dark ? "#8C93FF" : "#3A3FA8"
        }
        self.accent = Color(hex: accentHex)
        self.accentSoft = Color(hex: accentHex, alpha: dark ? 0.20 : 0.12)
        self.accentText = accentChoice == .blue ? Color(hex: dark ? "#82A6FF" : "#2459CE") : accent
        if dark {
            window = Color(hex: "#1E1F22"); sidebar = Color(hex: "#202124"); content = Color(hex: "#17181B")
            panel = Color(hex: "#1C1D20"); raised = Color(hex: "#24262A"); control = Color(hex: "#2A2C31")
            overlay = Color(hex: "#121316"); hover = Color.white.opacity(0.065)
            hairline = Color.white.opacity(0.085); hairlineStrong = Color.white.opacity(0.16)
            text = Color(hex: "#ECEEF1"); text2 = Color(hex: "#9DA3AD"); text3 = Color(hex: "#6F7580")
            green = Color(hex: "#4FC287"); greenSoft = Color(hex: "#4FC287", alpha: 0.14)
            amber = Color(hex: "#E2A84A"); amberSoft = Color(hex: "#E2A84A", alpha: 0.14)
            red = Color(hex: "#FF7A7E"); redSoft = Color(hex: "#FF7A7E", alpha: 0.13)
            record = Color(hex: "#F25C61")
        } else {
            window = Color(hex: "#E8E9EB"); sidebar = Color(hex: "#E4E5E8"); content = Color(hex: "#FAFAFB")
            panel = Color(hex: "#F3F4F5"); raised = Color(hex: "#FFFFFF"); control = Color(hex: "#ECEDEF")
            overlay = Color(hex: "#FFFFFF"); hover = Color(hex: "#14181F", alpha: 0.05)
            hairline = Color(hex: "#12161E", alpha: 0.10); hairlineStrong = Color(hex: "#12161E", alpha: 0.17)
            text = Color(hex: "#1A1D22"); text2 = Color(hex: "#5F6570"); text3 = Color(hex: "#8B909A")
            green = Color(hex: "#23895A"); greenSoft = Color(hex: "#23895A", alpha: 0.12)
            amber = Color(hex: "#A66A0E"); amberSoft = Color(hex: "#BE7C16", alpha: 0.14)
            red = Color(hex: "#C63A3F"); redSoft = Color(hex: "#C63A3F", alpha: 0.10)
            record = Color(hex: "#E5484D")
        }
    }
}

/// Environment key for Carbon theme.
private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme(scheme: .light)
}
extension EnvironmentValues {
    var theme: Theme { get { self[ThemeKey.self] } set { self[ThemeKey.self] = newValue } }
}

enum AppFont {
    static func font(for lang: UILanguage, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard lang == .fa else { return .system(size: size, weight: weight) }
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "Vazirmatn-Bold"
        case .semibold: name = "Vazirmatn-SemiBold"
        case .medium: name = "Vazirmatn-Medium"
        default: name = "Vazirmatn-Regular"
        }
        return .custom(name, size: size)
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        let t = max(0, Int(seconds.rounded()))
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
    static func size(_ bytes: Int64) -> String {
        let mb = Double(bytes) / 1_000_000.0
        return mb >= 1000 ? String(format: "%.2f GB", mb / 1000.0) : String(format: "%.1f MB", mb)
    }
    static func dateShort(_ d: Date, _ lang: UILanguage) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: lang.localeIdentifier)
        f.dateFormat = lang == .fa ? "d MMM" : "MMM d"
        return f.string(from: d)
    }
    static func dateTime(_ d: Date, _ lang: UILanguage) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: lang.localeIdentifier)
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: d)
    }
}
