import SwiftUI
import GoftarKit

struct RecoverySheet: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var confirmDiscard = SwiftUI.State(initialValue: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let item = app.recoveries.first {
                HStack(spacing: 12) {
                    CarbonIcon(name: "waveform", size: 23)
                        .foregroundStyle(theme.accentText).accessibilityHidden(true)
                        .frame(width: 44, height: 44)
                        .background(theme.accentSoft, in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.t("recovery.title")).font(app.font(17, .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text(summary(item)).font(app.font(13)).foregroundStyle(theme.text2)
                    }
                    Spacer(minLength: 0)
                }
                Text(app.t("recovery.description"))
                    .font(app.font(13.5)).foregroundStyle(theme.text2)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
                if app.recoveries.count > 1 {
                    Text(app.t("recovery.remain", ["count": app.num(app.recoveries.count)]))
                        .font(app.font(12, .medium)).foregroundStyle(theme.text2)
                }
                if item.missingSettings { message(app.t("recovery.noMetadata"), color: theme.amber) }
                if let error = app.recoveryError { message(error, color: theme.red) }
                if let note = app.recoveryNotice { message(note, color: theme.green) }
                if let work = app.recoveryWork {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text(app.t(work.rawValue)).font(app.font(13, .medium))
                        Spacer()
                        if let token = app.recoveryToken {
                            Button(app.t("common.cancel")) { token.cancel() }
                                .keyboardShortcut(.cancelAction)
                        }
                    }
                    .frame(minHeight: 34)
                } else {
                    HStack(spacing: 10) {
                        Button(app.t("recovery.export")) { app.chooseRecoveredAudioDestination() }
                        Button(app.t("recovery.reprocess")) {
                            Task { await app.resolveRecovery(item.id, .reprocess) }
                        }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                    Hairline()
                    HStack(spacing: 10) {
                        Button(app.t("live.discard") + "…", role: .destructive) {
                            confirmDiscard.wrappedValue = true
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(theme.red)
                        .alert(app.t("recovery.discardTitle"), isPresented: confirmDiscard.projectedValue) {
                            Button(app.t("live.discard"), role: .destructive) {
                                Task { await app.resolveRecovery(item.id, .discard) }
                            }
                            Button(app.t("common.cancel"), role: .cancel) {}
                        } message: { Text(app.t("recovery.discardBody")) }
                        Spacer(minLength: 12)
                        Button(app.t("recovery.later")) { app.postponeRecordings() }
                            .keyboardShortcut(.cancelAction)
                        Button(app.t("recovery.recover")) { Task { await app.resolveRecovery(item.id, .recover) } }
                            .keyboardShortcut(.defaultAction)
                    }
                    .controlSize(.large)
                }
            }
        }
        .font(app.font(13)).foregroundStyle(theme.text)
        .padding(24).frame(width: 460).background(theme.content)
    }

    private func message(_ text: String, color: Color) -> some View {
        Text(text).font(app.font(13)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func summary(_ item: InterruptedRecording) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: app.settings.uiLanguage.localeIdentifier)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let date = formatter.string(from: item.settings.started)
        return date + "  ·  " + app.num(Format.duration(item.source.duration))
    }
}
