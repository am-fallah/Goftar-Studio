// A single Core Graphics path for the app, the comparison window and movie frames.
// Time always runs left to right, regardless of the interface's writing direction.
import CoreGraphics
import Foundation
import GoftarKit

enum WaveformStyle: String, CaseIterable {
    #if GOFTAR_COMPARISON
    case graphite = "Graphite"
    case native = "Native"
    #endif
    case goftar = "Goftar"

    var pitch: CGFloat {
        switch self {
        #if GOFTAR_COMPARISON
        case .graphite: return 6.5
        case .native: return 3
        #endif
        case .goftar: return 4.5
        }
    }
}

enum WaveformMode: Equatable {
    case standby, recording, paused, processing, completed
}

struct WaveformDrawing: Equatable {
    var signal: WaveformSnapshot = .empty
    var style: WaveformStyle = .goftar
    var mode: WaveformMode = .standby
    var dark = false
    var playhead: Double? = nil

    /// A time window of four seconds leaves room in the 512-bin live ring for
    /// interpolation and late delivery. No motion is generated without new PCM.
    static let span = 400.0

    func columns(width: CGFloat) -> Int {
        max(1, Int((width / style.pitch).rounded(.down)))
    }

    private func blue(_ alpha: Double) -> CGColor {
        dark ? CGColor(red: 0.39, green: 0.61, blue: 1, alpha: alpha)
             : CGColor(red: 0.12, green: 0.38, blue: 0.88, alpha: alpha)
    }

    // Only the standby illustration uses stationary, symmetrical geometry.
    // It has no time parameter and is never drawn in a recording.
    private func standby(_ x: Double) -> (Double, Double) {
        let t = abs(x - 0.5) * 2
        let falloff = pow(max(0, 1 - t * t), 2)
        switch style {
        #if GOFTAR_COMPARISON
        case .graphite:
            let h = (0.13 + 0.72 * abs(sin(29 * x) * cos(13 * x)) + 0.11 * sin(113 * x)) * falloff
            return (h, h)
        case .native:
            let h = (0.055 + 0.63 * pow(cos(t * 8.5), 4) * (0.58 + 0.42 * cos(80 * t))) * falloff
            return (h, h)
        #endif
        case .goftar:
            let centre = 0.82 * exp(-pow(t * 6.0, 2))
            let wings = 0.52 * exp(-pow((t - 0.31) * 9.0, 2)) + 0.23 * exp(-pow((t - 0.59) * 10, 2))
            let h = (0.085 + centre + wings) * (0.74 + 0.26 * cos(50 * t)) * falloff
            return (h * 0.75, h)
        }
    }

    private func amplitude(_ frame: WaveformFrame) -> (Double, Double) {
        switch style {
        #if GOFTAR_COMPARISON
        case .graphite:
            // Graphite used sqrt(peak) with peak-dependent opacity.
            let h = min(1, 1.48 * sqrt(Double(frame.peak)) + 0.16 * Double(frame.level))
            return (h, h)
        case .native:
            let h = min(1, 0.77 * Double(frame.crest) + 0.23 * Double(frame.level))
            return (h, h)
        #endif
        case .goftar:
            let power = Double(frame.level)
            let top = min(1, Double(frame.crest) * 1.06)
            // Main body carries speech power. Transient peaks remain visible in
            // the lighter outer stroke, even if they last only one window.
            return (min(top, 0.82 * power + 0.18 * top), top)
        }
    }

    func draw(_ ctx: CGContext, in rect: CGRect, scale: CGFloat, end: Double? = nil) {
        guard rect.width > 4, rect.height > 4, scale > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        let pixel = 1 / scale
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let idle = mode == .standby
        let finished = mode == .completed
        let alpha: Double = mode == .paused ? 0.43 : mode == .processing ? 0.38 : idle ? 0.70 : 1
        let mid = snap(rect.midY)
        let available = rect.insetBy(dx: 2, dy: min(6, rect.height * 0.07))
        let count = columns(width: available.width)
        let pitch = available.width / CGFloat(count)
        let half = available.height / 2
        let cursor = playhead.map { rect.minX + min(1, max(0, $0)) * rect.width }
        let maxTime = min(Double(signal.end), max(0, end ?? Double(signal.end)))
        let step = (finished ? Double(max(1, signal.end)) : Self.span) / Double(count)
        let last = finished ? count : Int(floor(maxTime / step))
        let drift = (maxTime / step - Double(last)) * pitch

        ctx.setFillColor(blue((dark ? 0.23 : 0.16) * alpha))
        ctx.fill(CGRect(x: rect.minX, y: mid - pixel, width: rect.width, height: 2 * pixel))
        #if GOFTAR_COMPARISON
        if style == .native {
            ctx.setFillColor(CGColor(gray: dark ? 0.86 : 0.12, alpha: 0.24))
            for i in 0...40 {
                let x = snap(available.minX + CGFloat(i) * available.width / 40)
                let h: Double = i.isMultiple(of: 5) ? 6 : 3
                ctx.fill(CGRect(x: x, y: rect.maxY - h, width: pixel, height: h))
            }
        }
        #endif

        let weight = max(pixel, snap(pitch * (style == .goftar ? 0.63 : 0.55)))
        ctx.setLineCap(.round)
        ctx.setLineWidth(weight)
        // Strokes of the same colour share a path. Quantize only opacity,
        // keeping every timing coordinate, cap radius and measured amplitude.
        let steps = 32
        var paths = [CGMutablePath?](repeating: nil, count: steps + 1)
        func bar(_ x: CGFloat, _ value: Double, _ opacity: Double) {
            let radius = max(0, snap(half * value - weight / 2))
            guard radius >= pixel, opacity > 0 else { return }
            let bucket = max(1, min(steps, Int((Double(steps) * opacity).rounded())))
            let path: CGMutablePath
            if let existing = paths[bucket] { path = existing }
            else { path = CGMutablePath(); paths[bucket] = path }
            path.move(to: CGPoint(x: x, y: mid - radius))
            path.addLine(to: CGPoint(x: x, y: mid + radius))
        }
        for i in 0...count {
            let column = last - count + i
            let x = snap(available.minX + (CGFloat(i) + 0.5) * pitch - (finished || idle ? 0 : drift))
            let position = (x - available.minX) / available.width
            guard position >= 0, position <= 1 else { continue }
            let body: Double, top: Double
            if idle {
                (body, top) = standby(position)
            } else {
                let start = Int(floor(Double(column) * step))
                let stop = min(Int(ceil(maxTime)), max(start + 1, Int(floor(Double(column + 1) * step))))
                let frame = signal.maximum(from: start, to: stop)
                (body, top) = amplitude(frame)
            }
            guard top > 0 else { continue }
            let edge = (finished || idle) ? 1 : 0.55 + 0.45 * min(1, position * 8)
            let played = cursor.map { x < $0 ? 1.0 : (dark ? 0.50 : 0.45) } ?? 1
            let intensity = played * edge
            switch style {
            #if GOFTAR_COMPARISON
            case .graphite:
                bar(x, body, intensity * (0.35 + min(0.65, body * 0.96)))
            case .native:
                bar(x, body, intensity * 0.94)
            #endif
            case .goftar:
                bar(x, top, intensity * (idle ? 0.32 : 0.36))
                bar(x, body, intensity * (0.58 + body * 0.42))
            }
        }
        for (index, path) in paths.enumerated() {
            if let path {
                ctx.setStrokeColor(blue(alpha * Double(index) / Double(steps)))
                ctx.addPath(path)
                ctx.strokePath()
            }
        }
        if let cursor {
            let x = min(rect.maxX - 2, max(rect.minX + 1, snap(cursor)))
            ctx.setFillColor(blue(1))
            ctx.fill(CGRect(x: x, y: rect.minY, width: 1.5, height: rect.height))
        }
    }
}

extension LiveStatus {
    var meterMode: WaveformMode {
        switch self {
        case .listening: return .recording
        case .paused: return .paused
        case .processing: return .processing
        case .completed: return .completed
        default: return .standby
        }
    }
}
