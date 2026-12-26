// Live waveform envelope driven only by real captured PCM. Each measurement becomes one visible bar;
// loudness is smoothed with a fast attack and gentle peak decay so the display settles naturally
// to a flat baseline in true silence. There is no timer, noise generator or idle animation.
import Foundation

public struct WaveformSample: Sendable, Equatable {
    public var rms: Float
    public var peak: Float
    public init(rms: Float, peak: Float) {
        self.rms = rms
        self.peak = peak
    }
}

public struct WaveformLevels: Sendable {
    public let capacity: Int
    /// Displayed heights in 0...1, oldest first. The last element is the live edge.
    public private(set) var bars: [Float] = []
    public var noiseFloor: Float
    public var gain: Float
    public var attack: Float
    public var decay: Float
    private var lastPeak: Float = 0

    public init(capacity: Int = 64, noiseFloor: Float = 0.0015, gain: Float = 5.0, attack: Float = 0.72, decay: Float = 0.86) {
        self.capacity = max(8, capacity)
        self.noiseFloor = noiseFloor
        self.gain = gain
        self.attack = min(1, max(0.05, attack))
        self.decay = min(0.98, max(0.05, decay))
    }

    public mutating func reset() {
        bars = []
        lastPeak = 0
    }

    /// Normalizes an amplitude to a perceptual 0...1 bar height. Input at or below the noise floor is true silence.
    public func targetLevel(rms: Float) -> Float {
        let linear = max(0, (rms - noiseFloor) * gain)
        let clamped = min(1, linear)
        return clamped <= 0 ? 0 : sqrt(clamped)
    }

    /// Adds one bar from a real PCM slice. RMS carries sustained loudness and peak captures transients;
    /// the envelope rises quickly on speech and decays smoothly back to exactly zero in true silence.
    @discardableResult
    public mutating func ingest(rms: Float, peak: Float) -> Float {
        let rmsTarget = targetLevel(rms: rms)
        let peakTarget = targetLevel(rms: peak) * 0.72
        let target = min(1, max(rmsTarget, peakTarget))
        let prev = bars.last ?? 0
        let held = max(target, lastPeak * decay)
        lastPeak = target > 0 ? held : (held < 0.01 ? 0 : held)
        var level: Float
        if target > prev {
            level = prev + (max(target, held) - prev) * attack
        } else {
            level = max(target, prev * decay)
        }
        level = min(1, max(0, level))
        if target == 0 && held < 0.01 && level < 0.01 { level = 0 }
        if bars.count >= capacity { bars.removeFirst(bars.count - capacity + 1) }
        bars.append(level)
        return level
    }

    /// Splits a PCM chunk into fixed-size measurement windows (512 samples ≈ 32 ms at 16 kHz).
    public mutating func ingest(samples: [Float], barSamples: Int = 512) {
        guard barSamples > 0, !samples.isEmpty else { return }
        var offset = 0
        while offset < samples.count {
            let end = min(offset + barSamples, samples.count)
            let slice = samples[offset..<end]
            var sum: Float = 0
            var peak: Float = 0
            for v in slice {
                let a = abs(v)
                sum += v * v
                if a > peak { peak = a }
            }
            let rms = (sum / Float(max(1, slice.count))).squareRoot()
            _ = ingest(rms: rms, peak: peak)
            offset = end
        }
    }

    public static func analyze(samples: [Float], barSamples: Int = 512) -> [WaveformSample] {
        var out: [WaveformSample] = []
        guard barSamples > 0 else { return out }
        var offset = 0
        while offset < samples.count {
            let end = min(offset + barSamples, samples.count)
            var sum: Float = 0
            var peak: Float = 0
            for v in samples[offset..<end] {
                let a = abs(v)
                sum += v * v
                if a > peak { peak = a }
            }
            out.append(WaveformSample(rms: (sum / Float(max(1, end - offset))).squareRoot(), peak: peak))
            offset = end
        }
        return out
    }
}
