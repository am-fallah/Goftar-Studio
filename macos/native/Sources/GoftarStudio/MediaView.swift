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

    private var activeCount: Int { app.activeJobCount }
    private var finishedCount: Int { app.jobs.filter { $0.status == .done || $0.status == .failed || $0.status == .cancelled }.count }

    var body: some View {
        VStack(spacing: 0) {
            ScreenTopBar(title: app.t("media.title")) {
                Button(app.t("media.clearDone")) { clearFinished() }
                    .buttonStyle(CarbonButtonStyle(variant: .ghost, compact: true))
                    .disabled(finishedCount == 0)
                Button {
                    app.importPanel()
                } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "plus", size: 11, weight: .semibold); Text(app.t("media.choose")) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary, compact: true))
            }
            if app.jobs.isEmpty { emptyQueue } else { queue }
        }
        .background(theme.content)
        .overlay {
            if dropActive {
                RoundedRectangle(cornerRadius: 14).strokeBorder(theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .background(RoundedRectangle(cornerRadius: 14).fill(theme.accentSoft.opacity(0.35)))
                    .overlay(Text(app.t("media.dropActive")).font(app.font(15, .semibold)).foregroundStyle(theme.accentText))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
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
        VStack(spacing: 0) {
            Spacer(minLength: 16)
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(theme.accentSoft).frame(width: 58, height: 58)
                    CarbonIcon(name: "arrow.down.doc", size: 23, weight: .regular).foregroundStyle(theme.accentText)
                }
                .padding(.bottom, 16)
                Text(app.t("media.dropTitle")).font(app.font(18, .semibold)).foregroundStyle(theme.text).multilineTextAlignment(.center).padding(.bottom, 7)
                Text(app.t("media.noMediaBody")).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                Text(app.t("media.formats")).font(app.font(11.5)).foregroundStyle(theme.text3).multilineTextAlignment(.center).frame(maxWidth: 460).fixedSize(horizontal: false, vertical: true).padding(.bottom, 18)
                Button {
                    app.importPanel()
                } label: {
                    HStack(spacing: 6) { CarbonIcon(name: "folder", size: 13); Text(app.t("media.choose")).font(app.font(13, .semibold)) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .primary))
                Text(app.t("media.panelNote")).font(app.font(11.5)).foregroundStyle(theme.text3).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 24)
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Queue

    private var queue: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(app.t("media.queue")).font(app.font(13, .semibold)).foregroundStyle(theme.text)
                Text(app.tOr("media.filesCount", "\(app.jobs.count) files", "\(app.jobs.count) فایل")).font(app.font(12)).foregroundStyle(theme.text3)
                Spacer()
                if activeCount > 0 {
                    Pill(text: app.tOr("media.activeCount", "\(activeCount) active", "\(activeCount) فعال"), tint: theme.accent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(app.jobs) { job in JobCard(job: job) }
                    if finishedCount > 0 {
                        Text(app.t("media.emptyQueue")).font(app.font(12)).foregroundStyle(theme.text3).padding(.top, 8)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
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
                CarbonIcon(name: isVideo ? "film" : "waveform", size: 15).foregroundStyle(theme.text2)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(job.name)
                    .font(app.font(13.5, .semibold)).foregroundStyle(theme.text).lineLimit(1).truncationMode(.middle)
                metaRow
                statusArea
            }
            Spacer(minLength: 10)
            actions
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(job.status.isActive ? theme.hairlineStrong : theme.hairline, lineWidth: 1))
        .onHover { hovering = $0 }
        .contextMenu {
            if job.status == .choosing {
                Menu(app.t("media.track")) {
                    ForEach(job.streams) { s in
                        Button { app.setJobStream(job.id, stream: s) } label: { Text(trackLabel(s) + (job.selectedStreamID == s.id ? " ✓" : "")) }.disabled(!s.decodable)
                    }
                }
            }
            if job.projectID != nil { Button(app.t("media.openTranscript")) { app.openJobTranscript(job.id) } }
            if job.status == .cancelled || job.status == .failed { Button(app.t("media.retry")) { app.retryJob(job.id) } }
            Button(app.t("common.copy")) { copyDetails() }
            Divider()
            Button(app.t("media.removeFile"), role: .destructive) { app.removeJob(job.id) }
        }
    }

    private func trackLabel(_ s: AudioStreamInfo) -> String {
        var parts = ["\(app.t("media.trackN")) \(s.audioIndex)"]
        if let t = s.title, !t.isEmpty { parts.append(t) }
        if let l = s.language, !l.isEmpty { parts.append(l) }
        parts.append(s.codec.uppercased()); parts.append(app.t("media.channels", ["n": app.num(s.channels)]))
        return parts.joined(separator: " · ")
    }

    private func copyDetails() {
        var lines = ["\(app.t("app.name")) \(AppInfo.version)", "\(app.t("media.title")): \(job.name)", "Status: \(job.status.rawValue)", "Container: \(job.container)"]
        if let d = job.duration { lines.append("Duration: \(formatClock(d, hours: true))") }
        if let e = job.error { lines.append("Error: \(e)") }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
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
                    Text(app.num(formatSizeMB(job.size)))
                }
                if job.words > 0 {
                    dot
                    Text("\(app.num(job.words)) \(app.t("common.words"))")
                }
                if job.streams.count > 1 {
                    Pill(text: app.tOr("media.tracksCount", "\(job.streams.count) audio tracks", "\(job.streams.count) ترک صوتی"), tint: theme.accent)
                        .padding(.leading, 2)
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
            return app.settings.uiLanguage == .fa ? l.native : l.en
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
                    Text(progressLabel).font(app.font(12)).foregroundStyle(theme.text2)
                    if job.status == .transcribing && job.rtf > 0 {
                        Text(String(format: "%@%.1f×", app.tOr("media.speedPrefix", "", ""), job.rtf)).font(app.font(12, .medium)).foregroundStyle(theme.text2)
                    }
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
            if job.usedFFmpeg && isVideo {
                Text(app.t("media.audioOnly")).font(app.font(12)).foregroundStyle(theme.text2)
            }
        case .failed:
            HStack(spacing: 5) {
                CarbonIcon(name: "exclamationmark.triangle", size: 11.5).foregroundStyle(theme.red)
                Text(job.error ?? app.t("media.failed")).font(app.font(12)).foregroundStyle(theme.red).lineLimit(2)
            }
            .padding(.top, 1)
        case .cancelled:
            HStack(spacing: 5) {
                CarbonIcon(name: "info.circle", size: 11.5).foregroundStyle(theme.amber)
                Text(job.detail.isEmpty ? app.t("media.cancelled") : job.detail).font(app.font(12)).foregroundStyle(theme.text2)
            }
            .padding(.top, 1)
        }
    }

    private var progressLabel: String {
        switch job.status {
        case .decoding: return app.t("media.decoding")
        case .detecting: return app.t("media.detecting")
        case .transcribing:
            if job.detail.hasPrefix("transcribing:") { return app.t("media.transcribing") }
            return app.t("media.transcribing")
        default: return ""
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 6) {
            switch job.status {
            case .queued, .choosing:
                if job.status == .choosing {
                    Menu {
                        ForEach(job.streams) { s in
                            Button { app.setJobStream(job.id, stream: s) } label: { Text(trackLabel(s) + (job.selectedStreamID == s.id ? " ✓" : "")) }.disabled(!s.decodable)
                        }
                    } label: {
                        HStack(spacing: 5) { CarbonIcon(name: "slider.horizontal.3", size: 11); Text(app.t("media.trackN") + " " + app.num(job.streams.first { $0.id == job.selectedStreamID }?.audioIndex ?? 1)).font(app.font(12)) }
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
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
                Button(app.t("media.openTranscript")) { app.openJobTranscript(job.id) }
                    .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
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
