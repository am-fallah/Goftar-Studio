// Carbon · Audio & Video: import queue, track selection, real decoding and transcription progress.
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import GoftarKit

struct MediaView: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _dropActive = SwiftUI.State<Bool>(initialValue: false)
    private var dropActive: Bool {
        get { _dropActive.wrappedValue }
        nonmutating set { _dropActive.wrappedValue = newValue }
    }

    private var finishedCount: Int { app.jobs.filter { $0.status == .done || $0.status == .failed || $0.status == .cancelled }.count }

    var body: some View {
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("media.title")) {
                if !app.jobs.isEmpty {
                    if finishedCount > 0 {
                        Button(app.t("media.clearDone")) { clearFinished() }
                            .buttonStyle(CarbonButtonStyle(variant: .ghost, compact: true))
                    }
                    Button { app.importPanel() } label: {
                        HStack(spacing: 6) { CarbonIcon(name: "plus", size: 11, weight: .semibold); Text(app.t("media.add")) }
                    }
                    .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                }
            }
            if app.jobs.isEmpty { emptyQueue } else { queue }
        }
        .background(theme.content)
        .overlay {
            if dropActive {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.content.opacity(0.94))
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    Label(app.t("media.dropActive"), systemImage: "plus.circle.fill")
                        .font(app.font(18, .semibold)).foregroundStyle(theme.accentText)
                }
                .padding(16).allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(app.reduceMotion ? nil : .easeOut(duration: 0.13), value: dropActive)
        .onDrop(of: [.fileURL], isTargeted: _dropActive.projectedValue) { providers in handleDrop(providers) }
    }

    private func clearFinished() {
        app.jobs.removeAll { $0.status == .done || $0.status == .failed || $0.status == .cancelled }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                if let url = url {
                    Task { @MainActor in app.addMediaURLs([url]) }
                }
            }
        }
        return accepted
    }

    // MARK: Empty

    private var emptyQueue: some View {
        EmptyWorkspace(art: .mediaImport, title: app.t("media.dropTitle"), detail: app.t("media.noMediaBody")) {
            VStack(spacing: 17) {
                SpeechControls()
                Button { app.importPanel() } label: {
                    HStack(spacing: 7) {
                        CarbonIcon(name: "folder", size: 14)
                        Text(app.t("media.choose")).font(app.font(14, .semibold))
                    }
                    .padding(.horizontal, 8).frame(minHeight: 22)
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary))
                .help(app.t("media.formats"))
                Text(app.t("media.formats")).font(app.font(12)).foregroundStyle(theme.text3)
                    .multilineTextAlignment(.center).frame(maxWidth: 420)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private var queue: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(app.t("media.queue")).font(app.font(15, .semibold)).foregroundStyle(theme.text)
                Text(app.num(app.jobs.count)).font(app.font(13)).foregroundStyle(theme.text3)
                Spacer(minLength: 4)
                Text(app.t("media.forNext")).font(app.font(12)).foregroundStyle(theme.text2)
                SpeechControls()
            }
            .padding(.horizontal, 24).frame(height: 66)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(app.jobs) { job in
                        JobCard(job: job)
                        Hairline().padding(.leading, 62)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 20)
            }
            if app.jobs.contains(where: { $0.status == .done }) {
                Hairline()
                Text(app.t("media.emptyQueue")).font(app.font(12)).foregroundStyle(theme.text2)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22).frame(height: 36)
            }
        }
        .frame(maxWidth: 1080)
        .frame(maxWidth: .infinity)
    }
}

private struct JobCard: View {
    let job: MediaJob
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _hovering = SwiftUI.State<Bool>(initialValue: false)
    private var hovering: Bool {
        get { _hovering.wrappedValue }
        nonmutating set { _hovering.wrappedValue = newValue }
    }

    private var isVideo: Bool { job.kind == .video }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.control).frame(width: 36, height: 36)
                CarbonIcon(name: isVideo ? "film" : "waveform", size: 15).foregroundStyle(job.status.isActive ? theme.accentText : theme.text2)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(job.name)
                    .font(app.font(13.5, .semibold)).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
                metaRow
                statusArea
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions.fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(hovering ? theme.hover : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if job.status == .choosing {
                Menu(app.t("media.track")) {
                    ForEach(job.streams) { s in
                        Button { app.setJobStream(job.id, stream: s) } label: { Text(trackLabel(s) + (job.selectedStreamID == s.id ? " ✓" : "")) }.disabled(!s.decodable)
                    }
                }
            }
            if let id = job.projectID, app.projects.contains(where: { $0.id == id }) { Button(app.t("media.openTranscript")) { app.openJobTranscript(job.id) } }
            if job.status == .cancelled || job.status == .failed { Button(app.t("media.retry")) { app.retryJob(job.id) } }
            Button(app.t("common.copy")) { copyDetails() }
            Divider()
            Button(app.t("media.removeFile"), role: .destructive) { app.removeJob(job.id) }
        }
    }

    private func trackLabel(_ s: AudioStreamInfo) -> String {
        var parts = ["\(app.t("media.trackN")) \(app.num(s.audioIndex))"]
        let language = trackLanguage(s)
        if let t = s.title, !t.isEmpty, t != language { parts.append(t) }
        if let language { parts.append(language) }
        parts.append(s.codec.uppercased()); parts.append(app.t("media.channels", ["n": app.num(s.channels)]))
        return parts.joined(separator: " · ")
    }

    private func trackLanguage(_ stream: AudioStreamInfo) -> String? {
        guard let code = stream.language, !code.isEmpty, code != "und" else { return nil }
        return Locale(identifier: app.settings.uiLanguage.localeIdentifier).localizedString(forLanguageCode: code) ?? code
    }

    private var selectedTrack: String {
        guard let stream = job.streams.first(where: { $0.id == job.selectedStreamID }) else { return app.t("media.track") }
        var label = app.t("media.trackN") + " " + app.num(stream.audioIndex)
        if let language = trackLanguage(stream) { label += " · " + language }
        return label
    }

    private func copyDetails() {
        var lines = ["\(app.t("app.name")) \(AppInfo.version)", "\(app.t("media.title")): \(job.name)", "Status: \(job.status.rawValue)", "Container: \(job.container)"]
        if let d = job.duration { lines.append("Duration: \(formatClock(d, hours: true))") }
        if let e = job.displayError { lines.append("Error: \(e)") }
        app.transcriptPasteboard.clearContents()
        app.transcriptPasteboard.setString(lines.joined(separator: "\n"), forType: .string)
        app.showToast(app.t("common.copied"))
    }

    private var containerBadge: some View {
        Text(job.container).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(theme.text2)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(theme.control))
    }

    private var languageText: String {
        if let lang = job.language, !lang.isEmpty { return languageName(lang) }
        return job.autoDetect ? app.t("live.auto") : languageName(Catalog.shared.model(job.modelId)?.langs.first?.code ?? "fa")
    }

    private var metaRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                containerBadge
                Text(languageText).lineLimit(1)
                dot
                Text(app.qualityName(job.quality)).lineLimit(1)
                if let d = job.duration {
                    dot
                    Text(app.num(formatClock(d, hours: d >= 3600)))
                }
                if job.size > 0 {
                    dot
                    Text(app.num(job.size < 1_000 ? "\(job.size) B" : job.size < 1_000_000 ? String(format: "%.0f KB", Double(job.size) / 1000) : formatSizeMB(job.size)))
                }
                if job.words > 0 {
                    dot
                    Text(app.t(job.words == 1 ? "live.oneWord" : "live.wordCount", ["n": app.num(job.words)]))
                }
                if job.streams.count > 1 {
                    if let s = job.streams.first(where: { $0.id == job.selectedStreamID }), job.status != .choosing {
                        dot
                        Text(app.t("media.trackN") + " " + app.num(s.audioIndex)).lineLimit(1)
                    }
                }
            }
            HStack(spacing: 6) {
                containerBadge
                Text(languageText).lineLimit(1)
                if let d = job.duration {
                    dot
                    Text(app.num(formatClock(d, hours: d >= 3600)))
                }
                if job.words > 0 {
                    dot
                    Text("\(app.num(job.words)) \(app.t("common.words"))")
                }
            }
            HStack(spacing: 6) {
                containerBadge
                Text(languageText).lineLimit(1)
            }
        }
        .font(app.font(12))
        .foregroundStyle(theme.text2)
    }

    private var dot: some View { Text("·").foregroundStyle(theme.text3) }

    private func languageName(_ code: String) -> String {
        if let l = Catalog.shared.models.flatMap({ $0.langs }).first(where: { $0.code == code }) {
            if app.isRTL { return Locale(identifier: "fa_IR").localizedString(forLanguageCode: l.code) ?? l.native }
            return l.en
        }
        return code
    }

    @ViewBuilder private var statusArea: some View {
        switch job.status {
        case .queued, .choosing:
            Text(app.t(job.status.key)).font(app.font(12)).foregroundStyle(theme.text2)
        case .decoding, .detecting, .transcribing:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.t(job.status.key)).font(app.font(12, .medium)).foregroundStyle(theme.accentText)

                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.control).frame(height: 5)
                        Capsule().fill(theme.accent).frame(width: max(5, geo.size.width * CGFloat(min(1, max(0, job.progress)))), height: 5)
                    }
                }
                .frame(height: 5)
                .frame(maxWidth: 520)
                HStack(spacing: 4) {
                    Text(app.num("\(Int(job.progress * 100))%"))
                    if job.eta > 0 && job.status == .transcribing {
                        dot
                        Text("\(app.t("media.eta")) \(app.num(formatClock(job.eta)))")
                    }
                }
                .font(app.font(11.5)).foregroundStyle(theme.text3).monospacedDigit()
            }
            .padding(.top, 2)
        case .done:
            if isVideo && job.usedFFmpeg {
                Text(app.t("media.audioOnly")).font(app.font(12)).foregroundStyle(theme.text2)
            }
        case .failed:
            HStack(spacing: 5) {
                CarbonIcon(name: "exclamationmark.triangle", size: 11.5).foregroundStyle(theme.red)
                Text(job.displayError ?? app.t("media.failed")).font(app.font(12)).foregroundStyle(theme.red).lineLimit(2)
            }
            .padding(.top, 1)
        case .cancelled:
            HStack(spacing: 5) {
                CarbonIcon(name: "info.circle", size: 11.5).foregroundStyle(theme.amber)
                Text(app.t("media.cancelled")).font(app.font(12)).foregroundStyle(theme.text2)
            }
            .padding(.top, 1)
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 6) {
            switch job.status {
            case .queued, .choosing:
                if job.status == .choosing {
                    InputMenu(icon: "waveform", label: app.t("media.track"), value: selectedTrack, limit: 134) {
                        ForEach(job.streams) { stream in
                            Button { app.setJobStream(job.id, stream: stream) } label: {
                                Text(trackLabel(stream) + (job.selectedStreamID == stream.id ? " ✓" : ""))
                            }.disabled(!stream.decodable)
                        }
                    }
                    Button(app.t("media.transcribe")) { app.confirmTrack(job.id) }
                        .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
                        .disabled(!job.streams.contains { $0.id == job.selectedStreamID && $0.decodable })
                }
                Button { app.removeJob(job.id) } label: { CarbonIcon(name: "trash", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle()).help(app.t("media.removeFile"))
            case .decoding, .detecting, .transcribing:
                Button { app.cancelJob(job.id) } label: { CarbonIcon(name: "xmark", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle()).help(app.t("media.cancelJob"))
            case .done:
                CarbonIcon(name: "checkmark.circle.fill", size: 14).foregroundStyle(theme.green).accessibilityLabel(app.t("media.done"))
                if let id = job.projectID, app.projects.contains(where: { $0.id == id }) {
                    Button(app.t("media.openTranscript")) { app.openJobTranscript(job.id) }
                        .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                }
                Button { app.removeJob(job.id) } label: { CarbonIcon(name: "xmark", size: 12) }
                    .buttonStyle(CarbonIconButtonStyle(size: 24)).help(app.t("media.removeFile"))
            case .failed, .cancelled:
                Button(app.t("media.retry")) { app.retryJob(job.id) }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                Button { app.removeJob(job.id) } label: { CarbonIcon(name: "trash", size: 13) }
                    .buttonStyle(CarbonIconButtonStyle()).help(app.t("media.removeFile"))
            }
        }
    }
}
