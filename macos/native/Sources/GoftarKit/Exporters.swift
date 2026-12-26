// Subtitle cue generation and transcript exports (TXT, Markdown, JSON, CSV, SRT, WebVTT, SBV).
// Mirrors the Web 2.0 Graphite export behaviour: edited vs original text, optional timestamps, speakers, word
// timings, Persian display normalization and Persian digits, plus a global cue offset.
import Foundation

public struct ExportOptions: Sendable, Equatable {
    public var format: ExportFormat = .srt
    public var original: Bool = false
    public var timestamps: Bool = false
    public var speakers: Bool = false
    public var includeWords: Bool = false
    public var applyOffset: Bool = false
    public var normalizePersian: Bool = false
    public var persianDigits: Bool = false
    public var baseName: String = "transcript"
    public init() {}
}

public enum TextStyle {
    public static func normalizePersian(_ text: String) -> String {
        var out = ""
        for ch in text {
            switch ch {
            case "\u{064A}", "\u{0649}": out.append("\u{06CC}")
            case "\u{0643}": out.append("\u{06A9}")
            case "\u{0640}": continue
            default: out.append(ch)
            }
        }
        return out
    }

    public static func toPersianDigits(_ text: String) -> String {
        var out = ""
        for ch in text {
            if let a = ch.asciiValue, a >= 48, a <= 57 { out.append(Character(UnicodeScalar(0x06F0 + UInt32(a - 48))!)) }
            else if let u = ch.unicodeScalars.first?.value, u >= 0x0660, u <= 0x0669 { out.append(Character(UnicodeScalar(0x06F0 + (u - 0x0660))!)) }
            else { out.append(ch) }
        }
        return out
    }

    public static func apply(_ text: String, normalize: Bool, digits: Bool) -> String {
        var out = text
        if normalize { out = normalizePersian(out) }
        if digits { out = toPersianDigits(out) }
        return out
    }

    public static func containsPersian(_ text: String) -> Bool {
        text.unicodeScalars.contains { ($0.value >= 0x0600 && $0.value <= 0x06FF) || ($0.value >= 0x0750 && $0.value <= 0x077F) || ($0.value >= 0xFB50 && $0.value <= 0xFDFF) || ($0.value >= 0xFE70 && $0.value <= 0xFEFF) }
    }

    /// Dominant direction: first strong character decides, falling back to the UI language.
    public static func textDirection(_ text: String) -> String {
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            let v = scalar.value
            if (v >= 0x0600 && v <= 0x06FF) || (v >= 0x0750 && v <= 0x077F) || (v >= 0xFB50 && v <= 0xFDFF) || (v >= 0xFE70 && v <= 0xFEFF) { return "rtl" }
            if CharacterSet.letters.contains(scalar) { return "ltr" }
        }
        return "ltr"
    }
}

public enum Subtitles {
    static let sentenceEnd = try! NSRegularExpression(pattern: #"[.!?…؟।۔]["'»”’)\]]*$"#)

    public static func wrap(_ text: String, maxChars: Int, maxLines: Int) -> String {
        let clean = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return "" }
        let words = clean.split(separator: " ").map(String.init)
        if clean.count <= maxChars || maxLines <= 1 { return clean }
        var lines: [String] = []
        var cur = ""
        for w in words {
            if cur.isEmpty { cur = w }
            else if cur.count + 1 + w.count <= maxChars { cur += " " + w }
            else { lines.append(cur); cur = w }
        }
        if !cur.isEmpty { lines.append(cur) }
        if lines.count <= maxLines { return lines.joined(separator: "\n") }
        let perLine = Int(ceil(Double(words.count) / Double(maxLines)))
        var balanced: [String] = []
        var i = 0
        while i < words.count {
            balanced.append(words[i..<min(words.count, i + perLine)].joined(separator: " "))
            i += perLine
        }
        return balanced.prefix(maxLines).joined(separator: "\n")
    }

    private static func endSentence(_ text: String) -> Bool {
        sentenceEnd.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func makeCue(_ words: [Word]) -> Cue {
        let start = words.first?.start ?? 0
        let end = max(start + 0.01, words.map { $0.end }.max() ?? start + 0.01)
        return Cue(start: start, end: end, text: "")
    }

    /// Generates word-timed cues then normalizes minimum duration, reading hold and non-overlap.
    public static func buildCues(_ segments: [Segment], settings: CueSettings) -> [Cue] {
        let maxChars = max(10, settings.maxChars)
        let maxLines = max(1, min(3, settings.maxLines))
        let maxLen = maxChars * maxLines
        let maxDuration = max(1, settings.maxDuration)
        var raw: [Cue] = []
        for seg in segments {
            let words = cleanWords(seg.words)
            if words.isEmpty {
                if !seg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    raw.append(Cue(start: seg.start, end: max(seg.end, seg.start + 0.5), text: wrap(seg.text, maxChars: maxChars, maxLines: maxLines)))
                }
                continue
            }
            var cur: [Word] = []
            var curLen = 0
            func flush() {
                guard !cur.isEmpty else { return }
                let text = wrap(wordsJoined(cur), maxChars: maxChars, maxLines: maxLines)
                raw.append(Cue(start: cur[0].start, end: max(cur[0].start + 0.01, cur.map { $0.end }.max() ?? 0), text: text))
                cur = []; curLen = 0
            }
            for w in words {
                let addLen = (cur.isEmpty || w.join == true ? 0 : 1) + w.text.count
                let start = cur.isEmpty ? w.start : cur[0].start
                let prev = cur.last
                let exceedsLen = !cur.isEmpty && curLen + addLen > maxLen
                let exceedsDur = !cur.isEmpty && w.end - start > maxDuration
                let pause = (prev.map { w.start - $0.end > 1.2 }) ?? false
                let sentence = (prev.map { endSentence($0.text) && curLen >= min(24, Int(Double(maxLen) * 0.3)) }) ?? false
                if !cur.isEmpty && (exceedsLen || exceedsDur || pause || sentence) { flush() }
                cur.append(w)
                curLen += (cur.count == 1 || w.join == true ? 0 : 1) + w.text.count
            }
            flush()
        }
        // Normalize durations and overlap.
        let minDur = max(0.2, settings.minDuration)
        let hold = max(0, settings.hold)
        if segments.allSatisfy({ $0.start == 0 && $0.end == 0 }) {
            // Typed drafts have no audio clock. Give their editable captions
            // consecutive reading intervals, without inventing word timestamps.
            var cursor = 0.0
            for i in raw.indices {
                let read = min(maxDuration, max(minDur, Double(raw[i].text.count) / 15 + hold))
                raw[i].start = cursor
                cursor += read
                raw[i].end = cursor
            }
            return raw
        }
        var out: [Cue] = []
        for i in raw.indices {
            var c = raw[i]
            c.start = max(0, c.start)
            let nextStart: Double? = i + 1 < raw.count ? max(0, raw[i + 1].start) : nil
            var end = max(c.end, c.start + 0.05)
            if let ns = nextStart, end > ns - 0.01 { end = max(c.start + 0.02, ns - 0.01) }
            let minEnd = c.start + minDur
            if end < minEnd { end = nextStart.map { max(end, min(minEnd, $0 - 0.01)) } ?? minEnd }
            let holdEnd = end + hold
            let held = nextStart.map { min(holdEnd, max(end, $0 - 0.04)) } ?? holdEnd
            if held > end { end = held }
            c.end = end
            out.append(c)
        }
        return out
    }

    public static func shift(_ cues: [Cue], by offset: Double) -> [Cue] {
        guard offset != 0 else { return cues }
        return cues.map { var c = $0; c.start = max(0, c.start + offset); c.end = max(0, c.end + offset); return c }
    }

    public static func formatTimestamp(_ seconds: Double, separator: Character) -> String {
        timestampString(seconds, separator: separator, hours: true)
    }

    private static func sanitize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func formatSRT(_ cues: [Cue]) -> String {
        var blocks: [String] = []
        for (i, c) in cues.enumerated() {
            blocks.append("\(i + 1)\n\(formatTimestamp(c.start, separator: ",")) --> \(formatTimestamp(c.end, separator: ","))\n\(sanitize(c.text))\n")
        }
        return blocks.joined(separator: "\n")
    }

    public static func formatVTT(_ cues: [Cue]) -> String {
        var blocks: [String] = []
        for c in cues {
            blocks.append("\(formatTimestamp(c.start, separator: ".")) --> \(formatTimestamp(c.end, separator: "."))\n\(sanitize(c.text).replacingOccurrences(of: "-->", with: "→"))\n")
        }
        return "WEBVTT\n\n" + blocks.joined(separator: "\n")
    }

    public static func formatSBV(_ cues: [Cue]) -> String {
        func ts(_ s: Double) -> String { let t = formatTimestamp(s, separator: "."); return t.hasPrefix("0") ? String(t.dropFirst()) : t }
        return cues.map { "\(ts($0.start)),\(ts($0.end))\n\(sanitize($0.text))\n" }.joined(separator: "\n")
    }
}

public enum Exporters {
    static func style(_ text: String, _ o: ExportOptions) -> String { TextStyle.apply(text, normalize: o.normalizePersian, digits: o.persianDigits) }
    static func round3(_ n: Double) -> Double { (n * 1000).rounded() / 1000 }

    static func exportSegments(_ project: Project, _ o: ExportOptions) -> [Segment] {
        guard o.original else { return project.segments }
        return project.segments.map { s in
            var c = s
            c.text = s.originalText
            c.start = s.originalStart
            c.end = s.originalEnd
            c.words = redistributeWords(s.originalText, start: s.originalStart, end: max(s.originalEnd, s.originalStart + 0.2))
            c.edited = false
            return c
        }
    }

    static func exportCues(_ project: Project, _ o: ExportOptions) -> [Cue] {
        let segs = exportSegments(project, o)
        let base: [Cue]
        if !o.original, let custom = project.cues { base = custom } else { base = Subtitles.buildCues(segs, settings: project.cueSettings) }
        return base.map { var c = $0; c.text = style(c.text, o); return c }
    }

    static func clockHours(_ s: Double) -> String {
        let total = max(0, s)
        return String(format: "%02d:%02d:%02d", Int(total) / 3600, (Int(total) % 3600) / 60, Int(total) % 60)
    }

    public static func txt(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        let offset = o.applyOffset ? project.offset : 0
        var blocks: [(Segment, String)] = []
        for seg in segs {
            let text = style(seg.text, o).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            var head = ""
            if o.timestamps { head += "[\(clockHours(seg.start + offset))] " }
            if o.speakers, let sp = seg.speaker, !sp.isEmpty { head += "\(sp): " }
            blocks.append((seg, head + text))
        }
        var out = ""
        for (i, b) in blocks.enumerated() {
            if i > 0 { out += b.0.paraBreakBefore ? "\n\n" : "\n" }
            out += b.1
        }
        return out.isEmpty ? "" : out + "\n"
    }

    public static func markdown(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        let offset = o.applyOffset ? project.offset : 0
        var lines = ["# \(project.name)", ""]
        var meta: [String] = []
        if let lang = project.language.asr ?? project.language.detected, !lang.isEmpty { meta.append("Language: \(lang)") }
        meta.append("Duration: \(clockHours(project.duration))")
        if !project.sourceName.isEmpty { meta.append("Source: \(project.sourceName)") }
        lines.append("> " + meta.joined(separator: " · "))
        lines.append("")
        var groups: [[String]] = []
        var cur: [String] = []
        for seg in segs {
            let text = style(seg.text, o).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if !cur.isEmpty && seg.paraBreakBefore { groups.append(cur); cur = [] }
            var line = ""
            if o.speakers, let sp = seg.speaker, !sp.isEmpty { line += "**\(sp)** " }
            if o.timestamps { line += "`\(clockHours(seg.start + offset))` " }
            line += text
            cur.append(line)
        }
        if !cur.isEmpty { groups.append(cur) }
        for g in groups { lines.append(g.joined(separator: "\n\n")); lines.append("") }
        return lines.joined(separator: "\n").replacingOccurrences(of: #"\n+$"#, with: "\n", options: .regularExpression)
    }

    static func csvCell(_ s: String) -> String {
        if s.contains("\"") || s.contains(",") || s.contains("\n") || s.contains("\r") { return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        return s
    }

    public static func csv(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        let offset = o.applyOffset ? project.offset : 0
        var header = ["index"]
        if o.timestamps { header += ["start", "end", "duration", "start_seconds", "end_seconds"] }
        header.append("text")
        if o.original { header += ["original_text", "edited", "refined"] }
        if o.speakers { header.append("speaker") }
        if o.timestamps { header.append("paragraph_start") }
        var rows = [header.joined(separator: ",")]
        let iso = ISO8601DateFormatter()
        for (i, seg) in segs.enumerated() {
            let start = max(0, seg.start + offset)
            let end = max(start, seg.end + offset)
            var row: [String] = ["\(i + 1)"]
            if o.timestamps { row += [Subtitles.formatTimestamp(start, separator: "."), Subtitles.formatTimestamp(end, separator: "."), "\(round3(end - start))", "\(round3(start))", "\(round3(end))"] }
            row.append(style(seg.text, o))
            if o.original { row += [seg.originalText, seg.edited ? "true" : "false", seg.refined ? "true" : "false"] }
            if o.speakers { row.append(seg.speaker ?? "") }
            if o.timestamps { row.append(seg.paraBreakBefore ? "true" : "false") }
            _ = iso
            rows.append(row.map(csvCell).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    public static func json(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        let offset = o.applyOffset ? project.offset : 0
        let cues = Subtitles.shift(exportCues(project, o), by: offset)
        let iso = ISO8601DateFormatter()
        var lang: [String: Any] = [:]
        if let a = project.language.asr { lang["asr"] = a }
        if let d = project.language.detected { lang["detected"] = d }
        if let c = project.language.confidence { lang["confidence"] = c }
        let segArray: [[String: Any]] = segs.enumerated().map { (i, s) in
            var d: [String: Any] = [
                "index": i + 1,
                "start": round3(s.start + offset),
                "end": round3(s.end + offset),
                "text": style(s.text, o),
                "timing": s.timing,
                "paragraphStart": s.paraBreakBefore
            ]
            if o.original { d["originalText"] = s.originalText; d["edited"] = s.edited; d["refined"] = s.refined }
            if o.speakers, let sp = s.speaker { d["speaker"] = sp }
            if o.includeWords {
                d["words"] = s.words.map { w -> [String: Any] in
                    var wd: [String: Any] = ["text": w.text, "start": round3(w.start + offset), "end": round3(w.end + offset)]
                    if w.join == true { wd["join"] = true }
                    return wd
                }
            }
            return d
        }
        let payload: [String: Any] = [
            "schema": "goftar.export.v1",
            "exportedAt": iso.string(from: Date()),
            "variant": o.original ? "original" : "edited",
            "project": [
                "id": project.id,
                "name": project.name,
                "createdAt": iso.string(from: project.createdAt),
                "updatedAt": iso.string(from: project.updatedAt),
                "language": lang,
                "config": ["model": project.modelId, "quality": project.quality.rawValue, "asrLanguage": project.language.asr ?? ""],
                "source": ["kind": project.kind.rawValue, "name": project.sourceName, "duration": round3(project.duration), "container": (project.mediaPath != nil ? URL(fileURLWithPath: project.mediaPath!).pathExtension.uppercased() : NSNull()) as Any],
                "refined": project.refined,
                "offset": project.offset
            ],
            "segments": segArray,
            "cues": cues.enumerated().map { (i, c) -> [String: Any] in ["index": i + 1, "start": round3(c.start), "end": round3(c.end), "text": c.text] },
            "text": segs.map { style($0.text, o) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8).map { $0 + "\n" } ?? "{}\n"
    }

    public static func render(_ project: Project, _ o: ExportOptions) -> String {
        let offset = o.applyOffset ? project.offset : 0
        switch o.format {
        case .txt: return txt(project, o)
        case .md: return markdown(project, o)
        case .json: return json(project, o)
        case .csv: return csv(project, o)
        case .srt: return Subtitles.formatSRT(Subtitles.shift(exportCues(project, o), by: offset))
        case .vtt: return Subtitles.formatVTT(Subtitles.shift(exportCues(project, o), by: offset))
        case .sbv: return Subtitles.formatSBV(Subtitles.shift(exportCues(project, o), by: offset))
        }
    }

    public static func defaultBaseName(_ project: Project) -> String {
        let n = project.sourceName.isEmpty ? (project.name.isEmpty ? "transcript" : project.name) : project.sourceName
        let base = (n as NSString).deletingPathExtension
        return base.isEmpty ? "transcript" : base
    }
}
