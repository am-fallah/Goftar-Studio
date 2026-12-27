#if GOFTAR_COMPARISON
// Isolated development tool. It never requests microphone access, plays sound,
// creates a project or writes a waveform preference.
import SwiftUI
import AppKit
import GoftarKit

enum ReviewState: String, CaseIterable {
    case idle = "Idle", quiet = "Quiet", normal = "Normal", loud = "Loud", silence = "Silence"
    case paused = "Paused", processing = "Processing", completed = "Completed"

    var mode: WaveformMode {
        switch self {
        case .idle: return .standby
        case .paused: return .paused
        case .processing: return .processing
        case .completed: return .completed
        default: return .recording
        }
    }

    var caption: String {
        switch self {
        case .idle: return "Stationary standby"
        case .quiet: return "Speech at −24 dB"
        case .normal: return "Original PCM"
        case .loud: return "Speech at +9 dB"
        case .silence: return "Digital silence"
        case .paused: return "Frozen at the same sample"
        case .processing: return "Meter stopped"
        case .completed: return "Full recording"
        }
    }
}

struct ReviewSource: Sendable {
    let name: String
    let count: Int
    let quiet, normal, loud, silence, overview, release: WaveformSnapshot
    var duration: Double { Double(count) * 0.01 }
    var cursor: Int { Int(Double(count) * 0.78) }

    init(name: String, pcm: [Float]) throws {
        self.name = name
        count = pcm.count / WaveformLevels.liveWindow
        guard count > 0 else { throw AudioError.noAudioTrack }
        func trace(_ gain: Float) -> WaveformSnapshot {
            var meter = WaveformLevels(capacity: max(8, pcm.count / WaveformLevels.liveWindow))
            let samples = gain == 1 ? pcm : pcm.map { min(1, max(-1, $0 * gain)) }
            meter.ingest(samples: samples, barSamples: WaveformLevels.liveWindow)
            return meter.snapshot
        }
        quiet = trace(pow(10, -24 / 20.0))
        normal = trace(1)
        loud = trace(pow(10, 9 / 20.0))
        silence = trace(0)
        // The movie follows the loud passage with real zero samples. Preserve
        // the meter's history and release tail through the transition.
        var fade = WaveformLevels(capacity: count + 500)
        let gain: Float = pow(10, 9 / 20.0)
        fade.ingest(samples: pcm.map { min(1, max(-1, $0 * gain)) }, barSamples: WaveformLevels.liveWindow)
        fade.ingest(samples: [Float](repeating: 0, count: 80_000), barSamples: WaveformLevels.liveWindow)
        release = fade.snapshot
        overview = try WaveformSnapshot.overview(PCMSource(samples: pcm))
    }

    static var fixture: URL? {
        ProcessInfo.processInfo.environment["GOFTAR_FIXTURE_DIR"].map {
            URL(fileURLWithPath: $0).appendingPathComponent("audio/fa-scientists.wav")
        }
    }

    static func read(_ url: URL) async throws -> ReviewSource {
        let decoded = try await AudioDecoder.decode(url: url)
        let pcm = try decoded.pcm.read(0..<min(480_000, decoded.pcm.count))
        return try ReviewSource(name: url.lastPathComponent, pcm: pcm)
    }

    func trace(_ state: ReviewState, time: Int? = nil) -> WaveformSnapshot {
        let source: WaveformSnapshot
        switch state {
        case .idle: return .empty
        case .quiet: source = quiet
        case .loud: source = loud
        case .silence: source = silence
        case .completed: return overview
        default: source = normal
        }
        return source.history(through: time ?? cursor)
    }
}

@MainActor
final class WaveformReview: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = WaveformReview()
    private(set) var window: NSWindow?
    @Published var source: ReviewSource?
    @Published var state = ReviewState.normal
    @Published var time = 0
    @Published var running = false
    @Published var problem: String?
    private var clock: Task<Void, Never>?
    private var load: Task<Void, Never>?

    func open(_ app: AppState) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 430),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Goftar Studio · Waveform comparison"
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentView = NSHostingView(rootView: ReviewPane().environmentObject(app).environmentObject(self))
            w.contentMinSize = NSSize(width: 780, height: 380)
            w.center()
            window = w
            if source == nil, let fixture = ReviewSource.fixture { use(fixture) }
        }
        window?.makeKeyAndOrderFront(nil)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = AppState.editableMediaTypes
        panel.allowsMultipleSelection = false
        panel.title = "Choose local comparison audio"
        if panel.runModal() == .OK, let url = panel.url { use(url) }
    }

    func use(_ url: URL) {
        stop()
        problem = nil
        load?.cancel()
        load = Task {
            do {
                let item = try await ReviewSource.read(url)
                guard !Task.isCancelled else { return }
                source = item
                time = item.cursor
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    func select(_ newState: ReviewState) {
        stop()
        state = newState
        time = newState == .idle ? 0 : (newState == .completed ? source?.count : source?.cursor) ?? 0
    }

    func play() {
        guard let source, state.mode == .recording else { return }
        stop()
        if time >= source.count || time == source.cursor { time = 0 }
        let start = ContinuousClock.now
        let offset = time
        running = true
        clock = Task { [weak self] in
            while !Task.isCancelled, let self {
                guard self.window?.occlusionState.contains(.visible) == true, !NSApp.isHidden else {
                    self.stop()
                    return
                }
                let dt = start.duration(to: .now).components
                self.time = min(source.count, offset + Int(dt.seconds) * 100 + Int(dt.attoseconds / 10_000_000_000_000_000))
                if self.time >= source.count { self.stop(); return }
                try? await Task.sleep(for: .milliseconds(70))
            }
        }
    }

    func stop() { clock?.cancel(); clock = nil; running = false }
    func windowWillClose(_ notification: Notification) { stop(); load?.cancel(); window = nil }
}

private struct ReviewPane: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _review = SwiftUI.EnvironmentObject<WaveformReview>()
    private var review: WaveformReview { _review.wrappedValue }
    private var scheme = SwiftUI.Environment(\.colorScheme)

    var body: some View {
        let theme = Theme(scheme: scheme.wrappedValue)
        let source = review.source
        let state = review.state
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Compare waveforms").font(.system(size: 19, weight: .semibold))
                    Text("Local sample · Silent preview · First 30 seconds at most").font(.system(size: 12)).foregroundStyle(theme.text2)
                }
                Spacer()
                Button("Choose audio…") { review.choose() }
                Picker("Style", selection: _app.projectedValue.waveformStyle) {
                    ForEach(Array(WaveformStyle.allCases.enumerated()), id: \.offset) { i, style in
                        Text(["A", "B", "C"][i] + "  " + style.rawValue).tag(style)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 292)
            }
            Picker("State", selection: Binding(get: { review.state }, set: { review.select($0) })) {
                ForEach(ReviewState.allCases, id: \.self) { s in Text(s.rawValue).tag(s) }
            }
            .pickerStyle(.segmented).labelsHidden()
            VStack(spacing: 10) {
                HStack {
                    Text(source?.name ?? "Choose a local file").font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer()
                    if state == .processing { ProgressView().controlSize(.small) }
                    Text(state.caption).foregroundStyle(theme.text2)
                }
                WaveformCanvas(signal: source?.trace(state, time: review.time) ?? .empty,
                               mode: state.mode, style: app.waveformStyle)
                    .frame(maxWidth: .infinity, minHeight: 88, maxHeight: .infinity)
                    .accessibilityLabel(state.caption)
            }
            .padding(18)
            .background(theme.panel, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 12) {
                Button { review.running ? review.stop() : review.play() } label: {
                    Label(review.running ? "Freeze" : "Run", systemImage: review.running ? "pause.fill" : "play.fill")
                }
                .frame(minWidth: 74).disabled(state.mode != .recording || source == nil)
                Button { review.stop(); review.time = 0; review.play() } label: { Image(systemName: "arrow.counterclockwise") }
                    .help("Replay from the beginning").disabled(state.mode != .recording || source == nil)
                Slider(value: Binding(get: { Double(review.time) }, set: { review.stop(); review.time = Int($0) }),
                       in: 0...Double(max(1, source?.count ?? 1)))
                    .tint(theme.accent)
                    .disabled(state == .idle || state == .completed || source == nil)
                    .accessibilityLabel("Audio position")
                Text(String(format: "%.2f / %.2f s", Double(review.time) * 0.01, source?.duration ?? 0))
                    .monospacedDigit().foregroundStyle(theme.text2)
            }
            Text(review.problem ?? "Switch A, B and C without moving the playhead. Your choice also applies to Live Recording for this session.")
                .font(.system(size: 12)).foregroundStyle(review.problem == nil ? theme.text2 : theme.red)
        }
        .padding(24)
        .tint(theme.accent)
        .foregroundStyle(theme.text).background(theme.content).environment(\.theme, theme)
    }
}
#endif
