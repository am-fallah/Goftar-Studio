// Self-sizing NSTextView wrapper used by Transcript Studio for mixed Persian/English editing.
// Natural base direction lets each paragraph align by its first strong character; Persian text
// uses Vazirmatn while Latin text uses the system font.
import SwiftUI
import AppKit
import GoftarKit

struct EditableTextView: NSViewRepresentable {
    let text: SwiftUI.Binding<String>
    var fontSize: CGFloat = 16
    var weight: NSFont.Weight = .regular
    var textColor: NSColor = .labelColor
    var lineSpacing: CGFloat = 6
    var onBeginEditing: (() -> Void)? = nil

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

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        tv.identifier = NSUserInterfaceItemIdentifier("GoftarText")
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isEditable = true
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.backgroundColor = .clear
        tv.textContainerInset = NSSize(width: 0, height: 3)
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        _ = tv.layoutManager
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.heightTracksTextView = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.usesFontPanel = false
        tv.usesFindBar = false
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        let state = context.coordinator
        state.parent = self
        guard !tv.hasMarkedText() else { return }
        let string = text.wrappedValue
        let changed = tv.string != string
        if changed {
            let selected = tv.selectedRange()
            tv.string = string
            let length = (string as NSString).length
            tv.setSelectedRange(NSRange(location: min(selected.location, length), length: 0))
        }
        if changed || state.lastText != string || state.spacing != lineSpacing ||
            state.color != textColor || state.fontSize != fontSize {
            let str = string as NSString
            let storage = tv.textStorage
            var start = 0
            let insertion = tv.selectedRange().location
            storage?.beginEditing()
            repeat {
                let range = str.paragraphRange(for: NSRange(location: start, length: 0))
                let line = str.substring(with: range)
                let rtl = TextStyle.textDirection(line) == "rtl"
                let font = Self.font(for: line, size: fontSize, weight: weight)
                let style = NSMutableParagraphStyle()
                style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
                style.alignment = rtl ? .right : .left
                style.lineSpacing = lineSpacing
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor, .paragraphStyle: style]
                if range.length > 0 { storage?.setAttributes(attrs, range: range) }
                if insertion >= start && insertion <= NSMaxRange(range) {
                    tv.defaultParagraphStyle = style
                    tv.typingAttributes = attrs
                }
                start = NSMaxRange(range)
            } while start < str.length
            storage?.endEditing()
            tv.insertionPointColor = textColor
            state.color = textColor
            state.spacing = lineSpacing
            state.fontSize = fontSize
            state.lastText = string
        }
    }

    // Use the actual proposed width. Manual deductions for gutters and sidebar
    // controls used to leave invisible wrapped lines in narrow and RTL layouts.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        guard let container = tv.textContainer, let layout = tv.layoutManager else { return nil }
        let available = max(1, width - 2 * tv.textContainerInset.width)
        if abs(container.containerSize.width - available) > 0.1 {
            container.containerSize = CGSize(width: available, height: CGFloat.greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let bottom = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: ceil(max(fontSize * 1.4, bottom)) + 2 * tv.textContainerInset.height + 2)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditableTextView
        var lastText: String?
        var fontSize: CGFloat = -1
        var spacing: CGFloat = -1
        var color: NSColor?
        init(_ p: EditableTextView) { parent = p }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, !tv.hasMarkedText() else { return }
            if parent.text.wrappedValue != tv.string { parent.text.wrappedValue = tv.string }
            tv.invalidateIntrinsicContentSize()
        }
        func textDidBeginEditing(_ notification: Notification) { parent.onBeginEditing?() }
    }
}

/// Accept seconds or clock fields in either script, including the Persian decimal separator.
func parseCueTime(_ input: String) -> Double? {
    let cleaned = persianDigitsToASCII(input.trimmingCharacters(in: .whitespacesAndNewlines))
        .replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "٫", with: ".")
    let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var seconds = 0.0
    for (index, part) in parts.enumerated() {
        guard !part.isEmpty, part.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(part), value.isFinite, value >= 0,
              index == 0 || value < 60,
              index == parts.count - 1 || !part.contains(".") else { return nil }
        seconds = seconds * 60 + value
    }
    return seconds <= Double(Int.max / 1001) ? seconds : nil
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
