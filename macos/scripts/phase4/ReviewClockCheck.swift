// Exercise the real preview controller with a visible AppKit window. This test
// runs outside the delivered application and never starts an audio input.
import AppKit
import GoftarKit

@main
@MainActor
struct ComparisonCheck {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                guard AppPaths.hasExplicitSupportPath else { throw EngineError("Missing test support path") }
                let state = AppState()
                let review = WaveformReview.shared
                review.open(state)
                guard let window = review.window else { throw EngineError("Missing comparison window") }
                // A short-lived test window in this process only. Leave the owner's app alone.
                window.level = .floating
                window.orderFrontRegardless()
                for _ in 0..<90 where review.source == nil || !window.occlusionState.contains(.visible) {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard let source = review.source, window.occlusionState.contains(.visible) else {
                    throw EngineError("Test requires a visible, loaded window")
                }
                print("Fresh source loaded", source.count, "centiseconds")
                guard state.waveformReviewEnabled, state.waveformStyle == .goftar, review.time == source.cursor else { throw EngineError("Default") }
                review.select(.normal)
                review.play()
                try await Task.sleep(for: .milliseconds(520))
                let a = review.time
                guard review.running, a >= 24 else { throw EngineError("Start did not advance") }
                state.waveformStyle = .graphite
                guard review.time == a else { throw EngineError("Unexpected seek") }
                try await Task.sleep(for: .milliseconds(350))
                let b = review.time
                guard b > a else { throw EngineError("Not moving after Graphite") }
                state.waveformStyle = .native
                guard review.time == b else { throw EngineError("Unexpected seek") }
                try await Task.sleep(for: .milliseconds(350))
                review.stop()
                let c = review.time
                guard c > b else { throw EngineError("Not moving after Native") }
                state.waveformStyle = .goftar
                try await Task.sleep(for: .milliseconds(200))
                guard c == review.time && !review.running else { throw EngineError("Freeze") }
                print("C then A then B then freeze then C, positions in centiseconds", a, b, c, review.time)
                review.time = source.count - 12
                review.play()
                try await Task.sleep(for: .milliseconds(430))
                guard review.time == source.count && !review.running else { throw EngineError("End did not stop") }
                review.play()
                try await Task.sleep(for: .milliseconds(280))
                guard review.running, review.time > 0, review.time < c else { throw EngineError("Replay") }
                print("Replay from end", review.time)
                window.orderOut(nil)
                try await Task.sleep(for: .milliseconds(300))
                guard !review.running else { throw EngineError("Hidden clock did not stop") }
                review.select(.processing)
                review.play()
                guard !review.running else { throw EngineError("Processing ran") }
                review.select(.paused)
                review.play()
                guard !review.running else { throw EngineError("Pause ran") }
                print("Stopped on hide, pause and processing")
                window.close()
                guard review.window == nil && !review.running else { throw EngineError("Controller close") }
                guard state.liveStatus == .ready, state.projects.isEmpty else { throw EngineError("Changed project state") }
                print("PASS")
                exit(0)
            } catch {
                print("FAIL", error)
                exit(1)
            }
        }
        app.run()
    }
}
