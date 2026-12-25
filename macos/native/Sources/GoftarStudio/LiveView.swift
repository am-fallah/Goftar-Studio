// Carbon · Live Recording: real microphone capture, streaming TinyASR events and take saving.
import SwiftUI
import AppKit
import AVFoundation
import GoftarKit

struct LiveView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _levels = SwiftUI.State<[Float]>(initialValue: Array(repeating: 0, count: 90))
    private var levels: [Float] {
        get { _levels.wrappedValue }
        nonmutating set { _levels.wrappedValue = newValue }
    }
    private var _autoScroll = SwiftUI.State<Bool>(initialValue: true)
    private var autoScroll: Bool {
        get { _autoScroll.wrappedValue }
        nonmutating set { _autoScroll.wrappedValue = newValue }
    }
    private var _levelTimer = SwiftUI.State<Timer?>(initialValue: nil)
    private var levelTimer: Timer? {
        get { _levelTimer.wrappedValue }
        nonmutating set { _levelTimer.wrappedValue = newValue }
    }
    private var _waveformTick = SwiftUI.State<Bool>(initialValue: false)
    private var waveformTick: Bool {
        get { _waveformTick.wrappedValue }
        nonmutating set { _waveformTick.wrappedValue = newValue }
    }

    private var status: LiveStatus { app.liveStatus }
    private var active: Bool { status.isActive }

    private var inputName: String {
        if let d = AVCaptureDevice.default(for: .audio) { return d.localizedName }
        return app.t("live.inputDefault")
    }

    private var qualityBinding: Binding<QualityMode> {
        Binding(get: { app.liveQuality }, set: { app.liveQuality = $0 })
    }
    private var languageBinding: Binding<String> {
        Binding(get: { app.liveLanguageOption }, set: { app.liveLanguageOption = $0 })
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("live.title")) { EmptyView() }
            subHeader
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
        .onAppear { startLevelTimer() }
        .onDisappear { levelTimer?.invalidate(); levelTimer = nil }
        .onChange(of: status) { _, new in
            if new == .listening { startLevelTimer() }
            if new == .ready { levels = Array(repeating: 0, count: 90); waveformTick = false; app.liveLevel = 0 }
        }
    }

    // MARK: Sub header

    private var subHeader: some View {
        HStack(spacing: 8) {
            Text(app.liveStatus == .completed ? app.t("live.takeLabel") : app.t("live.new"))
                .font(app.font(13, .semibold)).foregroundStyle(theme.text)
            Spacer()
            // Input device
            HStack(spacing: 6) {
                CarbonIcon(name: "mic", size: 12.5).foregroundStyle(theme.text2)
                Text(inputName).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
            }
            .padding(.horizontal, 8).frame(height: 28)
            .help(app.t("settings.inputDevice"))

            // Spoken language
            Menu {
                ForEach(app.liveLanguageChoices(), id: \.id) { c in
                    Button { app.liveLanguageOption = c.id } label: { Text("\(c.label) · \(c.sub)") }
                }
            } label: {
                HStack(spacing: 6) {
                    CarbonIcon(name: "globe", size: 12.5).foregroundStyle(theme.text2)
                    Text(languageLabel).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                    CarbonIcon(name: "chevron.down", size: 9).foregroundStyle(theme.text3)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(active)
            .help(app.t("settings.spokenLanguage"))

            // Quality
            Menu {
                ForEach([QualityMode.fast, .balanced, .accurate], id: \.self) { q in
                    Button { app.liveQuality = q } label: { Text(qualityTitle(q)) }
                }
            } label: {
                HStack(spacing: 6) {
                    CarbonIcon(name: "bolt.fill", size: 12).foregroundStyle(theme.text2)
                    Text(app.qualityName(app.liveQuality)).font(app.font(12.5)).foregroundStyle(theme.text2)
                    CarbonIcon(name: "chevron.down", size: 9).foregroundStyle(theme.text3)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(active)
            .help(app.t("live.quality"))

            Button { app.settingsSection = .recording; app.go(.settings) } label: { CarbonIcon(name: "gearshape", size: 14) }
                .buttonStyle(CarbonIconButtonStyle())
                .help(app.t("live.recordingSettings"))
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
    }

    private var languageLabel: String {
        switch app.liveLanguageOption {
        case "fa": return "فارسی"
        case "en": return "English"
        default: return app.t("live.auto")
        }
    }
    private func qualityTitle(_ q: QualityMode) -> String { app.qualityName(q) }

    // MARK: Idle

    private var idlePrompt: some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.accentSoft).frame(width: 60, height: 60)
                CarbonIcon(name: "mic", size: 24, weight: .regular).foregroundStyle(theme.accentText)
            }
            .padding(.bottom, 18)
            Text(app.t("live.promptTitle")).font(app.font(18, .semibold)).foregroundStyle(theme.text).padding(.bottom, 8)
            Text(app.t("live.promptBody")).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 400).padding(.bottom, 20)
            HStack(spacing: 18) {
                metaItem("globe", "فارسی · Persian v2")
                metaItem("mic", inputName)
                metaItem("checkmark.circle", app.t("models.offlineReady"))
            }
            .padding(.bottom, 22)
            Button {
                app.beginNewLiveRecording()
            } label: {
                HStack(spacing: 7) { CarbonIcon(name: "mic", size: 13); Text(app.t("live.start")).font(app.font(13, .semibold)) }
            }
            .buttonStyle(CarbonButtonStyle(variant: .primary))
            .disabled(app.modelsProvisioning)
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func metaItem(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            CarbonIcon(name: icon, size: 12).foregroundStyle(theme.text3)
            Text(text).font(app.font(12)).foregroundStyle(theme.text2).lineLimit(1)
        }
    }

    private func problemView(title: String, body: String, icon: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(icon == "mic.slash" ? theme.redSoft : theme.amberSoft).frame(width: 60, height: 60)
                CarbonIcon(name: icon, size: 24, weight: .regular).foregroundStyle(icon == "mic.slash" ? theme.red : theme.amber)
            }
            .padding(.bottom, 18)
            Text(title).font(app.font(17, .semibold)).foregroundStyle(theme.text).padding(.bottom, 8)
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
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: app.isRTL ? .trailing : .leading)
                                .textSelection(.enabled)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        if !app.livePartial.isEmpty {
                            Text(wordsJoined(app.livePartial.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) }))
                                .font(app.font(21))
                                .foregroundStyle(theme.text3)
                                .lineSpacing(9)
                                .frame(maxWidth: .infinity, alignment: app.isRTL ? .trailing : .leading)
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
                    if autoScroll { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("live-bottom", anchor: .bottom) } }
                }
                .onChange(of: app.livePartial.first?.text) { _, _ in
                    if autoScroll { proxy.scrollTo("live-bottom", anchor: .bottom) }
                }
            }
            .overlay(alignment: .top) {
                if status == .paused {
                    Text(app.t("live.pausedNote")).font(app.font(12)).foregroundStyle(theme.text2)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(theme.amberSoft)).padding(.top, 8)
                }
            }
        }
    }

    private var completedBanner: some View {
        HStack(spacing: 10) {
            StatusDot(color: theme.green)
            Text(app.t("live.completed")).font(app.font(13, .medium)).foregroundStyle(theme.text)
            Text(app.liveSavedProjectID == nil ? app.t("live.unsaved") : app.t("live.savedAt")).font(app.font(12)).foregroundStyle(theme.text2)
            Spacer()
            if app.liveSavedProjectID == nil {
                Button(app.t("live.discard")) { app.discardLiveTake() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button(app.t("live.save")) { _ = app.saveLiveTake() }.buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            }
            Button(app.t("live.openStudio")) { app.openLiveInStudio() }.buttonStyle(CarbonButtonStyle(variant: app.liveSavedProjectID == nil ? .secondary : .primary, compact: true))
            Button(app.t("live.new")) { app.resetLiveState() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
        }
        .padding(.horizontal, 20).frame(height: 44)
        .background(theme.greenSoft.opacity(0.6))
        .overlay(alignment: .bottom) { Hairline() }
    }

    // MARK: Transport

    private var shownLevels: [Float] { active || status == .completed ? levels : [] }

    private var transport: some View {
        VStack(spacing: 0) {
            Hairline()
            WaveformView(seed: 11, bars: 90, progress: nil, live: status == .listening ? shownLevels : nil)
                .frame(height: 34)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .opacity(status == .ready ? 0.55 : 1)
            Hairline()
            HStack(spacing: 12) {
                // Status
                HStack(spacing: 8) {
                    StatusDot(color: statusColor)
                    Text(statusText).font(app.font(12.5, .medium)).foregroundStyle(theme.text2).lineLimit(1)
                    Text(formatClock(app.liveElapsed)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(theme.text)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Big button + secondary control
                HStack(spacing: 10) {
                    if status == .listening {
                        Button { app.pauseLive() } label: { CarbonIcon(name: "pause.fill", size: 13) }
                            .buttonStyle(CarbonIconButtonStyle(size: 34))
                            .help(app.t("live.pause"))
                    } else if status == .paused {
                        Button { app.resumeLive() } label: { CarbonIcon(name: "play.fill", size: 13) }
                            .buttonStyle(CarbonIconButtonStyle(size: 34))
                            .help(app.t("live.resume"))
                    }
                    Button { primaryTransport() } label: {
                        ZStack {
                            Circle().fill(bigButtonColor).frame(width: 54, height: 54)
                                .shadow(color: bigButtonColor.opacity(0.35), radius: 10, y: 4)
                            CarbonIcon(name: bigButtonIcon, size: 20, weight: .semibold).foregroundStyle(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(status == .processing || status == .starting)
                    .help(bigButtonHelp)
                    .accessibilityLabel(bigButtonHelp)
                }
                .frame(maxWidth: .infinity)

                // Right controls
                HStack(spacing: 14) {
                    HStack(spacing: 7) {
                        Text(app.t("live.autoScroll")).font(app.font(12.5)).foregroundStyle(theme.text2)
                        Toggle("", isOn: _autoScroll.projectedValue).toggleStyle(CarbonToggleStyle()).controlSize(.mini).scaleEffect(0.82).frame(width: 32)
                    }
                    Text("\(app.num(app.liveCommitted.filter { !$0.isBreakToken }.count)) \(app.t("live.wordsLive"))")
                        .font(app.font(12.5)).foregroundStyle(theme.text2).monospacedDigit().lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 20)
            .frame(height: 64)
        }
        .background(theme.sidebar.opacity(0.45))
    }

    private var statusColor: Color {
        switch status {
        case .listening: return theme.accent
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

    private var bigButtonColor: Color {
        switch status {
        case .listening, .processing: return theme.record
        case .paused: return theme.accent
        default: return theme.accent
        }
    }
    private var bigButtonIcon: String {
        switch status {
        case .listening, .paused, .processing: return "stop.fill"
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
            app.liveLanguageOption = app.liveLanguageOption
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

    // MARK: Level timer

    private func startLevelTimer() {
        guard levelTimer == nil else { return }
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { _ in
            Task { @MainActor in
                guard app.liveStatus == .listening else { return }
                let l = max(0.02, min(1.0, app.liveLevel * 3.2))
                levels.removeFirst()
                levels.append(Float(l) * (0.75 + 0.25 * Float.random(in: 0...1)))
            }
        }
    }
}
