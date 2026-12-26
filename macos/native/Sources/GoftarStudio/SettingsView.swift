// Carbon · Settings: general, appearance, recording, transcription, languages, editor, subtitles,
// performance, storage, privacy, diagnostics and about. Every control persists real state.
import SwiftUI
import AppKit
import AVFoundation
import GoftarKit

struct SettingsView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("settings.title")) {
                Text(app.t("settings.\(app.settingsSection.rawValue)")).font(app.font(12)).foregroundStyle(theme.text3)
            }
            HStack(spacing: 0) {
                sectionList
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.t("settings.\(app.settingsSection.rawValue)"))
                            .font(app.font(22, .semibold)).foregroundStyle(theme.text).padding(.bottom, 4)
                        Text(app.t("settings.desc.\(app.settingsSection.rawValue)"))
                            .font(app.font(13)).foregroundStyle(theme.text2).padding(.bottom, 18)
                        sectionContent
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 24)
                    .padding(.top, 28)
                    .padding(.bottom, 48)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(theme.content)
        .onAppear { app.refreshInputDevices() }
    }

    private var sectionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases) { s in
                let selected = app.settingsSection == s
                Button { app.settingsSection = s } label: {
                    HStack(spacing: 9) {
                        CarbonIcon(name: s.icon, size: 13.5, weight: selected ? .semibold : .regular).foregroundStyle(selected ? theme.accentText : theme.text2)
                        Text(app.t("settings.\(s.rawValue)")).font(app.font(13, selected ? .semibold : .regular)).foregroundStyle(selected ? theme.accentText : theme.text).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? theme.accentSoft : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .frame(width: 190)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(theme.hairline).frame(width: 1) }
    }

    @ViewBuilder private var sectionContent: some View {
        switch app.settingsSection {
        case .general: generalSection
        case .appearance: appearanceSection
        case .recording: recordingSection
        case .transcription: transcriptionSection
        case .languages: languagesSection
        case .editor: editorSection
        case .subtitles: subtitlesSection
        case .performance: performanceSection
        case .storage: storageSection
        case .privacy: privacySection
        case .diagnostics: diagnosticsSection
        case .about: AboutContent(embedded: true)
        }
    }

    private func binding<T>(_ kp: WritableKeyPath<AppSettings, T>) -> Binding<T> { app.binding(kp) }

    // MARK: General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    Text(app.t("settings.startScreen")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    Picker("", selection: Binding(get: { UserDefaults.standard.string(forKey: "goftar.startScreen") ?? "live" }, set: { UserDefaults.standard.set($0, forKey: "goftar.startScreen") })) {
                        Text(app.t("nav.live")).tag("live")
                        Text(app.t("nav.media")).tag("media")
                        Text(app.t("nav.library")).tag("library")
                        Text(app.t("nav.models")).tag("models")
                    }
                    .labelsHidden().frame(width: 190)
                }
                .padding(.horizontal, 14).frame(height: 42)
                RowDivider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.tOr("settings.uiLanguage", "Interface language", "زبان رابط کاربری")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                        Text(app.tOr("settings.uiLanguageNote", "Applies immediately across the app, including right-to-left layout for Persian.", "بلافاصله در سراسر برنامه اعمال می‌شود؛ فارسی چیدمان راست‌به‌چپ دارد.")).font(app.font(11.5)).foregroundStyle(theme.text2)
                    }
                    Spacer()
                    CarbonSegmented(options: [(UILanguage.en, "English"), (UILanguage.fa, "فارسی")], selection: binding(\.uiLanguage))
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.autosave"), subtitle: app.t("settings.autosaveNote"), isOn: binding(\.autosave))
                RowDivider()
                SettingsToggleRow(title: app.t("settings.persianDigits"), isOn: binding(\.persianDigits))
            }
        }
    }

    // MARK: Appearance

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    Text(app.t("settings.theme")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    CarbonSegmented(options: [(ThemeMode.system, app.t("settings.system")), (.light, app.t("settings.light")), (.dark, app.t("settings.dark"))], selection: binding(\.theme))
                }
                .padding(.horizontal, 14).frame(height: 46)
                RowDivider()
                HStack {
                    Text(app.t("settings.accent")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    HStack(spacing: 8) {
                        ForEach(AccentChoice.allCases, id: \.self) { a in
                            let c = Theme(scheme: theme.scheme, accentChoice: a).accent
                            Button { app.applySettings { $0.accent = a } } label: {
                                ZStack {
                                    Circle().fill(c).frame(width: 22, height: 22)
                                    if app.settings.accent == a {
                                        Circle().strokeBorder(theme.raised, lineWidth: 2).frame(width: 16, height: 16)
                                        Circle().strokeBorder(c, lineWidth: 2).frame(width: 28, height: 28)
                                    }
                                }
                                .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.plain)
                            .help(app.t("accent.\(a.rawValue)"))
                            .accessibilityLabel(app.t("accent.\(a.rawValue)"))
                        }
                    }
                }
                .padding(.horizontal, 14).frame(height: 46)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.reduceMotion"), subtitle: app.t("settings.reduceMotionNote"), isOn: binding(\.reduceMotion))
                RowDivider()
                SettingsToggleRow(title: app.t("settings.persianDigits"), subtitle: app.tOr("settings.persianDigitsNote", "Shows counts, durations and cue times with Persian digits.", "شمارش‌ها، مدت‌ها و زمان زیرنویس‌ها را با ارقام فارسی نشان می‌دهد."), isOn: binding(\.persianDigits))
            }
        }
    }

    // MARK: Recording

    private var recordingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.t("settings.inputDevice")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                        Text(app.inputDeviceName).font(app.font(11.5)).foregroundStyle(theme.text2).lineLimit(1).truncationMode(.tail)
                    }
                    Spacer(minLength: 8)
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
                            CarbonIcon(name: "mic", size: 12).foregroundStyle(theme.text2)
                            Text(app.inputDeviceLabel).font(app.font(12.5)).foregroundStyle(theme.text2).lineLimit(1)
                            CarbonIcon(name: "chevron.down", size: 8.5).foregroundStyle(theme.text3)
                        }
                        .padding(.horizontal, 9).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).fill(theme.raised))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(theme.hairline, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(app.inputDevices.isEmpty)
                    .help(app.t("settings.inputDevice"))
                    Button(app.tOr("settings.openSound", "Sound Settings…", "تنظیمات صدا…")) {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") { NSWorkspace.shared.open(u) }
                    }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                }
                .padding(.horizontal, 14).frame(height: 48)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.lowCpuLive"), subtitle: app.tOr("settings.lowCpuLiveNote", "Uses a lighter live decoding mode while you record.", "هنگام ضبط از حالت سبک‌تر رونویسی زنده استفاده می‌کند."), isOn: binding(\.liveLowCpu))
                RowDivider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.t("live.quality")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                        Text(app.t("settings.defaultQuality")).font(app.font(11.5)).foregroundStyle(theme.text2)
                    }
                    Spacer()
                    CarbonSegmented(options: [(QualityMode.fast, app.t("quality.fast")), (.balanced, app.t("quality.balanced")), (.accurate, app.t("quality.accurate"))], selection: Binding(get: { app.liveQuality }, set: { app.liveQuality = $0 }))
                }
                .padding(.horizontal, 14).frame(height: 48)
            }
        }
    }

    // MARK: Transcription

    private var transcriptionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    Text(app.t("settings.defaultQuality")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    CarbonSegmented(options: [(QualityMode.fast, app.t("quality.fast")), (.balanced, app.t("quality.balanced")), (.accurate, app.t("quality.accurate"))], selection: binding(\.defaultQuality))
                }
                .padding(.horizontal, 14).frame(height: 46)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.autoDetect"), subtitle: app.tOr("settings.autoDetectNote", "Runs TinyLID on the first 30 seconds to pick the matching installed pack.", "TinyLID را روی ۳۰ ثانیه اول اجرا می‌کند تا بسته نصب‌شده مناسب انتخاب شود."), isOn: binding(\.autoDetectLanguage))
                RowDivider()
                HStack {
                    Text(app.t("settings.paragraphs")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    Pill(text: app.t("settings.on"), tint: theme.green)
                }
                .padding(.horizontal, 14).frame(height: 42)
                RowDivider()
                HStack {
                    Text(app.t("settings.keepPartial")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    Pill(text: app.t("settings.on"), tint: theme.green)
                }
                .padding(.horizontal, 14).frame(height: 42)
            }
        }
    }

    // MARK: Languages

    private var languagesSection: some View {
        let langs = app.installedModels.flatMap { $0.model?.langs ?? [] }
        return VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                ForEach(Array(langs.enumerated()), id: \.element.code) { i, l in
                    if i > 0 { RowDivider() }
                    HStack(spacing: 10) {
                        CarbonIcon(name: "globe", size: 13).foregroundStyle(theme.text2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.native).font(app.font(13, .medium)).foregroundStyle(theme.text)
                            Text("\(l.en) · \(l.code)").font(app.font(11.5)).foregroundStyle(theme.text2)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(get: { app.settings.preferredLanguages.contains(l.code) }, set: { on in
                            app.applySettings { s in
                                if on { if !s.preferredLanguages.contains(l.code) { s.preferredLanguages.append(l.code) } }
                                else { s.preferredLanguages.removeAll { $0 == l.code } }
                            }
                        })).toggleStyle(CarbonToggleStyle())
                    }
                    .padding(.horizontal, 14).frame(height: 44)
                }
            }
            Text(app.t("settings.preferredHint")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Editor

    private var editorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack(spacing: 12) {
                    Text(app.t("settings.textSize")).font(app.font(13, .medium)).foregroundStyle(theme.text).frame(width: 150, alignment: .leading)
                    Slider(value: binding(\.editorFontSize), in: 13...26, step: 1)
                    Text(app.num("\(Int(app.settings.editorFontSize)) pt")).font(.system(size: 12.5, weight: .medium).monospacedDigit()).foregroundStyle(theme.text2).frame(width: 46, alignment: .trailing)
                }
                .padding(.horizontal, 14).frame(height: 46)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.timestamps"), isOn: binding(\.showTimestamps))
                RowDivider()
                SettingsToggleRow(title: app.t("settings.markEdits"), subtitle: app.tOr("settings.markEditsNote", "Shows the untouched engine text under edited paragraphs.", "متن دست‌نخورده موتور را زیر پاراگراف‌های ویرایش‌شده نشان می‌دهد."), isOn: binding(\.markEdits))
                RowDivider()
                SettingsToggleRow(title: app.t("settings.autosave"), subtitle: app.t("settings.autosaveNote"), isOn: binding(\.autosave))
                RowDivider()
                SettingsToggleRow(title: app.t("settings.persianDigits"), isOn: binding(\.persianDigits))
            }
        }
    }

    // MARK: Subtitles

    private var subtitlesSection: some View {
        let s = app.settings.cueSettings
        return VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                StepperRow(label: app.t("settings.maxChars"), value: Double(s.maxChars), range: 16...84, step: 2) { v in app.applySettings { $0.maxChars = Int(v) } }
                RowDivider()
                StepperRow(label: app.t("settings.maxDur"), value: s.maxDuration, range: 2...12, step: 0.5, format: "%.1f") { v in app.applySettings { $0.maxDuration = v } }
                RowDivider()
                StepperRow(label: app.tOr("settings.minDur", "Minimum cue duration", "حداقل مدت زیرنویس"), value: s.minDuration, range: 0.4...2.0, step: 0.1, format: "%.1f") { v in app.applySettings { $0.minDuration = v } }
                RowDivider()
                StepperRow(label: app.t("settings.pauseBreak"), value: s.hold, range: 0...1.5, step: 0.05, format: "%.2f") { v in app.applySettings { $0.cueHold = v } }
                RowDivider()
                HStack {
                    Text(app.t("settings.defaultFormat")).font(app.font(12.5)).foregroundStyle(theme.text2)
                    Spacer()
                    Picker("", selection: binding(\.defaultExportFormat)) {
                        ForEach(ExportFormat.allCases, id: \.self) { f in Text(app.t(f.titleKey)).tag(f) }
                    }
                    .labelsHidden().frame(width: 170)
                }
                .padding(.horizontal, 14).frame(height: 42)
            }
            Text(app.tOr("settings.subtitlesNote", "New transcripts use these cue defaults. Existing projects keep their own cue settings until you reset to automatic.", "رونوشت‌های جدید از این پیش‌فرض‌ها استفاده می‌کنند. پروژه‌های موجود تنظیمات خود را تا بازنشانی خودکار نگه می‌دارند."))
                .font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Performance

    private var performanceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                HStack {
                    Text(app.t("settings.threads")).font(app.font(13, .medium)).foregroundStyle(theme.text)
                    Spacer()
                    CarbonSegmented(options: [(true, "\(app.t("settings.threadsAuto")) · \(app.num(Int(SystemInfo.performanceCores)))"), (false, app.num(1))], selection: binding(\.useThreads))
                }
                .padding(.horizontal, 14).frame(height: 46)
                RowDivider()
                SettingsToggleRow(title: app.t("settings.keepModel"), isOn: binding(\.keepModelLoaded))
                RowDivider()
                StepperRow(label: app.tOr("settings.maxLoaded", "Models kept in memory", "مدل‌های نگه‌داشته‌شده در حافظه"), value: Double(app.settings.maxLoadedModels), range: 1...3, step: 1) { v in app.applySettings { $0.maxLoadedModels = Int(v) } }
                RowDivider()
                SettingsToggleRow(title: app.t("settings.lowCpuLive"), isOn: binding(\.liveLowCpu))
                RowDivider()
                SettingsToggleRow(title: app.tOr("settings.keepSource", "Keep imported media in the project folder", "نگه‌داشتن رسانه واردشده در پوشه پروژه"), subtitle: app.tOr("settings.keepSourceNote", "Copies imported files so transcripts keep working if the original is moved.", "فایل‌های واردشده را کپی می‌کند تا با جابه‌جایی فایل اصلی، رونوشت‌ها از کار نیفتند."), isOn: binding(\.keepSourceMedia))
            }
            Text(app.t("settings.threadsNote")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
            Button(app.tOr("settings.reloadEngine", "Apply thread changes now", "اعمال تغییرات رشته‌ها همین حالا")) {
                Task { await app.reloadEngineSettings() }
            }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).disabled(!app.canChangeModels)
        }
    }

    // MARK: Storage

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                InfoRow(label: app.t("settings.modelsSize"), value: app.num(formatSizeMB(app.storageModelsBytes)))
                RowDivider()
                InfoRow(label: app.t("settings.projectsSize"), value: app.num(formatSizeMB(app.storageProjectsBytes)))
                RowDivider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.t("settings.libraryLocation")).font(app.font(12.5)).foregroundStyle(theme.text2)
                    Text(AppPaths.supportDir.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(theme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 7)
            }
            HStack(spacing: 8) {
                Button(app.t("settings.showFolder")) { NSWorkspace.shared.open(AppPaths.supportDir) }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button(app.t("settings.exportAll")) { app.exportAllProjects() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).disabled(app.projects.isEmpty)
                Button(app.t("settings.clearCache")) { app.clearCaches() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true)).disabled(!app.canChangeModels)
            }
            Text(app.t("settings.clearCacheNote")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { app.refreshStorageStats() }
    }

    // MARK: Privacy

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            CarbonCard(padding: 16) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.greenSoft).frame(width: 38, height: 38)
                        CarbonIcon(name: "lock.shield", size: 17).foregroundStyle(theme.green)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.t("settings.privacyTitle")).font(app.font(14, .semibold)).foregroundStyle(theme.text)
                        Text(app.t("settings.privacyBody")).font(app.font(12.5)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            CarbonCard(padding: 16) {
                HStack(alignment: .top, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.accentSoft).frame(width: 38, height: 38)
                        CarbonIcon(name: "network", size: 17).foregroundStyle(theme.accentText)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(app.t("settings.networkTitle")).font(app.font(14, .semibold)).foregroundStyle(theme.text)
                        Text(app.t("settings.networkBody")).font(app.font(12.5)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true)
                        Text(app.tOr("settings.networkHosts", "Endpoints used only on your request: huggingface.co (model catalogue, pack downloads) and github.com (links opened in your browser).", "نشانی‌هایی که فقط با درخواست شما استفاده می‌شوند: huggingface.co (فهرست و دریافت بسته‌های مدل) و github.com (پیوندهایی که در مرورگر باز می‌شوند)."))
                            .font(app.font(11.5)).foregroundStyle(theme.text3).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: Diagnostics

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                InfoRow(label: app.t("settings.engine"), value: app.t("settings.engineVal"))
                RowDivider()
                InfoRow(label: app.t("settings.runtime"), value: "SwiftUI + AppKit · arm64")
                RowDivider()
                InfoRow(label: app.t("settings.macOS"), value: "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.patchVersion) · \(SystemInfo.machine)")
                RowDivider()
                InfoRow(label: app.t("models.installed"), value: app.num(app.installedModels.count))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(app.t("nav.sections")).hidden()
                Text(app.diagnosticReport.isEmpty ? "…" : app.diagnosticReport)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(theme.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .background(RoundedRectangle(cornerRadius: 10).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline, lineWidth: 1))
            HStack(spacing: 8) {
                Button(app.t("settings.copyReport")) { app.copyDiagnostics() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button(app.t("settings.exportDiag")) { app.exportDiagnostics() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button(app.t("models.checkUpdates")) { app.checkModelUpdates() }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
            }
            Text(app.t("settings.diagNote")).font(app.font(11.5)).foregroundStyle(theme.text3).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { Task { await app.refreshDiagnostics() } }
    }
}

// MARK: - About content (shared by Settings and About sheet)

struct AboutContent: View {
    var embedded: Bool = false
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 8) {
                AppLogo(size: embedded ? 64 : 84)
                Text("\(app.t("app.name")) \(app.t("app.edition"))").font(app.font(18, .semibold)).foregroundStyle(theme.text)
                Text("\(app.t("settings.versionVal")) · \(app.settings.uiLanguage == .fa ? "ساخت ۱" : "Build \(AppInfo.build)")").font(app.font(12)).foregroundStyle(theme.text2)
                Text(app.t("settings.appTagline")).font(app.font(12)).foregroundStyle(theme.text3)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)

            CarbonCard(padding: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.t("settings.developer")).font(app.font(11, .semibold)).foregroundStyle(theme.text3)
                    Text(AppInfo.developer).font(app.font(14, .semibold)).foregroundStyle(theme.text)
                    Text("\(app.t("settings.role")) · \(AppInfo.developerEmail)").font(app.font(12)).foregroundStyle(theme.text2).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            CarbonCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(app.t("settings.credits")).font(app.font(11, .semibold)).foregroundStyle(theme.text3)
                    Text(app.t("settings.creditsBody")).font(app.font(12)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true)
                    CreditRow(name: app.t("settings.engineLicence"), licence: "GPL-3.0-or-later")
                    CreditRow(name: "FFmpeg 9.1", licence: "LGPL-2.1-or-later")
                    CreditRow(name: app.t("settings.mitLicence"), licence: "MIT")
                    CreditRow(name: app.t("settings.fontLicence"), licence: "OFL-1.1")
                    HStack(spacing: 12) {
                        Link("github.com/dkaraush/tinyasr", destination: URL(string: AppInfo.upstreamRepo)!)
                        Text("·").foregroundStyle(theme.text3)
                        Link("huggingface.co/\(AppInfo.hfRepo)", destination: URL(string: "https://huggingface.co/\(AppInfo.hfRepo)")!)
                    }
                    .font(app.font(11.5)).foregroundStyle(theme.accentText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            CarbonCard(padding: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(app.t("settings.licence")).font(app.font(11, .semibold)).foregroundStyle(theme.text3)
                    Text(app.t("settings.licenceBody")).font(app.font(12)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true)
                    CreditRow(name: app.t("settings.licence"), licence: "GPL-3.0-or-later")
                    Button { app.showLicences = true } label: {
                        HStack(spacing: 6) { CarbonIcon(name: "doc.text", size: 12); Text(app.t("settings.viewLicences")) }
                    }.buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            CarbonCard(padding: 0) {
                VStack(spacing: 0) {
                    Text(app.t("settings.techDetails")).font(app.font(11, .semibold)).foregroundStyle(theme.text3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 4)
                    InfoRow(label: app.t("settings.version"), value: AppInfo.version)
                    RowDivider()
                    InfoRow(label: app.t("settings.buildRow"), value: AppInfo.build)
                    RowDivider()
                    InfoRow(label: app.t("settings.engine"), value: "TinyASR · API \(Int(tinyASRLibraryVersion())) · native arm64")
                    RowDivider()
                    InfoRow(label: app.t("settings.macOS"), value: "\(AppInfo.minimumSystem)+ · arm64")
                    RowDivider()
                    InfoRow(label: app.t("settings.sourceCode"), value: AppInfo.upstreamRepo.replacingOccurrences(of: "https://", with: ""))
                }
            }
        }
    }
}

private struct CreditRow: View {
    let name: String
    let licence: String
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        HStack {
            Text(name).font(.system(size: 12)).foregroundStyle(theme.text2)
            Spacer()
            Text(licence).font(.system(size: 11, design: .monospaced)).foregroundStyle(theme.text3)
        }
    }
}

extension AppState {
    var inputDeviceName: String {
        if let d = selectedInputDevice { return d.name }
        if let uid = settings.inputDeviceUID, !uid.isEmpty { return tOr("live.inputUnavailable", "Selected input unavailable", "ورودی انتخاب‌شده در دسترس نیست") }
        return AVCaptureDevice.default(for: .audio)?.localizedName ?? t("live.inputDefault")
    }
    func importAVFoundationIfNeeded() {}
    func reloadEngineSettings() async {
        // Applies thread/memory changes by reloading the packs that are already resident.
        guard canChangeModels else { return }
        reloadingModels = true
        defer { reloadingModels = false }
        let ids = engine.loadedModelIDs()
        await engine.unloadAll()
        do {
            for id in ids { _ = try await engine.loadModel(id) }
            showToast(t("studio.saved"))
        } catch { errorMessage = error.localizedDescription }
        engineLoaded = engine.loadedModelIDs()
        await refreshDiagnostics()
    }
    func exportAllProjects() {
        let panel = NSOpenPanel()
        panel.title = t("settings.exportAll")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = t("common.export")
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        do {
            try AppPaths.ensure()
            for p in projects {
                var o = exportOptions(format: .json); o.includeWords = true; o.original = false
                let json = Exporters.render(p, o)
                try json.write(to: dir.appendingPathComponent(Exporters.defaultBaseName(p) + ".json"), atomically: true, encoding: .utf8)
                var s = ExportOptions(); s.format = .srt; s.original = false
                try Exporters.render(p, s).write(to: dir.appendingPathComponent(Exporters.defaultBaseName(p) + ".srt"), atomically: true, encoding: .utf8)
            }
            showToast(tOr("settings.exportAllDone", "Exported \(projects.count) projects", "\(projects.count) پروژه صادر شد"))
        } catch { errorMessage = error.localizedDescription }
    }
}
