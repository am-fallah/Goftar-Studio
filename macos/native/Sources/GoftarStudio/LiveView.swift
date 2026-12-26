// Carbon · Live Recording: real microphone capture, PCM-driven waveform, streaming TinyASR events and take saving.
import SwiftUI
import AppKit
import AVFoundation
import GoftarKit

struct LiveView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _autoScroll = SwiftUI.State<Bool>(initialValue: true)
    private var autoScroll: Bool {
        get { _autoScroll.wrappedValue }
        nonmutating set { _autoScroll.wrappedValue = newValue }
    }

    private var status: LiveStatus { app.liveStatus }
    private var active: Bool { status.isActive || status == .starting }
    /// Align live paragraphs by the script of the recognised text, independent of interface language.
    private var contentIsRTL: Bool {
        let probe = (app.liveCommitted.suffix(6) + app.livePartial).map { $0.text }.joined(separator: " ")
        return containsRightToLeftCharacters(probe)
    }

    private var languageBinding: Binding<String> {
        Binding(get: { app.liveLanguageOption }, set: { app.liveLanguageOption = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("live.title")) { topControls }
            ZStack {
                switch status {
                case .ready, .starting: idlePrompt
                case .listening, .paused, .processing, .completed: takeArea
                case .denied: problemView(title: app.t("live.micDeniedTitle"), body: app.t("live.micDeniedBody"), icon: "mic.slash", actionTitle: app.t("live.micDeniedAction")) { openMicrophoneSettings() }
                case .nosignal: problemView(title: app.t("live.noSignalTitle"), body: app.liveError ?? app.t("live.noSignalBody"), icon: "waveform.slash", actionTitle: app.t("live.new")) { app.resetLiveState() }
                case .error: problemView(title: app.t("live.errorTitle"), body: app.liveError ?? app.t("live.errorBody"), icon: "exclamationmark.triangle", actionTitle: app.t("live.recover")) { app.resetLiveState() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            transport
        }
        .background(theme.content)
        .onAppear { app.refreshInputDevices() }
        .onChange(of: status) { _, new in
            if new == .ready || new == .denied || new == .error || new == .nosignal { app.refreshInputDevices() }
        }
    }

    // MARK: Top bar controls

    private var topControls: some View {
        HStack(spacing: 4) {
            inputMenu
            languageMenu
            qualityMenu
            Button { app.settingsSection = .recording; app.go(.settings) } label: { CarbonIcon(name: "gearshape", size: 14) }
                .buttonStyle(CarbonIconButtonStyle())
                .help(app.t("live.recordingSettings"))
                .accessibilityLabel(app.t("live.recordingSettings"))
        }
    }

    private var inputMenu: some View {
        Menu {
            ForEach(app.inputDevices) { d in
                Button {
                    app.selectInputDevice(d.uid)
                } label: {
                    Text((d.uid == app.settings.inputDeviceUID || (app.settings.inputDeviceUID == nil && d.isDefault)) ? "\(d.name) ✓" : d.name)
                }
            }
            if app.settings.inputDeviceUID != nil {
                Divider()
                Button(app.t("live.inputDefault")) { app.selectInputDevice("") }
            }
        } label: {
            HStack(spacing: 5) {
                CarbonIcon(name: "mic", size: 12.5).foregroundStyle(theme.text2)
                Text(app.inputDeviceLabel).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail).frame(maxWidth: 150, alignment: .leading)
                CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(active || app.inputDevices.isEmpty)
        .help(app.t("settings.inputDevice"))
        .accessibilityLabel("\(app.t("settings.inputDevice")): \(app.inputDeviceLabel)")
    }

    private var languageMenu: some View {
        Menu {
            ForEach(app.liveLanguageChoices(), id: \.id) { c in
                Button { app.liveLanguageOption = c.id } label: { Text("\(c.label) · \(c.sub)") }
            }
        } label: {
            HStack(spacing: 5) {
                CarbonIcon(name: "globe", size: 12.5).foregroundStyle(theme.text2)
                Text(languageLabel).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(active)
        .help(app.t("settings.spokenLanguage"))
    }

    private var qualityMenu: some View {
        Menu {
            ForEach([QualityMode.fast, .balanced, .accurate], id: \.self) { q in
                Button { app.liveQuality = q } label: { Text(app.qualityName(q)) }
            }
        } label: {
            HStack(spacing: 5) {
                CarbonIcon(name: "bolt.fill", size: 11.5).foregroundStyle(theme.text2)
                Text(app.qualityName(app.liveQuality)).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(active)
        .help(app.t("live.quality"))
    }

    private var languageLabel: String {
        switch app.liveLanguageOption {
        case "fa": return "فارسی"
        case "en": return "English"
        default: return app.t("live.auto")
        }
    }

    // MARK: Idle

    private var idlePrompt: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle().fill(theme.accentSoft).frame(width: 58, height: 58)
                CarbonIcon(name: "mic", size: 23, weight: .regular).foregroundStyle(theme.accentText)
            }
            .padding(.bottom, 16)
            Text(app.t("live.promptTitle")).font(app.font(18, .semibold)).foregroundStyle(theme.text).padding(.bottom, 7)
            Text(app.t("live.promptBody")).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 400).padding(.bottom, 18)
            HStack(spacing: 16) {
                metaItem("globe", languageLabel)
                metaItem("mic", app.inputDeviceLabel)
                metaItem("checkmark.circle", app.t("models.offlineReady"))
            }
            .padding(.bottom, 20)
            Button {
                app.beginNewLiveRecording()
            } label: {
                HStack(spacing: 7) { CarbonIcon(name: "mic", size: 13); Text(app.t("live.start")).font(app.font(13, .semibold)) }
            }
            .buttonStyle(CarbonButtonStyle(variant: .primary))
            .disabled(app.modelsProvisioning || status == .starting)
            .accessibilityLabel(app.t("live.start"))
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func metaItem(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            CarbonIcon(name: icon, size: 12).foregroundStyle(theme.text3)
            Text(text).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail)
        }
        .frame(maxWidth: 180, alignment: .leading)
    }

    private func problemView(title: String, body: String, icon: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                Circle().fill(icon == "mic.slash" ? theme.redSoft : theme.amberSoft).frame(width: 58, height: 58)
                CarbonIcon(name: icon, size: 23, weight: .regular).foregroundStyle(icon == "mic.slash" ? theme.red : theme.amber)
            }
            .padding(.bottom, 16)
            Text(title).font(app.font(17, .semibold)).foregroundStyle(theme.text).padding(.bottom, 7)
            Text(body).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 420).padding(.bottom, 18)
            Button(actionTitle, action: action).buttonStyle(CarbonButtonStyle(variant: .primary))
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Take area

    private var takeArea: some View {
        VStack(spacing: 0) {
            if status == .completed { completedBanner }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if app.liveCommitted.isEmpty && app.livePartial.isEmpty {
                            Text(status == .listening ? app.t("live.promptTitle") : app.t("live.processingState"))
                                .font(app.font(15, .medium)).foregroundStyle(theme.text3)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 120)
                        }
                        if !app.liveCommitted.isEmpty {
                            Text(wordsJoined(app.liveCommitted.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) }))
                                .font(app.font(21))
                                .foregroundStyle(theme.text)
                                .lineSpacing(9)
                                .multilineTextAlignment(contentIsRTL ? .trailing : .leading)
                                .frame(maxWidth: .infinity, alignment: contentIsRTL ? .trailing : .leading)
                                .textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        if !app.livePartial.isEmpty {
                            Text(wordsJoined(app.livePartial.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) }))
                                .font(app.font(21))
                                .foregroundStyle(theme.text3)
                                .lineSpacing(9)
                                .multilineTextAlignment(contentIsRTL ? .trailing : .leading)
                                .frame(maxWidth: .infinity, alignment: contentIsRTL ? .trailing : .leading)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Color.clear.frame(height: 1).id("live-bottom")
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: app.liveCommitted.count) { _, _ in
                    guard autoScroll else { return }
                    if app.reduceMotion { proxy.scrollTo("live-bottom", anchor: .bottom) }
                    else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("live-bottom", anchor: .bottom) } }
                }
                .onChange(of: app.livePartial.first?.text) { _, _ in
                    if autoScroll { proxy.scrollTo("live-bottom", anchor: .bottom) }
                }
            }
            .overlay(alignment: .top) {
                if status == .paused {
                    HStack(spacing: 6) {
                        CarbonIcon(name: "pause.fill", size: 10).foregroundStyle(theme.amber)
                        Text(app.t("live.pausedNote")).font(app.font(12)).foregroundStyle(theme.text2)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Capsule().fill(theme.amberSoft)).padding(.top, 8)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func bannerStatus() -> some View {
        HStack(spacing: 8) {
            StatusDot(color: theme.green)
            Text(app.t("live.completed")).font(app.font(13, .medium)).foregroundStyle(theme.text)
            Text(app.liveError ?? (app.liveSavedProjectID == nil ? app.t("live.unsaved") : app.t("live.savedAt")))
                .font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail)
        }
    }

    private func bannerButtons() -> some View {
        HStack(spacing: 6) {
            if app.liveSavedProjectID == nil {
                Button(app.t("live.discard")) { app.discardLiveTake() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button(app.t("live.save")) { _ = app.saveLiveTake() }.buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            }
            Button(app.t("live.openStudio")) { app.openLiveInStudio() }.buttonStyle(CarbonButtonStyle(variant: app.liveSavedProjectID == nil ? .secondary : .primary, compact: true))
            Button(app.t("live.new")) { app.resetLiveState() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
        }
    }

    private var completedBanner: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    bannerStatus()
                    Spacer(minLength: 12)
                    bannerButtons()
                }
                VStack(alignment: .leading, spacing: 8) {
                    bannerStatus()
                    bannerButtons()
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            Hairline()
        }
        .background(theme.greenSoft.opacity(0.55))
    }

    // MARK: Transport

    private var transport: some View {
        VStack(spacing: 0) {
            Hairline()
            WaveformCanvas(signal: app.liveWaveform, mode: status.meterMode, style: app.waveformStyle)
                .frame(height: 90)
                .padding(.horizontal, 24)
                .padding(.vertical, 10)
                .accessibilityLabel(waveformAccessibility)
            Hairline()
            HStack(spacing: 12) {
                // Status
                HStack(spacing: 8) {
                    StatusDot(color: statusColor)
                    Text(statusText).font(app.font(12.5, .medium)).foregroundStyle(theme.text2).lineLimit(1)
                    Text(formatClock(app.liveElapsed)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(theme.text)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                // Circular mic / stop control + secondary pause/resume
                HStack(spacing: 10) {
                    if status == .listening || status == .paused {
                        Button { status == .listening ? app.pauseLive() : app.resumeLive() } label: {
                            CarbonIcon(name: status == .listening ? "pause.fill" : "play.fill", size: 12.5)
                        }
                        .buttonStyle(CarbonIconButtonStyle(size: 34))
                        .help(status == .listening ? app.t("live.pause") : app.t("live.resume"))
                        .accessibilityLabel(status == .listening ? app.t("live.pause") : app.t("live.resume"))
                    }
                    Button { primaryTransport() } label: {
                        ZStack {
                            Circle().fill(bigButtonFill).frame(width: 52, height: 52)
                            Circle().strokeBorder(bigButtonStroke, lineWidth: 1).frame(width: 52, height: 52)
                            if status == .processing || status == .starting {
                                ProgressView().controlSize(.small).scaleEffect(0.72)
                            } else {
                                CarbonIcon(name: bigButtonIcon, size: 19, weight: .semibold).foregroundStyle(bigButtonForeground)
                            }
                        }
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(status == .processing || status == .starting)
                    .help(bigButtonHelp)
                    .accessibilityLabel(bigButtonHelp)
                }
                .frame(maxWidth: .infinity)

                // Word count and auto-scroll
                HStack(spacing: 12) {
                    HStack(spacing: 6) {
                        Text(app.t("live.autoScroll")).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1)
                        Toggle("", isOn: _autoScroll.projectedValue).toggleStyle(CarbonToggleStyle()).controlSize(.mini).scaleEffect(0.82).frame(width: 32)
                            .accessibilityLabel(app.t("live.autoScroll"))
                    }
                    Text("\(app.num(app.liveCommitted.filter { !$0.isBreakToken }.count)) \(app.t("live.wordsLive"))")
                        .font(app.font(12)).foregroundStyle(theme.text2).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .frame(height: 68)
        }
        .background(theme.sidebar.opacity(0.45))
    }

    private var waveformAccessibility: String {
        switch status {
        case .listening: return app.tOr("live.waveform.listening", "Live waveform from the microphone", "نمودار زندهٔ ورودی میکروفون")
        case .paused: return app.tOr("live.waveform.paused", "Waveform paused", "نمودار متوقف شده")
        case .processing: return app.tOr("live.waveform.processing", "Recognition in progress", "در حال پردازش")
        case .completed: return app.tOr("live.waveform.completed", "Recording finished", "ضبط پایان یافت")
        default: return app.tOr("live.waveform.idle", "Ready to record", "آماده برای ضبط")
        }
    }

    private var statusColor: Color {
        switch status {
        case .listening: return theme.record
        case .paused: return theme.amber
        case .processing, .starting: return theme.accent
        case .completed: return theme.green
        case .denied, .error, .nosignal: return theme.red
        default: return theme.text3
        }
    }

    private var statusText: String {
        switch status {
        case .ready, .starting: return app.t("live.ready")
        case .listening: return app.t("live.listening")
        case .paused: return app.t("live.paused")
        case .processing: return app.t("live.processingState")
        case .completed: return app.t("live.completed")
        case .denied: return app.t("live.denied")
        case .nosignal: return app.t("live.noSignalTitle")
        case .error: return app.t("live.errorTitle")
        }
    }

    private var bigButtonFill: Color {
        switch status {
        case .listening, .paused: return theme.record
        case .processing, .starting: return theme.control
        default: return theme.accent
        }
    }
    private var bigButtonStroke: Color {
        (status == .processing || status == .starting) ? theme.hairlineStrong : .clear
    }
    private var bigButtonForeground: Color {
        (status == .processing || status == .starting) ? theme.text2 : .white
    }
    private var bigButtonIcon: String {
        switch status {
        case .listening, .paused: return "stop.fill"
        case .completed: return "arrow.counterclockwise"
        default: return "mic"
        }
    }
    private var bigButtonHelp: String {
        switch status {
        case .listening: return app.t("live.stop")
        case .paused: return app.t("live.stop")
        case .processing: return app.t("live.processing")
        case .completed: return app.t("live.new")
        default: return app.t("live.start")
        }
    }

    private func primaryTransport() {
        switch status {
        case .ready, .denied, .nosignal, .error:
            app.resetLiveState()
            app.beginNewLiveRecording()
        case .listening, .paused:
            app.stopLive()
        case .completed:
            if app.liveSavedProjectID == nil { _ = app.saveLiveTake() }
            app.resetLiveState()
            app.beginNewLiveRecording()
        default: break
        }
    }
}
