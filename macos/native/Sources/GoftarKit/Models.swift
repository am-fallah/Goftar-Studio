// Core transcript and project model. Shared by the engine pipeline, storage and exporters.
import Foundation

public struct Word: Codable, Hashable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double
    public var join: Bool?

    public init(text: String, start: Double, end: Double, join: Bool? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }

    public var isBreak: Bool { text == "\n" || text == "\n\n" }
}

public struct Segment: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var text: String
    public var originalText: String
    public var originalStart: Double
    public var originalEnd: Double
    public var edited: Bool
    public var refined: Bool
    public var speaker: String?
    public var timing: String // "exact" or "approx"
    public var paraBreakBefore: Bool
    public var words: [Word]

    public init(id: String = "seg-" + UUID().uuidString.lowercased(), start: Double, end: Double, text: String, words: [Word], paraBreakBefore: Bool, refined: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.originalText = text
        self.originalStart = start
        self.originalEnd = end
        self.edited = false
        self.refined = refined
        self.speaker = nil
        self.timing = "exact"
        self.paraBreakBefore = paraBreakBefore
        self.words = words
    }
}

public struct Cue: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var start: Double
    public var end: Double
    public var text: String

    public init(id: String = "cue-" + UUID().uuidString.lowercased(), start: Double, end: Double, text: String) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct CueSettings: Codable, Hashable, Sendable {
    public var maxChars: Int = 42
    public var maxLines: Int = 2
    public var maxDuration: Double = 7
    public var minDuration: Double = 0.8
    public var hold: Double = 0.35

    public init(maxChars: Int = 42, maxLines: Int = 2, maxDuration: Double = 7, minDuration: Double = 0.8, hold: Double = 0.35) {
        self.maxChars = maxChars
        self.maxLines = maxLines
        self.maxDuration = maxDuration
        self.minDuration = minDuration
        self.hold = hold
    }
}

public enum ProjectKind: String, Codable, CaseIterable, Sendable {
    case audio, video, recording
}

public enum ProjectStatus: String, Codable, Sendable {
    case draft, transcribing, ready, error
}

public enum QualityMode: String, Codable, CaseIterable, Sendable {
    case fast, balanced, accurate

    public var beam: UInt32 {
        switch self {
        case .fast: return tinyASRBeamFast
        case .balanced: return tinyASRBeamBalanced
        case .accurate: return tinyASRBeamAccurate
        }
    }
}

public struct LanguageInfo: Codable, Hashable, Sendable {
    public var asr: String?
    public var detected: String?
    public var confidence: Double?

    public init(asr: String? = nil, detected: String? = nil, confidence: Double? = nil) {
        self.asr = asr
        self.detected = detected
        self.confidence = confidence
    }

    public var displayCode: String { asr ?? detected ?? "" }
}

public struct Project: Codable, Identifiable, Equatable, Sendable {
    public var schema: Int = 1
    public var id: String
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var kind: ProjectKind
    public var sourceName: String
    public var sourcePath: String?
    public var mediaPath: String?
    /// One-based audio ordinal for projects that required track selection.
    public var mediaAudioIndex: Int?
    public var duration: Double
    public var language: LanguageInfo
    public var modelId: String
    public var quality: QualityMode
    public var refined: Bool
    public var offset: Double
    public var segments: [Segment]
    public var cues: [Cue]?
    public var cueSettings: CueSettings
    public var status: ProjectStatus
    public var snippet: String

    public init(id: String = "prj-" + UUID().uuidString.lowercased(), name: String, createdAt: Date = Date(), updatedAt: Date = Date(), kind: ProjectKind, sourceName: String, sourcePath: String? = nil, mediaPath: String? = nil, duration: Double, language: LanguageInfo = LanguageInfo(), modelId: String = "fa", quality: QualityMode = .balanced, refined: Bool = false, offset: Double = 0, segments: [Segment] = [], cues: [Cue]? = nil, cueSettings: CueSettings = CueSettings(), status: ProjectStatus = .ready, snippet: String = "") {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.kind = kind
        self.sourceName = sourceName
        self.sourcePath = sourcePath
        self.mediaPath = mediaPath
        self.duration = duration
        self.language = language
        self.modelId = modelId
        self.quality = quality
        self.refined = refined
        self.offset = offset
        self.segments = segments
        self.cues = cues
        self.cueSettings = cueSettings
        self.status = status
        self.snippet = snippet
    }

    public var wordCount: Int {
        segments.reduce(0) { count, segment in
            let words = segment.words.lazy.filter { !$0.isBreak }.count
            return count + (words > 0 ? words : segment.text.split(whereSeparator: \.isWhitespace).count)
        }
    }
}

// MARK: - Segment building

public func wordsJoined(_ words: [Word]) -> String {
    var out = ""
    var first = true
    for w in words {
        if w.text.isEmpty || w.isBreak { continue }
        if first {
            out = w.text
            first = false
        } else {
            out += (w.join == true) ? w.text : " " + w.text
        }
    }
    return out
}

public func cleanWords(_ words: [Word]) -> [Word] {
    var out: [Word] = []
    for w in words where !w.text.isEmpty && !w.isBreak {
        let start = max(0, w.start)
        out.append(Word(text: w.text, start: start, end: max(start, w.end), join: w.join))
    }
    return out
}

private func makeSegment(_ words: [Word], paraBreakBefore: Bool, refined: Bool) -> Segment? {
    let ws = cleanWords(words)
    guard let first = ws.first, let last = ws.last else { return nil }
    let text = wordsJoined(ws)
    return Segment(start: first.start, end: max(first.start, last.end), text: text, words: ws, paraBreakBefore: paraBreakBefore, refined: refined)
}

/// Builds editable segments from TinyASR's word stream. "\n\n" starts a paragraph, "\n" a new line in the same
/// paragraph. Without formatting tokens, pauses longer than 2.5 s split segments. Mirrors the Web 2.0 release.
public func segmentsFromWords(_ input: [AsrWord], refined: Bool = false) -> [Segment] {
    let words = input.map { Word(text: $0.text, start: $0.start, end: $0.end, join: $0.join) }
    let hasBreaks = words.contains { $0.isBreak }
    var out: [Segment] = []
    var cur: [Word] = []
    var nextPara = true

    func flush(_ para: Bool) {
        if let seg = makeSegment(cur, paraBreakBefore: nextPara, refined: refined) {
            out.append(seg)
            nextPara = para
        }
        cur = []
    }

    if hasBreaks {
        for w in words {
            if w.text == "\n\n" { flush(true) }
            else if w.text == "\n" { flush(false) }
            else { cur.append(w) }
        }
        flush(false)
    } else {
        var prevEnd: Double? = nil
        for w in words {
            if let pe = prevEnd, w.start - pe > 2.5, !cur.isEmpty { flush(false) }
            cur.append(w)
            prevEnd = max(prevEnd ?? 0, w.end)
        }
        flush(false)
    }
    if !out.isEmpty { out[0].paraBreakBefore = true }
    return out
}

public func redistributeWords(_ text: String, start: Double, end: Double) -> [Word] {
    let tokens = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
    guard !tokens.isEmpty else { return [] }
    let weights = tokens.map { max(1, $0.count) }
    let total = weights.reduce(0, +)
    let dur = max(0, end - start)
    var words: [Word] = []
    var acc = 0
    for (i, t) in tokens.enumerated() {
        let wStart = start + dur * Double(acc) / Double(total)
        acc += weights[i]
        let wEnd = start + dur * Double(acc) / Double(total)
        words.append(Word(text: t, start: wStart, end: wEnd))
    }
    return words
}

/// Applies a user edit to a segment. Original text is never touched; edited is true when text differs.
public func updateSegmentText(_ segment: Segment, newText: String) -> Segment {
    var text = newText.replacingOccurrences(of: "\r\n", with: "\n")
    while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
    text = text.replacingOccurrences(of: " \n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    var seg = segment
    seg.text = text
    seg.edited = text != seg.originalText
    seg.words = redistributeWords(text, start: seg.start, end: max(seg.end, seg.start + 0.2))
    seg.timing = seg.edited ? "approx" : "exact"
    return seg
}

public func revertSegment(_ segment: Segment) -> Segment {
    var seg = segment
    seg.text = seg.originalText
    seg.words = redistributeWords(seg.originalText, start: seg.originalStart, end: max(seg.originalEnd, seg.originalStart + 0.2))
    seg.edited = false
    seg.timing = "exact"
    return seg
}

public func makeSnippet(_ segments: [Segment]) -> String {
    guard let first = segments.first(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return "" }
    return String(first.text.prefix(140))
}

/// Combines words from multiple segments, used to build a single transcript for export or refinement.
public func flattenWords(_ segments: [Segment]) -> [Word] {
    segments.flatMap { $0.words }
}

// MARK: - Formatting helpers

public func formatClock(_ seconds: Double, hours: Bool = false) -> String {
    let total = max(0, seconds)
    let h = Int(total) / 3600
    let m = (Int(total) % 3600) / 60
    let s = Int(total) % 60
    return hours ? String(format: "%02d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}

public func formatTimed(_ seconds: Double) -> String {
    let total = max(0, seconds)
    let m = Int(total) / 60
    let s = Int(total) % 60
    return String(format: "%02d:%02d", m, s)
}

// Round the entire timestamp once. A fractional carry must also advance
// seconds, minutes and hours in the editor, clipboard and file serializers.
func timestampString(_ seconds: Double, separator: Character, hours: Bool) -> String {
    let safe = seconds.isFinite && seconds <= Double(Int.max / 1001) ? max(0, seconds) : 0
    let milliseconds = Int((safe * 1_000).rounded())
    let whole = milliseconds / 1_000
    let minutes = hours ? (whole / 60) % 60 : whole / 60
    let prefix = hours ? String(format: "%02ld:", whole / 3600) : ""
    return prefix + String(format: "%02ld:%02ld", minutes, whole % 60)
        + String(separator) + String(format: "%03ld", milliseconds % 1_000)
}

public func formatTimestamp(_ seconds: Double, separator: Character) -> String {
    timestampString(seconds, separator: separator, hours: true)
}

public func formatTimestampShort(_ seconds: Double, separator: Character) -> String {
    timestampString(seconds, separator: separator, hours: false)
}

public func formatSizeMB(_ bytes: Int64) -> String {
    String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
}

/// Converts Latin digits to Persian digits for counts and durations in the Persian interface.
public func persianDigits(_ text: String) -> String {
    let map: [Character: Character] = ["0": "۰", "1": "۱", "2": "۲", "3": "۳", "4": "۴", "5": "۵", "6": "۶", "7": "۷", "8": "۸", "9": "۹"]
    return String(text.map { map[$0] ?? $0 })
}
