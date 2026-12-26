// Small, live examples of the current Carbon palette and reading preferences.
import SwiftUI
import GoftarKit

struct AppearanceChoices: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        HStack(spacing: 14) {
            ForEach(ThemeMode.allCases, id: \.self) { mode in
                let selected = mode == app.settings.theme
                Button { app.applySettings { $0.theme = mode } } label: {
                    VStack(spacing: 9) {
                        ZStack {
                            preview(mode == .dark ? .dark : .light)
                            if mode == .system {
                                preview(.dark).mask {
                                    GeometryReader { geo in
                                        Rectangle().frame(width: geo.size.width / 2)
                                            .frame(maxWidth: .infinity, alignment: .trailing)
                                    }
                                }
                            }
                        }
                        .frame(height: 86)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(theme.hairlineStrong, lineWidth: 0.8))
                        .padding(3)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(selected ? theme.accent : .clear, lineWidth: 2))
                        .accessibilityHidden(true)
                        HStack(spacing: 5) {
                            if selected { CarbonIcon(name: "checkmark", size: 10, weight: .bold) }
                            Text(app.t("settings.\(mode.rawValue)")).font(app.font(13, selected ? .semibold : .regular))
                        }
                        .foregroundStyle(selected ? theme.accentText : theme.text)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(app.t("settings.\(mode.rawValue)"))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(app.t("settings.theme"))
    }

    private func preview(_ scheme: ColorScheme) -> some View {
        let p = Theme(scheme: scheme, accentChoice: app.settings.accent)
        return GeometryReader { geo in
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 3) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle().fill(p.text3.opacity(0.55)).frame(width: 4, height: 4)
                        }
                    }.frame(height: 10)
                    RoundedRectangle(cornerRadius: 3).fill(p.accentSoft).frame(height: 12)
                        .overlay(alignment: .leading) { Circle().fill(p.accent).frame(width: 4).padding(.leading, 4) }
                    ForEach(0..<3, id: \.self) { _ in Capsule().fill(p.text3.opacity(0.32)).frame(height: 3) }
                    Spacer(minLength: 0)
                }
                .padding(7).frame(width: geo.size.width * 0.31).background(p.sidebar)
                Rectangle().fill(p.hairline).frame(width: 1)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Capsule().fill(p.text.opacity(0.7)).frame(width: geo.size.width * 0.24, height: 5)
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 3).fill(p.action).frame(width: 18, height: 10)
                    }
                    .padding(.bottom, 7)
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(p.text2.opacity(0.36)).frame(height: 3)
                            .padding(.trailing, i == 3 ? geo.size.width * 0.21 : 0)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10).background(p.content)
            }
        }
    }
}

struct EditorPreview: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if app.isRTL { persian; english } else { english; persian }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var persian: some View {
        example(app.t("settings.previewPersian"), language: .fa, at: app.isRTL ? 0 : 7)
    }
    private var english: some View {
        example(app.t("settings.previewEnglish"), language: .en, at: app.isRTL ? 7 : 0)
    }

    private func example(_ sample: String, language: UILanguage, at seconds: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if app.settings.showTimestamps {
                Text(app.num(formatClock(seconds))).font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.text2).environment(\.layoutDirection, .leftToRight)
            }
            Text(verbatim: sample).font(AppFont.font(for: language, size: app.settings.editorFontSize))
                .lineSpacing(6)
                .foregroundStyle(theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.layoutDirection, language.isRTL ? .rightToLeft : .leftToRight)
        }
    }
}
