// Minimal WAV reader for the benchmark CLI and tests. The app itself decodes media through AVFoundation.
import Foundation

public enum WAVError: Error, LocalizedError {
    case unsupported(String)
    public var errorDescription: String? {
        switch self { case .unsupported(let s): return s }
    }
}

public struct WAVFile {
    public let sampleRate: Int
    public let channels: Int
    public let bitsPerSample: Int
    public let samples: [Float] // mono float in [-1, 1]

    public static func read(url: URL) throws -> WAVFile {
        let data = try Data(contentsOf: url)
        guard data.count >= 44, data[0...3] == Data("RIFF".utf8), data[8...11] == Data("WAVE".utf8) else {
            throw WAVError.unsupported("Not a RIFF/WAVE file: \(url.lastPathComponent)")
        }
        var format: UInt16 = 0
        var channels: UInt16 = 0
        var rate: UInt32 = 0
        var bits: UInt16 = 0
        var dataRange: Range<Int>? = nil
        var off = 12
        while off + 8 <= data.count {
            let id = data.subdata(in: off..<off + 4)
            let size = Int(data[off + 4]) | (Int(data[off + 5]) << 8) | (Int(data[off + 6]) << 16) | (Int(data[off + 7]) << 24)
            let body = off + 8
            let end = min(data.count, body + max(0, size))
            if id == Data("fmt ".utf8), body + 16 <= end {
                format = UInt16(data[body]) | (UInt16(data[body + 1]) << 8)
                channels = UInt16(data[body + 2]) | (UInt16(data[body + 3]) << 8)
                rate = UInt32(data[body + 4]) | (UInt32(data[body + 5]) << 8) | (UInt32(data[body + 6]) << 16) | (UInt32(data[body + 7]) << 24)
                bits = UInt16(data[body + 14]) | (UInt16(data[body + 15]) << 8)
                if format == 0xFFFE, body + 26 <= end {
                    format = UInt16(data[body + 24]) | (UInt16(data[body + 25]) << 8)
                }
            } else if id == Data("data".utf8) {
                dataRange = body..<end
            }
            off = body + size + (size % 2 == 1 ? 1 : 0)
        }
        guard format == 1 || format == 3, channels > 0, bits > 0, let range = dataRange else {
            throw WAVError.unsupported("Unsupported or incomplete WAV file: \(url.lastPathComponent)")
        }
        let ch = Int(channels)
        let bytesPer = Int(bits) / 8
        let frameBytes = bytesPer * ch
        let frames = range.count / frameBytes
        var mono = [Float](repeating: 0, count: frames)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: range.lowerBound)
            for f in 0..<frames {
                var sum: Double = 0
                for c in 0..<ch {
                    let p = base.advanced(by: f * frameBytes + c * bytesPer)
                    let v: Double
                    if format == 3 {
                        let raw = UnsafeRawPointer(p)
                        v = bits == 32 ? Double(raw.loadUnaligned(as: Float.self)) : raw.loadUnaligned(as: Double.self)
                    } else if bits == 16 {
                        let u = Int32(p[0]) | (Int32(p[1]) << 8)
                        let s = (u & 0x8000) != 0 ? u - 0x10000 : u
                        v = Double(s) / 32768.0
                    } else if bits == 24 {
                        let u = Int32(p[0]) | (Int32(p[1]) << 8) | (Int32(p[2]) << 16)
                        let s = (u & 0x800000) != 0 ? u - 0x1000000 : u
                        v = Double(s) / 8388608.0
                    } else {
                        let u = UInt32(p[0]) | (UInt32(p[1]) << 8) | (UInt32(p[2]) << 16) | (UInt32(p[3]) << 24)
                        v = Double(Int32(bitPattern: u)) / 2147483648.0
                    }
                    sum += v
                }
                mono[f] = Float(sum / Double(ch))
            }
        }
        return WAVFile(sampleRate: Int(rate), channels: ch, bitsPerSample: Int(bits), samples: mono)
    }
}
