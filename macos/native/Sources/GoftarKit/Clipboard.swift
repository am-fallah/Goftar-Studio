// Clipboard renderers for Transcript Studio. Every profile reuses the export serializers so copy and
// export can never drift apart, while keeping the stored transcript untouched. Copy output is raw
// edited text by default: Persian letter normalization and Persian digits are export display options,
// not silent clipboard transformations (ZWNJ, punctuation and mixed-script runs survive verbatim).
import Foundation

public enum TranscriptCopyKind: String, CaseIterable, Sendable {
    case cleanText, paragraphs, continuous, timestamps, speakers, markdown, srt, vtt, sbv

    public var titleKey: String { "copy.kind.\(rawValue)" }
    public var isSubtitle: Bool { self == .srt || self == .vtt || self == .sbv }
}

public enum TranscriptClipboard {
    /// Base options for clipboard output. Timing offset is honoured for timed profiles; visual
    /// normalization options stay off so the stored text is copied exactly as edited.
    public static func options(for kind: TranscriptCopyKind, original: Bool = false, applyOffset: Bool = true) -> ExportOptions {
        var o = ExportOptions()
        o.original = original
        o.timestamps = kind == .timestamps
        // Speaker labels are their own profile, and Markdown keeps them in bold when the transcript has them.
        o.speakers = kind == .speakers || kind == .markdown
        o.applyOffset = applyOffset
        o.normalizePersian = false
        o.persianDigits = false
        switch kind {
        case .cleanText, .paragraphs, .continuous, .timestamps, .speakers: o.format = .txt
        case .markdown: o.format = .md
        case .srt: o.format = .srt
        case .vtt: o.format = .vtt
        case .sbv: o.format = .sbv
        }
        return o
    }

    /// Renders a full transcript (or a supplied subset) for the clipboard.
    public static func render(project: Project, kind: TranscriptCopyKind, original: Bool = false, segments: [Segment]? = nil) -> String {
        var p = project
        if let segs = segments {
            p.segments = segs
            // A copied subset must not reuse project-wide custom cues.
            p.cues = nil
        }
        let o = options(for: kind, original: original)
        switch kind {
        case .paragraphs:
            return Exporters.paragraphs(p, o)
        case .continuous:
            return Exporters.continuous(p, o)
        default:
            return Exporters.render(p, o)
        }
    }

    /// Renders one paragraph for the clipboard, used by paragraph context menus and the hover Copy button.
    public static func renderSegment(_ segment: Segment, kind: TranscriptCopyKind, original: Bool = false) -> String {
        let raw = (original ? segment.originalText : segment.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let start = original ? segment.originalStart : segment.start
        let end = original ? segment.originalEnd : segment.end
        let speaker = (segment.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .cleanText, .paragraphs:
            return raw
        case .continuous:
            return raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        case .timestamps:
            return "[\(Exporters.clockHours(start))] " + raw
        case .speakers:
            return speaker.isEmpty ? raw : "\(speaker): \(raw)"
        case .markdown:
            var line = ""
            if !speaker.isEmpty { line += "**\(speaker)** " }
            return line + raw
        case .srt, .vtt, .sbv:
            var seg = segment
            seg.start = max(0, start)
            seg.end = max(seg.start, end)
            seg.text = raw
            let p = Project(name: "paragraph", kind: .audio, sourceName: "", duration: max(seg.end, seg.start), segments: [seg], snippet: "")
            return Exporters.render(p, options(for: kind, original: original, applyOffset: false))
                .trimmingCharacters(in: .newlines)
        }
    }

    public static func hasSpeakers(_ project: Project) -> Bool {
        project.segments.contains { ($0.speaker ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    }
}

public extension Exporters {
    /// Every non-empty paragraph separated by a blank line, regardless of the original line-break hints.
    static func paragraphs(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        let offset = o.applyOffset ? project.offset : 0
        var blocks: [String] = []
        for seg in segs {
            let text = style(seg.text, o).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            var head = ""
            if o.timestamps { head += "[\(clockHours(seg.start + offset))] " }
            if o.speakers, let sp = seg.speaker, !sp.isEmpty { head += "\(sp): " }
            blocks.append(head + text)
        }
        return blocks.isEmpty ? "" : blocks.joined(separator: "\n\n") + "\n"
    }

    /// Flowing text with paragraph and line breaks collapsed to single spaces. ZWNJ and other
    /// non-whitespace Unicode scalars are preserved.
    static func continuous(_ project: Project, _ o: ExportOptions) -> String {
        let segs = exportSegments(project, o)
        var pieces: [String] = []
        for seg in segs {
            let raw = style(seg.text, o)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { pieces.append(raw) }
        }
        return pieces.joined(separator: " ")
    }
}
