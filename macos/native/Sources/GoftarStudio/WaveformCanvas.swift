// Window-local interpolation keeps the main SwiftUI tree off the display clock.
import AppKit
import QuartzCore
import SwiftUI
import GoftarKit

// Publishing every tap on AppState would recompute the project list, sidebar
// and transcript at the PCM delivery rate. Only the signal needs that cadence.
@MainActor
final class RecordingSignal: ObservableObject {
    @Published var snapshot: WaveformSnapshot = .empty
}

@MainActor
final class RecordingClock: ObservableObject {
    @Published private(set) var seconds = 0
    var elapsed = 0.0 {
        didSet {
            let value = Int(elapsed)
            if value != seconds { seconds = value }
        }
    }
}

struct RecordingTime: View {
    private var app = SwiftUI.EnvironmentObject<AppState>()
    private var clock: SwiftUI.ObservedObject<RecordingClock>
    init(_ source: RecordingClock) { clock = SwiftUI.ObservedObject(wrappedValue: source) }
    var body: some View {
        Text(app.wrappedValue.num(Format.duration(Double(clock.wrappedValue.seconds))))
            .environment(\.layoutDirection, .leftToRight)
    }
}

struct RecordingWaveform: View {
    private var signal: SwiftUI.ObservedObject<RecordingSignal>
    let mode: WaveformMode
    let style: WaveformStyle
    init(_ source: RecordingSignal, mode: WaveformMode, style: WaveformStyle) {
        signal = SwiftUI.ObservedObject(wrappedValue: source)
        self.mode = mode
        self.style = style
    }

    var body: some View {
        WaveformCanvas(signal: signal.wrappedValue.snapshot, mode: mode, style: style)
    }
}

struct WaveformCanvas: NSViewRepresentable {
    let signal: WaveformSnapshot
    let mode: WaveformMode
    var style: WaveformStyle = .goftar
    var playhead: Double? = nil
    private var _theme = SwiftUI.Environment(\.theme)
    private var _reduce = SwiftUI.Environment(\.accessibilityReduceMotion)
    private var _app = SwiftUI.EnvironmentObject<AppState>()

    func makeNSView(context: Context) -> SignalView { SignalView() }
    func updateNSView(_ view: SignalView, context: Context) {
        view.update(WaveformDrawing(signal: signal, style: style, mode: mode,
                                    dark: _theme.wrappedValue.isDark, playhead: playhead),
                    reduced: _reduce.wrappedValue || _app.wrappedValue.reduceMotion)
    }
    static func dismantleNSView(_ view: SignalView, coordinator: ()) { view.stop() }
}

final class SignalView: NSView {
    private var plot = WaveformDrawing()
    private var link: CADisplayLink?
    private var begun: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var origin: Double = 0
    private var reduceMotion = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        stop()
        NotificationCenter.default.removeObserver(self)
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification] {
            center.addObserver(self, selector: #selector(visibilityChanged), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSApplication.didHideNotification, object: nil)
    }

    override func viewDidHide() { super.viewDidHide(); stop() }
    override func viewDidUnhide() { super.viewDidUnhide(); needsDisplay = true }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }

    private var visible: Bool {
        guard let window else { return false }
        return !NSApp.isHidden && window.occlusionState.contains(.visible) &&
            !window.isMiniaturized && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    }

    @objc private func visibilityChanged() {
        if visible { needsDisplay = true } else { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        duration = 0
    }

    private func position(_ time: CFTimeInterval) -> Double {
        guard duration > 0 else { return Double(plot.signal.end) }
        let fraction = min(1, max(0, (time - begun) / duration))
        return origin + fraction * (Double(plot.signal.end) - origin)
    }

    func update(_ next: WaveformDrawing, reduced: Bool) {
        guard next != plot || reduced != reduceMotion else { return }
        reduceMotion = reduced
        let now = CACurrentMediaTime()
        let current = position(now)
        let advance = next.signal.end - plot.signal.end
        let interpolate = next.mode == .recording && plot.mode == .recording &&
            next.style == plot.style && advance > 0 && advance <= 24 && visible && !reduced
        #if GOFTAR_REVIEW
        WaveformProbe.current?.update(visible: visible, reduced: reduced, interpolated: interpolate)
        #endif
        plot = next
        if interpolate {
            begun = now
            origin = max(current, Double(next.signal.end - advance) - 2)
            duration = min(0.115, Double(advance) * 0.01)
            if link == nil {
                let display = displayLink(target: self, selector: #selector(tick(_:)))
                display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                display.add(to: .main, forMode: .common)
                link = display
            }
        } else {
            stop()
        }
        if visible { needsDisplay = true }
    }

    @objc private func tick(_ sender: CADisplayLink) {
        guard visible else { stop(); return }
        #if GOFTAR_REVIEW
        WaveformProbe.current?.tick()
        #endif
        if sender.targetTimestamp - begun >= duration { stop() }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let now = CACurrentMediaTime()
        plot.draw(ctx, in: bounds, scale: window?.backingScaleFactor ?? 1, end: position(now))
        #if GOFTAR_REVIEW
        WaveformProbe.current?.frame(now, width: bounds.width, columns: plot.columns(width: max(0, bounds.width - 4)))
        #endif
    }
}
