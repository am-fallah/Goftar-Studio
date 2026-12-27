// An independently observed playhead avoids re-laying out text on every audio tick.
import SwiftUI
import GoftarKit

struct StudioTimeline: View {
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _player: SwiftUI.ObservedObject<StudioPlayback>
    private var player: StudioPlayback { _player.wrappedValue }
    private var _drag = SwiftUI.State<Double?>(initialValue: nil)

    init(_ playback: StudioPlayback) {
        _player = SwiftUI.ObservedObject(wrappedValue: playback)
    }

    var body: some View {
        Group {
            switch player.status {
            case .none: EmptyView()
            case .preparing: message("studio.audioPending", waiting: true)
            case .unavailable: message("studio.audioMissing", retry: true)
            case .outputFailed: message("studio.outputFailed", retry: true)
            case .playing, .ready:
                if app.liveStatus.isActive { message("studio.finishLive") }
                else { controls }
            }
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity)
        .background(theme.panel)
        .overlay(alignment: .top) { Hairline() }
        .onChange(of: app.liveStatus.isActive) { _, active in if active { player.pause() } }
    }

    private func message(_ key: String, waiting: Bool = false, retry: Bool = false) -> some View {
        HStack(spacing: 10) {
            if waiting { ProgressView().controlSize(.small) }
            else { CarbonIcon(name: "speaker.slash", size: 14) }
            Text(app.t(key)).font(app.font(12.5))
            Spacer(minLength: 4)
            if retry {
                Button(app.t("common.retry")) {
                    if player.hasAudio { player.play() } else { player.prepare(app.selectedProject) }
                }
                .buttonStyle(CarbonButtonStyle(variant: .secondary, compact: true))
                .disabled(app.liveStatus.isActive && player.hasAudio)
            }
        }
        .foregroundStyle(theme.text2)
        .frame(minHeight: 52)
    }

    private func stamp(_ value: Double) -> String {
        app.num(formatClock(value, hours: player.duration >= 3600))
    }

    private func skip(_ delta: Double) -> some View {
        let label = app.t(delta < 0 ? "studio.fiveBack" : "studio.fiveAhead")
        return Button { player.seek(to: player.seconds + delta) } label: {
            CarbonIcon(name: delta < 0 ? "gobackward.5" : "goforward.5", size: 16)
        }
        .buttonStyle(CarbonIconButtonStyle(size: 28))
        .help(label).accessibilityLabel(label)
    }

    private var controls: some View {
        let progress = _drag.wrappedValue ?? player.progress
        let label = app.t(player.playing ? "studio.pause" : "studio.play")
        return HStack(spacing: 14) {
            HStack(spacing: 5) {
                skip(-5)
                Button { if player.playing { player.pause() } else { player.play() } } label: {
                    CarbonIcon(name: player.playing ? "pause.fill" : "play.fill", size: 14, weight: .semibold)
                        .offset(x: player.playing ? 0 : 1)
                        .frame(width: 34, height: 34).foregroundStyle(theme.accentText)
                        .background(theme.accentSoft, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(label).accessibilityLabel(label)
                skip(5)
            }
            Text(stamp(progress * player.duration)).foregroundStyle(theme.text)
            GeometryReader { geo in
                WaveformCanvas(signal: player.overview, mode: .completed, style: app.waveformStyle, playhead: progress)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                        _drag.wrappedValue = min(1, max(0, event.location.x / max(1, geo.size.width)))
                    }.onEnded { event in
                        let fraction = min(1, max(0, event.location.x / max(1, geo.size.width)))
                        _drag.wrappedValue = nil
                        player.seek(to: fraction * player.duration)
                    })
            }
            .frame(height: 48)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(app.t("studio.seek"))
            .accessibilityValue(stamp(player.seconds))
            .accessibilityAdjustableAction { direction in
                player.seek(to: player.seconds + (direction == .increment ? 5 : -5))
            }
            Text(stamp(player.duration)).foregroundStyle(theme.text2)
        }
        .frame(maxWidth: 1040).frame(height: 78)
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .environment(\.layoutDirection, .leftToRight)
    }
}
