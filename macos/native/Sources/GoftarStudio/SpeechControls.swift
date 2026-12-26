// Hoverable, native menus. Per-import choices are captured at enqueue time.
import SwiftUI
import GoftarKit

struct InputMenu<Items: View>: View {
    let icon: String
    let label: String
    let value: String
    var limit: CGFloat = 152
    @ViewBuilder var items: () -> Items
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        Menu { items() } label: {
            HStack(spacing: 7) {
                CarbonIcon(name: icon, size: 12.5).foregroundStyle(theme.text2)
                Text(value).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: limit, alignment: .leading)
                CarbonIcon(name: "chevron.down", size: 9, weight: .semibold).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(theme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(theme.hairlineStrong, lineWidth: 0.8))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(label + " · " + value)
        .accessibilityLabel(label).accessibilityValue(value)
    }
}

struct SpeechControls: View {
    var live = false
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }

    private var language: Binding<String> {
        Binding(get: { live ? app.liveLanguageOption : app.mediaLanguage },
                set: { if live { app.liveLanguageOption = $0 } else { app.mediaLanguageOverride = $0 } })
    }

    private var quality: Binding<QualityMode> {
        Binding(get: { live ? app.liveQuality : app.mediaQuality },
                set: { if live { app.liveQuality = $0 } else { app.mediaQualityOverride = $0 } })
    }

    var body: some View {
        let options = app.languageChoices()
        let current = options.first { $0.id == language.wrappedValue }?.label ?? language.wrappedValue.uppercased()
        HStack(spacing: 8) {
            if live {
                InputMenu(icon: "mic", label: app.t("settings.inputDevice"), value: app.inputDeviceLabel, limit: 176) {
                    Picker(app.t("settings.inputDevice"), selection: Binding(
                        get: { app.selectedInputUID ?? "" },
                        set: { app.selectInputDevice($0) }
                    )) {
                        Text(app.t("live.inputDefault")).tag("")
                        ForEach(app.inputDevices) { d in Text(d.name).tag(d.uid) }
                    }
                    .pickerStyle(.inline)
                }
                .disabled(app.inputDevices.isEmpty)
            }
            InputMenu(icon: "globe", label: app.t("settings.spokenLanguage"), value: current, limit: 127) {
                Picker(app.t("settings.spokenLanguage"), selection: language) {
                    ForEach(options, id: \.id) { l in Text(l.label).tag(l.id) }
                }
                .pickerStyle(.inline)
                Divider()
                Button(app.t("settings.manageModels")) { app.go(.models) }
            }
            InputMenu(icon: "slider.horizontal.3", label: app.t("live.quality"), value: app.qualityName(quality.wrappedValue), limit: 110) {
                Picker(app.t("live.quality"), selection: quality) {
                    ForEach(QualityMode.allCases, id: \.self) { q in Text(app.qualityName(q)).tag(q) }
                }
                .pickerStyle(.inline)
            }
        }
        .disabled(app.modelsProvisioning)
    }
}
