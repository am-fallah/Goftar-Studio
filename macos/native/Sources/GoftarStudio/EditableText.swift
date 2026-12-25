// Self-sizing NSTextView wrapper used by Transcript Studio for mixed Persian/English editing.
// Natural base direction lets each paragraph align by its first strong character; Persian text
// uses Vazirmatn while Latin text uses the system font.
import SwiftUI
import AppKit
import GoftarKit

struct EditableTextView: NSViewRepresentable {
    private let _text: SwiftUI.Binding<String>
    private let _height: SwiftUI.Binding<CGFloat>
    var fontSize: CGFloat = 16
    var weight: NSFont.Weight = .regular
    var textColor: NSColor = .labelColor
    var lineSpacing: CGFloat = 6
    var width: CGFloat
    var onBeginEditing: (() -> Void)? = nil
    var onEndEditing: (() -> Void)? = nil

    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }
    private var height: CGFloat {
        get { _height.wrappedValue }
        nonmutating set { _height.wrappedValue = newValue }
    }

    init(text: SwiftUI.Binding<String>, fontSize: CGFloat = 16, weight: NSFont.Weight = .regular, textColor: NSColor = .labelColor, lineSpacing: CGFloat = 6, width: CGFloat, height: SwiftUI.Binding<CGFloat>, onBeginEditing: (() -> Void)? = nil, onEndEditing: (() -> Void)? = nil) {
        self._text = text
        self._height = height
        self.fontSize = fontSize
        self.weight = weight
        self.textColor = textColor
        self.lineSpacing = lineSpacing
        self.width = width
        self.onBeginEditing = onBeginEditing
        self.onEndEditing = onEndEditing
    }

    static func font(for text: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if TextStyle.containsPersian(text) || text.contains("\u{200C}") {
            let name: String
            switch weight {
            case .bold, .heavy, .black: name = "Vazirmatn-Bold"
            case .semibold: name = "Vazirmatn-SemiBold"
            case .medium: name = "Vazirmatn-Medium"
            default: name = "Vazirmatn-Regular"
            }
            if let f = NSFont(name: name, size: size) { return f }
        }
        return NSFont.systemFont(ofSize: size, weight: weight)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true

        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 30))
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isEditable = true
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textContainerInset = NSSize(width: 0, height: 3)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        if let tc = tv.textContainer {
            tc.lineFragmentPadding = 0
            tc.widthTracksTextView = false
            tc.containerSize = NSSize(width: max(40, width), height: CGFloat.greatestFiniteMagnitude)
        }
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.usesFontPanel = false
        tv.usesFindBar = false
        _ = tv.layoutManager // force TextKit 1 layout for reliable measurement
        scroll.documentView = tv
        context.coordinator.textView = tv
        DispatchQueue.main.async { self.apply(to: tv, coordinator: context.coordinator, resizeBinding: true) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        let changed = tv.string != text
        if changed {
            let selected = tv.selectedRange()
            tv.string = text
            let len = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(selected.location, len), length: 0))
        }
        apply(to: tv, coordinator: context.coordinator, resizeBinding: changed || context.coordinator.lastWidth != width || context.coordinator.lastFont != fontSize)
        
    }

    /// Deterministic text height for the given width, used by the transcript and cue rows so layout never waits on an asynchronous callback.
    static func measureHeight(text: String, width: CGFloat, fontSize: CGFloat, lineSpacing: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        let w = max(40, width)
        let font = Self.font(for: text, size: fontSize, weight: weight)
        let para = paragraphStyle(for: text, lineSpacing: lineSpacing)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
        let rect = (text as NSString).boundingRect(with: NSSize(width: w, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        return ceil(rect.height) + 10
    }

    static func paragraphStyle(for text: String, lineSpacing: CGFloat) -> NSMutableParagraphStyle {
        let rtl = TextStyle.textDirection(text) == "rtl"
        let para = NSMutableParagraphStyle()
        para.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        para.lineSpacing = lineSpacing
        para.paragraphSpacing = 0
        para.alignment = rtl ? .right : .left
        return para
    }

    private func apply(to tv: NSTextView, coordinator: Coordinator, resizeBinding: Bool) {
        let font = Self.font(for: text, size: fontSize, weight: weight)
        let para = Self.paragraphStyle(for: text, lineSpacing: lineSpacing)
        let rtl = para.baseWritingDirection == .rightToLeft
        let needsAttrs = tv.font != font || coordinator.lastFont != fontSize || coordinator.lastRTL != rtl || coordinator.lastSpacing != lineSpacing
        if needsAttrs {
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor, .paragraphStyle: para]
            if let storage = tv.textStorage {
                storage.beginEditing()
                storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                storage.endEditing()
            }
            // Typing attributes for newly typed text
            tv.typingAttributes = attrs
            tv.font = font
            tv.textColor = textColor
            tv.defaultParagraphStyle = para
            coordinator.lastSpacing = lineSpacing
        } else if tv.textColor != textColor {
            tv.textColor = textColor
        }
        coordinator.lastRTL = rtl
        if let tc = tv.textContainer, abs(tc.containerSize.width - max(40, width)) > 0.5 {
            tc.containerSize = NSSize(width: max(40, width), height: CGFloat.greatestFiniteMagnitude)
        }
        if tv.frame.width != width { tv.frame.size.width = width }
        coordinator.lastWidth = width
        coordinator.lastFont = fontSize
        if resizeBinding {
            coordinator.recomputeHeight(binding: _height, text: text, fontSize: fontSize, lineSpacing: lineSpacing, width: width)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditableTextView
        weak var textView: NSTextView?
        var lastWidth: CGFloat = 0
        var lastFont: CGFloat = 0
        var lastRTL: Bool? = nil
        var lastSpacing: CGFloat = 0
        init(_ p: EditableTextView) { parent = p }

        func recomputeHeight(binding: Binding<CGFloat>, text: String, fontSize: CGFloat, lineSpacing: CGFloat, width: CGFloat) {
            let tv = textView
            let h = EditableTextView.measureHeight(text: text, width: width, fontSize: fontSize, lineSpacing: lineSpacing, weight: parent.weight)
            DispatchQueue.main.async {
                if abs(binding.wrappedValue - h) > 0.5 { binding.wrappedValue = h }
                if let tv = tv, abs(tv.frame.height - h) > 0.5 { tv.frame.size.height = h }
            }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let s = tv.string
            if parent.text != s { parent.text = s }
            let font = EditableTextView.font(for: s, size: parent.fontSize, weight: parent.weight)
            if tv.font != font {
                let para = NSMutableParagraphStyle()
                para.baseWritingDirection = .natural
                para.lineSpacing = parent.lineSpacing
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: parent.textColor, .paragraphStyle: para]
                if let storage = tv.textStorage {
                    storage.beginEditing()
                    storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
                    storage.endEditing()
                }
                tv.typingAttributes = attrs
                tv.font = font
            }
            let binding = parent._height
            recomputeHeight(binding: binding, text: s, fontSize: parent.fontSize, lineSpacing: parent.lineSpacing, width: parent.width)
        }

        func textDidBeginEditing(_ notification: Notification) { parent.onBeginEditing?() }
        func textDidEndEditing(_ notification: Notification) { parent.onEndEditing?() }
    }
}

/// Parses "mm:ss.S" or "hh:mm:ss.S" into seconds; returns nil when invalid.
func parseCueTime(_ input: String) -> Double? {
    let cleaned = persianDigitsToASCII(input.trimmingCharacters(in: .whitespacesAndNewlines)).replacingOccurrences(of: ",", with: ".")
    if cleaned.isEmpty { return nil }
    let parts = cleaned.split(separator: ":").map(String.init)
    var seconds = 0.0
    for p in parts {
        guard let v = Double(p), v >= 0 else { return nil }
        seconds = seconds * 60 + v
    }
    return seconds
}

func persianDigitsToASCII(_ s: String) -> String {
    var out = ""
    for ch in s.unicodeScalars {
        if ch.value >= 0x06F0 && ch.value <= 0x06F9 { out.append(Character(UnicodeScalar(ch.value - 0x06F0 + 48)!)) }
        else if ch.value >= 0x0660 && ch.value <= 0x0669 { out.append(Character(UnicodeScalar(ch.value - 0x0660 + 48)!)) }
        else { out.unicodeScalars.append(ch) }
    }
    return out
}
