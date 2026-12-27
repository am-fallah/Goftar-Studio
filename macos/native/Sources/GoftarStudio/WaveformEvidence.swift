#if GOFTAR_COMPARISON
import AppKit
import AVFoundation
import GoftarKit

extension SnapshotRunner {
    static func captureWaveforms(_ app: AppState, out: URL, mode: String) async {
        do {
            guard let url = ReviewSource.fixture else { throw EngineError("Missing comparison fixture") }
            let source = try await ReviewSource.read(url)
            if mode != "motion" {
                let controller = WaveformReview.shared
                controller.source = source
                controller.open(app)
                guard let window = controller.window, let view = window.contentView else { throw EngineError("Missing review window") }
                window.setContentSize(NSSize(width: 940, height: 430))
                await sleep(300)
                for light in [true, false] {
                    app.applySettings { $0.theme = light ? .light : .dark; $0.reduceMotion = true }
                    await sleep(240)
                    for style in WaveformStyle.allCases {
                        app.waveformStyle = style
                        for state in ReviewState.allCases {
                            controller.select(state)
                            await sleep(130)
                            window.displayIfNeeded()
                            let name = "\(style.rawValue)-\(state.rawValue)-\(light ? "light" : "dark").png"
                            guard let rep = snapshotView(view),
                                  let data = rep.representation(using: .png, properties: [:]) else { throw EngineError("Capture failed") }
                            try data.write(to: out.appendingPathComponent(name))
                        }
                    }
                }
                controller.window?.close()
            }
            if mode != "wave-stills" {
                for style in WaveformStyle.allCases {
                    let file = out.appendingPathComponent(style.rawValue + ".mp4")
                    try await ReviewMovie.write(file: file, style: style, source: source)
                }
            }
            print("Waveform review completed")
        } catch {
            print("Waveform review failed", error)
            exit(1)
        }
    }
}

/// A silent, deterministic render of the production Core Graphics path. Encoding
/// runs in the developer harness, never in the decoder helper or during a take.
enum ReviewMovie {
    static let width = 1600
    static let height = 472
    static let fps = 60

    static func write(file: URL, style: WaveformStyle, source: ReviewSource) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_800_000,
                                               AVVideoExpectedSourceFrameRateKey: fps,
                                               AVVideoMaxKeyFrameIntervalKey: fps]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: width,
                                         kCVPixelBufferHeightKey as String: height])
        guard writer.canAdd(input) else { throw EngineError("Movie encoder unavailable") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EngineError("Movie did not start") }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw EngineError("Movie frame pool unavailable") }
        var index = 0
        for (state, frames) in [(ReviewState.idle, 90), (.quiet, 240), (.normal, 240), (.loud, 240),
                                (.silence, 300), (.paused, 90), (.processing, 90), (.completed, 120)] {
            for i in 0..<frames {
                let start = ContinuousClock.now
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed || start.duration(to: .now) > .seconds(10) {
                        throw writer.error ?? EngineError("Movie frame timeout")
                    }
                    try await Task.sleep(for: .milliseconds(2))
                }
                try autoreleasepool {
                    var buffer: CVPixelBuffer?
                    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                        throw EngineError("Missing pixel buffer")
                    }
                    let sec = Double(i) / Double(fps)
                    try paint(buffer, source: source, style: style, state: state, sec: sec)
                    let time = CMTime(value: Int64(index), timescale: Int32(fps))
                    guard adaptor.append(buffer, withPresentationTime: time) else {
                        throw writer.error ?? EngineError("Movie frame failed")
                    }
                }
                index += 1
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EngineError("Movie did not finish") }
    }

    private static func paint(_ buffer: CVPixelBuffer, source: ReviewSource, style: WaveformStyle,
                              state: ReviewState, sec: Double) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else {
            throw EngineError("Missing movie drawing context")
        }
        ctx.scaleBy(x: 2, y: 2)
        ctx.setFillColor(CGColor(red: 0.125, green: 0.133, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 236))
        let trace: WaveformSnapshot
        let end: Double
        let cursor = max(0, Double(source.count) - (4 - sec) * 100)
        switch state {
        case .quiet: trace = source.quiet; end = cursor
        case .normal: trace = source.normal; end = cursor
        case .loud: trace = source.loud; end = cursor
        case .silence: trace = source.release; end = Double(source.count) + sec * 100
        default:
            trace = source.trace(state)
            end = Double(trace.end)
        }
        let plot = WaveformDrawing(signal: trace, style: style, mode: state.mode, dark: true)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: 236)
        ctx.scaleBy(x: 1, y: -1)
        plot.draw(ctx, in: CGRect(x: 30, y: 53, width: 740, height: 132), scale: 2, end: end)
        ctx.restoreGState()

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        func label(_ text: String, y: CGFloat, size: CGFloat, right: Bool = false) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: size >= 15 ? .semibold : .medium),
                .foregroundColor: size >= 15 ? NSColor.white : NSColor(white: 0.73, alpha: 1)
            ]
            let item = text as NSString
            item.draw(at: NSPoint(x: right ? 770 - item.size(withAttributes: attrs).width : 30, y: y), withAttributes: attrs)
        }
        label(style.rawValue, y: 193, size: 19)
        label(state.rawValue, y: 196, size: 15, right: true)
        label("Goftar Studio   /   Recorded sample", y: 22, size: 13)
        label(state.caption, y: 22, size: 13, right: true)
    }
}
#endif
