// Metering is a read-only consumer of 16 kHz mono PCM. Nothing in this file
// gates, normalises or otherwise changes the samples used by TinyASR or WAV.
import Foundation

public struct WaveformSample: Sendable, Equatable {
    public var rms: Float
    public var peak: Float
    public init(rms: Float, peak: Float) {
        self.rms = rms
        self.peak = peak
    }
}

public struct WaveformFrame: Sendable, Equatable {
    /// Smoothed power, short peak hold and gated linear peak for the Graphite scale.
    public let level: Float
    public let crest: Float
    public let peak: Float
    public static let silence = WaveformFrame(level: 0, crest: 0, peak: 0)
}

/// 'end' counts all measured windows, even when the oldest data has been evicted.
/// This keeps the column grid anchored to audio time across different tap sizes.
public struct WaveformSnapshot: Equatable, Sendable {
    public let frames: [WaveformFrame]
    public let end: Int
    public var start: Int { end - frames.count }
    public static let empty = WaveformSnapshot(frames: [], end: 0)

    public func history(through time: Int, limit: Int = 512) -> WaveformSnapshot {
        let until = min(end, max(start, time))
        let first = max(start, until - max(0, limit))
        return WaveformSnapshot(frames: Array(frames[(first - start)..<(until - start)]), end: until)
    }

    public func maximum(from lower: Int, to upper: Int) -> WaveformFrame {
        let i = max(start, lower)
        let j = min(end, upper)
        guard i < j else { return .silence }
        var level: Float = 0, crest: Float = 0, peak: Float = 0
        for index in (i - start)..<(j - start) {
            let frame = frames[index]
            level = max(level, frame.level)
            crest = max(crest, frame.crest)
            peak = max(peak, frame.peak)
        }
        return WaveformFrame(level: level, crest: crest, peak: peak)
    }

    /// Equal-duration bins across the *whole* recording. No live smoothing, history
    /// truncation or interpolation of silence. At most four seconds read at once.
    public static func overview(_ pcm: PCMSource, bins: Int = 1536) throws -> WaveformSnapshot {
        guard pcm.count > 0 else { return .empty }
        let count = min(pcm.count, max(1, min(8192, bins)))
        var sums = [Double](repeating: 0, count: count)
        var peaks = [Float](repeating: 0, count: count)
        var bin = 0, next = pcm.count / count
        for base in stride(from: 0, to: pcm.count, by: 64_000) {
            try Task.checkCancellation()
            let samples = try pcm.read(base..<min(pcm.count, base + 64_000))
            for (offset, sample) in samples.enumerated() {
                if base + offset >= next {
                    bin += 1
                    next = (bin + 1) * pcm.count / count
                }
                let magnitude = sample.isFinite ? min(1, abs(sample)) : 0
                sums[bin] += Double(magnitude * magnitude)
                peaks[bin] = max(peaks[bin], magnitude)
            }
        }
        let maxPeak = peaks.max() ?? 0
        let gain = min(100, 1 / max(0.01, maxPeak))
        let frames = (0..<count).map { i in
            let n = (i + 1) * pcm.count / count - i * pcm.count / count
            let rms = Float(sqrt(sums[i] / Double(n)))
            let top = sqrt(peaks[i] * gain)
            let body = min(top, sqrt(rms * gain * 1.65))
            return WaveformFrame(level: body, crest: top, peak: peaks[i])
        }
        return WaveformSnapshot(frames: frames, end: count)
    }
}

public struct WaveformLevels: Sendable {
    public static let liveWindow = 160 // 10 ms
    public let capacity: Int
    private var ring: [WaveformFrame]
    private var end = 0
    private var sum: Float = 0
    private var high: Float = 0
    private var pending = 0
    private var level: Float = 0
    private var crest: Float = 0
    private var hold = 0
    private var boost: Float = 0
    private var floorDB: Float = -61
    private var recent = [Float](repeating: -96, count: 100)
    private var samplesSeen = 0

    public init(capacity: Int = 512) {
        self.capacity = max(8, capacity)
        self.ring = Array(repeating: .silence, count: max(8, capacity))
    }

    public var snapshot: WaveformSnapshot {
        let index = end % capacity
        if end <= capacity { return WaveformSnapshot(frames: Array(ring.prefix(end)), end: end) }
        return WaveformSnapshot(frames: Array(ring[index...]) + ring[..<index], end: end)
    }

    // Kept for the benchmark and Phase Three regression checks.
    public var bars: [Float] { snapshot.frames.map(\.level) }
    public mutating func reset() { self = WaveformLevels(capacity: capacity) }

    private static func db(_ value: Float) -> Float {
        20 * log10(max(0.00001, min(1, value.isFinite ? value : 0)))
    }

    public func targetLevel(rms: Float) -> Float {
        let dB = Self.db(rms)
        if dB <= -60 { return 0 }
        return min(1, (dB + 60) / 54)
    }

    /// Track the lower and upper parts of a rolling one-second distribution.
    /// A steady room tone lifts the floor. A consistently quiet voice gets up
    /// to 20 dB of display gain. Do not raise the gain on electronic silence.
    private mutating func observe(_ db: Float) {
        recent[samplesSeen % recent.count] = db
        samplesSeen += 1
        guard samplesSeen >= 20, samplesSeen.isMultiple(of: 10) else { return }
        let sorted = recent.prefix(min(recent.count, samplesSeen)).sorted()
        let low = sorted[sorted.count / 8]
        let top = sorted[sorted.count * 9 / 10]
        let floor = max(-74, min(-36, low + 3.5))
        floorDB += (floor - floorDB) * (floor < floorDB ? 0.48 : 0.28)
        let gain = top < -73 ? 0 : min(20, max(0, -37 - top))
        boost += (gain - boost) * (gain > boost ? 0.36 : 0.7)
    }

    @discardableResult
    public mutating func ingest(rms: Float, peak: Float) -> Float {
        let db = Self.db(rms)
        let linear = peak.isFinite ? min(1, max(0, peak)) : 0
        let peakDB = Self.db(linear)
        observe(db)
        // The soft knee suppresses the onset of a noise floor without creating
        // motion in true silence. Sharp consonants can open it independently.
        let aboveFloor = max(db, peakDB - 10) - floorDB
        let gate = min(1, max(0, aboveFloor / 7))
        let base = max(-62, floorDB + boost)
        let energy = max(0, min(1, (db + boost - base) / (-6 - base)))
        let transient = max(0, min(1, (peakDB + boost - base) / (-1 - base)))
        let target = gate * (energy * 0.78 + transient * 0.22)
        let top = gate * max(target, transient)
        level = target > level ? level + 0.78 * (target - level) : max(target, level * 0.82)
        if top >= crest {
            crest = top
            hold = 2
        } else if hold > 0 {
            hold -= 1
        } else {
            crest = max(top, crest * 0.85)
        }
        if level < 0.004 && target == 0 { level = 0 }
        if crest < 0.004 && top == 0 { crest = 0 }
        ring[end % capacity] = WaveformFrame(level: level, crest: max(crest, level), peak: gate * linear)
        end += 1
        return level
    }

    /// Carry partial windows across callbacks. A 44.1 kHz device and a 48 kHz
    /// device produce different callback lengths after conversion to 16 kHz.
    public mutating func ingest(samples: [Float], barSamples: Int = 512) {
        guard barSamples > 0 else { return }
        for sample in samples {
            let magnitude = sample.isFinite ? min(1, abs(sample)) : 0
            sum += magnitude * magnitude
            high = max(high, magnitude)
            pending += 1
            if pending >= barSamples {
                ingest(rms: sqrt(sum / Float(pending)), peak: high)
                pending = 0
                high = 0
                sum = 0
            }
        }
    }

    public static func analyze(samples: [Float], barSamples: Int = 512) -> [WaveformSample] {
        guard barSamples > 0 else { return [] }
        var out: [WaveformSample] = []
        for start in stride(from: 0, to: samples.count, by: barSamples) {
            let slice = samples[start..<min(start + barSamples, samples.count)]
            var rms: Float = 0, peak: Float = 0
            for sample in slice where sample.isFinite {
                peak = max(peak, abs(sample))
                rms += sample * sample
            }
            out.append(WaveformSample(rms: sqrt(rms / Float(slice.count)), peak: peak))
        }
        return out
    }
}
