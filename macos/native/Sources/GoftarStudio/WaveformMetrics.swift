#if GOFTAR_REVIEW
// Time actual AppKit draws, not movie frames. This observer is absent in the standard build.
import AppKit
import QuartzCore
import GoftarKit
import Darwin

@MainActor
final class WaveformProbe {
    static var current: WaveformProbe?
    private var draws: [Double] = []
    private var paint: [Double] = []
    private var latency: [Double] = []
    private var inputs: [Double] = []
    private var displayTicks = 0
    private var visibility: [String: Int] = [:]
    private var widths: Set<Int> = []
    private var bars: Set<Int> = []
    private var monitor: Task<Void, Never>?
    private var start: CFTimeInterval = 0
    private var cpuStart: Double = 0
    private var startRSS = 0

    func frame(_ time: Double, width: CGFloat, columns: Int) {
        draws.append(time)
        paint.append((CACurrentMediaTime() - time) * 1000)
        widths.insert(Int(width))
        bars.insert(columns)
    }

    func tick() { displayTicks += 1 }

    func update(visible: Bool, reduced: Bool, interpolated: Bool) {
        let kind = !visible ? "hidden" : reduced ? "reduced" : interpolated ? "interpolated" : "static"
        visibility[kind, default: 0] += 1
    }
    func ingest(_ start: Double) { inputs.append((CACurrentMediaTime() - start) * 1000) }

    private static func cpu() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) +
            Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    private static func rss() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
    }

    func begin(probeQueue: Bool = true) {
        Self.current = self
        startRSS = Self.rss()
        cpuStart = Self.cpu()
        start = CACurrentMediaTime()
        guard probeQueue else { return }
        monitor = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 25_000_000)
                guard !Task.isCancelled else { return }
                let sent = CACurrentMediaTime()
                await self?.receive(sent)
            }
        }
    }

    private func receive(_ sent: Double) {
        if Self.current === self { latency.append((CACurrentMediaTime() - sent) * 1_000) }
    }

    func end(_ name: String) -> [String: Any] {
        let duration = CACurrentMediaTime() - start
        let cpu = Self.cpu() - cpuStart
        let rss = Self.rss()
        monitor?.cancel()
        Self.current = nil
        let gaps = zip(draws, draws.dropFirst()).map { ($1 - $0) * 1_000 }
        func round(_ n: Double) -> Double { (n * 1000).rounded() / 1000 }
        func summary(_ values: [Double]) -> [String: Any] {
            guard !values.isEmpty else { return ["n": 0] }
            let ordered = values.sorted()
            func p(_ q: Double) -> Double { round(ordered[Int(Double(ordered.count - 1) * q)]) }
            return ["n": values.count, "p50": p(0.5), "p95": p(0.95), "p99": p(0.99), "max": p(1)]
        }
        return ["name": name, "seconds": round(duration), "processCpuPctOfOneCore": round(100 * cpu / duration),
                "rssBefore": startRSS, "rssAfter": rss, "draws": draws.count, "displayTicks": displayTicks, "updates": visibility,
                "drawsPerSecond": round(Double(draws.count) / duration), "drawTimeMs": summary(paint),
                "frameIntervalsMs": summary(gaps), "intervalsOver33ms": gaps.filter { $0 > 33.5 }.count,
                "mainQueueMs": summary(latency), "publisherMs": summary(inputs),
                "waveformWidthsPt": [widths.min() ?? 0, widths.max() ?? 0],
                "barCounts": [bars.min() ?? 0, bars.max() ?? 0],
                "paintWallPct": round(paint.reduce(0, +) / (duration * 10))]
    }
}

extension PhaseFourChecks {
    func metrics() async throws {
        app.go(.live)
        let decoded = try await AudioDecoder.decode(url: fixtures.appendingPathComponent("audio/fa-scientists.wav"))
        let samples = try decoded.pcm.read(0..<decoded.pcm.count)
        guard samples.count >= 64_000 else { throw EngineError("Need four seconds of fixture PCM") }
        var rows: [[String: Any]] = []
        app.applySettings { $0.reduceMotion = false }
        let document = window
        document.makeKeyAndOrderFront(nil)
        let maxFPS = document.screen?.maximumFramesPerSecond ?? 0
        let systemReduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        func measure(_ name: String, seconds: Double, active: Bool = false,
                     meter: Bool = true, resizing: Bool = false, recognition: Bool = false) async throws {
            let probe = WaveformProbe()
            var levels = WaveformLevels(capacity: 512)
            if active {
                app.liveElapsed = 0
                app.liveWaveform = .empty
            }
            await SnapshotRunner.sleep(430)
            probe.begin(probeQueue: active)
            if active {
                let t0 = CACurrentMediaTime()
                let n = min(samples.count, Int((seconds * 16_000).rounded()))
                // Match a 4096-frame, 48 kHz tap resampled to 16 kHz, with the
                // fractional remainder carried through each delivery.
                var base = 0
                var tick = 0
                while base < n {
                    tick += 1
                    let end = min(n, tick * 4096 / 3)
                    let delay = t0 + Double(end) / 16_000 - CACurrentMediaTime()
                    if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
                    let data = Array(samples[base..<end])
                    let start = CACurrentMediaTime()
                    if recognition { app.pushFixture(data) }
                    else {
                        app.liveElapsed = Double(end) / 16_000
                        if meter {
                            levels.ingest(samples: data, barSamples: WaveformLevels.liveWindow)
                            app.liveWaveform = levels.snapshot
                        }
                    }
                    probe.ingest(start)
                    if resizing {
                        let amount = 0.5 - 0.5 * cos(Double(tick) * .pi / 12)
                        window.setFrame(NSRect(x: 30, y: 30, width: 1000 + (360 * amount).rounded(),
                                               height: 660 + (240 * amount).rounded()), display: true)
                    }
                    base = end
                }
            } else {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            }
            let row = probe.end(name)
            rows.append(row)
            let interim = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
            try interim.write(to: out.appendingPathComponent("probe-progress.json"), options: .atomic)
            print(name, "occluded", !document.occlusionState.contains(.visible), "updates", row["updates"]!, "frames", row["draws"]!, "ticks", row["displayTicks"]!)
            fflush(stdout)
            let ticks = row["displayTicks"] as? Int ?? -1
            if !active || !meter || name == "hidden" || name == "reduced" || systemReduced {
                try check(ticks == 0, name + " has no running display link")
            } else {
                try check(ticks > 0, name + " interpolates when the test window is visible")
            }
            if name == "resizing", let widths = row["waveformWidthsPt"] as? [Int] {
                try check(widths[1] > widths[0], "Real window resizing changes waveform density")
            }
        }

        try await measure("ready", seconds: 5)
        app.go(.library)
        try await measure("library", seconds: 4)
        app.go(.live)
        app.liveStatus = .listening
        try await measure("timerOnly", seconds: 4, active: true, meter: false)
        for style in WaveformStyle.allCases {
            app.waveformStyle = style
            try await measure(style.rawValue, seconds: 6, active: true)
        }
        app.waveformStyle = .goftar
        app.liveStatus = .paused
        try await measure("paused", seconds: 2)
        app.liveStatus = .listening
        app.applySettings { $0.reduceMotion = true }
        try await measure("reduced", seconds: 3, active: true)
        app.applySettings { $0.reduceMotion = false }
        document.orderOut(nil)
        try await measure("hidden", seconds: 2, active: true)
        document.makeKeyAndOrderFront(nil)
        try await measure("resizing", seconds: 4, active: true, resizing: true)
        app.liveStatus = .ready
        await size()
        try await app.startFixture(language: "fa")
        try await measure("GoftarWithTinyASR", seconds: decoded.duration, active: true, recognition: true)
        try check(app.take.pcm == samples, "Timed fixture arrives sample-for-sample in the native live session")
        app.stopLive()
        try await wait("Timed PCM reaches a completed transcript") { self.app.liveStatus == .completed }
        try check(app.take.pcm == samples && app.liveWordCounts.committed > 0, "Visualization leaves recognition PCM untouched")
        let reference = try WaveformSnapshot.overview(PCMSource(samples: samples))
        try check(app.liveWaveform == reference, "Completion uses the entire recording's overview")
        try await measure("complete", seconds: 2)
        try check(app.discardLiveTake(), "Unsaved timing fixture cleaned up")
        let record: [String: Any] = [
            "test": "Native foreground app, fixture PCM at 16000 Hz. No microphone. Timer-only control updates elapsed time.",
            "systemReduceMotion": systemReduced, "displayMaximumFPS": maxFPS,
            "scale": window.backingScaleFactor, "window": [1360, 900], "pcmSamples": samples.count,
            "probe": "getrusage for the app, mach task RSS at interval boundaries, dispatch delay to the main actor during active runs, wall time inside draw(_:)",
            "rows": rows
        ]
        let data = try JSONSerialization.data(withJSONObject: record, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: out.appendingPathComponent("waveform-metrics.json"))
    }
}
#endif
