// Shared Carbon controls: buttons, pills, cards, search field, waveform and status marks.
import SwiftUI
import AppKit

// MARK: - Button styles

struct CarbonButtonStyle: ButtonStyle {
    enum Variant { case primary, secondary, ghost, danger, record, subtle }
    var variant: Variant = .secondary
    var compact: Bool = false
    var fullWidth: Bool = false
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _enabled = SwiftUI.Environment(\.isEnabled)
    private var enabled: Bool { _enabled.wrappedValue }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 5 : 7)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .foregroundStyle(foreground)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(background(pressed: configuration.isPressed))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(border, lineWidth: variant == .ghost || variant == .primary || variant == .danger || variant == .record ? 0 : 1)
            )
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .focusEffectDisabled()
    }

    private var foreground: Color {
        switch variant {
        case .primary, .danger, .record: return .white
        case .secondary, .subtle: return theme.text
        case .ghost: return theme.accentText
        }
    }
    private var border: Color {
        switch variant {
        case .secondary, .subtle: return theme.hairlineStrong
        default: return .clear
        }
    }
    private func background(pressed: Bool) -> Color {
        switch variant {
        case .primary: return pressed ? theme.accent.opacity(0.82) : theme.accent
        case .danger: return pressed ? theme.red.opacity(0.82) : theme.red.opacity(0.9)
        case .record: return pressed ? theme.record.opacity(0.82) : theme.record
        case .secondary: return pressed ? theme.hover.opacity(1.6) : theme.raised
        case .subtle: return pressed ? theme.control : theme.control
        case .ghost: return pressed ? theme.accentSoft : .clear
        }
    }
}

struct CarbonIconButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var prominent: Bool = false
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _enabled = SwiftUI.Environment(\.isEnabled)
    private var enabled: Bool { _enabled.wrappedValue }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(prominent ? theme.accentText : theme.text2)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? theme.hover : (prominent ? theme.accentSoft : Color.clear))
            )
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .focusEffectDisabled()
    }
}

// MARK: - Pills and marks

struct Pill: View {
    let text: String
    var tint: Color? = nil
    var filled: Bool = false
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        let c = tint ?? theme.text2
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(filled ? .white : c)
            .background(
                Capsule(style: .continuous)
                    .fill(filled ? c : c.opacity(theme.isDark ? 0.18 : 0.11))
            )
    }
}

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

struct Hairline: View {
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View { Rectangle().fill(theme.hairline).frame(height: 1) }
}

// MARK: - Cards

struct CarbonCard<Content: View>: View {
    var padding: CGFloat = 0
    var fill: Color? = nil
    var radius: CGFloat = 10
    @ViewBuilder var content: () -> Content
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        content()
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill ?? theme.raised))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
    }
}

struct SectionLabel: View {
    let text: String
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    var trailing: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(app.settings.uiLanguage == .fa ? text : text.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .tracking(app.settings.uiLanguage == .fa ? 0 : 0.4)
                .foregroundStyle(theme.text3)
            Spacer()
            if let t = trailing {
                Text(t).font(.system(size: 11.5)).foregroundStyle(theme.text3)
            }
        }
    }
}

// MARK: - Icon helper

struct CarbonIcon: View {
    let name: String
    var size: CGFloat = 14
    var weight: Font.Weight = .medium
    var body: some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .symbolRenderingMode(.monochrome)
            .frame(width: size + 4, height: size + 4)
    }
}

// MARK: - Search field

struct CarbonSearchField: View {
    let placeholder: String
    private let _text: SwiftUI.Binding<String>
    private var text: String {
        get { _text.wrappedValue }
        nonmutating set { _text.wrappedValue = newValue }
    }
    var width: CGFloat? = 220
    init(placeholder: String, text: SwiftUI.Binding<String>, width: CGFloat? = 220) {
        self.placeholder = placeholder
        self._text = text
        self.width = width
    }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    var body: some View {
        HStack(spacing: 6) {
            CarbonIcon(name: "magnifyingglass", size: 12.5).foregroundStyle(theme.text3)
            TextField(placeholder, text: _text)
                .textFieldStyle(.plain)
                .font(app.font(13))
                .foregroundStyle(theme.text)
            if !text.isEmpty {
                Button { text = "" } label: {
                    CarbonIcon(name: "xmark.circle.fill", size: 12.5).foregroundStyle(theme.text3)
                }.buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(width: width, height: 29)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
    }
}

// MARK: - Toggle / segmented controls matching Carbon

struct CarbonToggleStyle: ToggleStyle {
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    func makeBody(configuration: Configuration) -> some View {
        Button {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { configuration.isOn.toggle() }
            else { withAnimation(.easeInOut(duration: 0.14)) { configuration.isOn.toggle() } }
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? theme.accent : theme.hairlineStrong).frame(width: 36, height: 21)
                Circle().fill(Color.white).frame(width: 17, height: 17).padding(2)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
            }
        }
        .buttonStyle(.plain)
        .labelsHidden()
    }
}

struct CarbonSegmented<T: Hashable>: View {
    let options: [(T, String)]
    private let _selection: SwiftUI.Binding<T>
    private var selection: T {
        get { _selection.wrappedValue }
        nonmutating set { _selection.wrappedValue = newValue }
    }
    init(options: [(T, String)], selection: SwiftUI.Binding<T>) {
        self.options = options
        self._selection = selection
    }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let opt = options[i]
                Button { selection = opt.0 } label: {
                    Text(opt.1)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .foregroundStyle(selection == opt.0 ? theme.accentText : theme.text2)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selection == opt.0 ? theme.raised : Color.clear)
                                .shadow(color: selection == opt.0 ? .black.opacity(theme.isDark ? 0.35 : 0.08) : .clear, radius: 1, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.control))
    }
}

// MARK: - Toast

struct ToastView: View {
    let message: String
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        HStack(spacing: 8) {
            CarbonIcon(name: "checkmark.circle.fill", size: 14).foregroundStyle(theme.green)
            Text(message).font(.system(size: 13, weight: .medium)).foregroundStyle(theme.text).lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.raised).shadow(color: .black.opacity(0.16), radius: 9, y: 3))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
    }
}

// MARK: - Waveform

/// Deterministic decorative waveform for a duration; live level is overlaid for recording.
struct WaveformView: View {
    var seed: Int = 7
    var bars: Int = 120
    var progress: Double? = nil
    var live: [Float]? = nil
    var level: Float? = nil
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private func value(_ i: Int) -> Double {
        if let l = live, !l.isEmpty { return Double(l[min(l.count - 1, i * l.count / max(1, bars))]) }
        let x = Double(i) * 0.37 + Double(seed) * 1.137
        let a = abs(sin(x) * 0.55 + sin(x * 0.23 + Double(seed)) * 0.3 + sin(x * 2.71) * 0.15)
        return min(1, 0.12 + a * 0.88)
    }

    var body: some View {
        Canvas { ctx, size in
            let n = bars
            let gap: CGFloat = 2.2
            let w = max(1.5, (size.width - gap * CGFloat(n - 1)) / CGFloat(n))
            for i in 0..<n {
                let v = value(i)
                let h = max(2.0, CGFloat(v) * size.height)
                let rect = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
                let played = progress.map { Double(i) / Double(n) <= $0 } ?? true
                let color: Color
                if live != nil {
                    color = theme.accent.opacity(0.35 + 0.65 * v)
                } else {
                    color = played ? theme.accent.opacity(0.9) : theme.text3.opacity(0.42)
                }
                ctx.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(color))
            }
        }
    }
}

/// Live Recording waveform: neutral baseline and dots when idle, thin real-PCM bars while recording,
/// frozen dimmed bars when paused, inert grey bars while processing and static bars when completed.
/// There is no timer, noise generator or idle animation, so idle CPU cost is zero and Reduce Motion is
/// respected by construction.
struct LiveWaveformView: View {
    let bars: [Float]
    let status: LiveStatus
    var capacity: Int = 64
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }

    private var idle: Bool {
        status == .ready || status == .starting || status == .denied || status == .error || status == .nosignal
    }

    var body: some View {
        Canvas { ctx, size in
            let midY = size.height / 2
            let baseline = CGRect(x: 0, y: midY - 0.5, width: size.width, height: 1)
            ctx.fill(Path(roundedRect: baseline, cornerRadius: 0.5), with: .color(theme.hairline))

            if bars.isEmpty {
                // Idle: evenly spaced neutral dots resting on the baseline. No simulated activity.
                let n = max(12, Int(size.width / 10))
                let gap = n > 1 ? size.width / CGFloat(n - 1) : 0
                let r: CGFloat = 1.3
                for i in 0..<n {
                    let x = CGFloat(i) * gap
                    let rect = CGRect(x: x - r, y: midY - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(theme.text3.opacity(status == .ready ? 0.55 : 0.32)))
                }
                return
            }

            let slot = size.width / CGFloat(capacity)
            let barW = min(3.2, max(1.8, slot * 0.44))
            let values: [Float] = bars.count >= capacity ? Array(bars.suffix(capacity)) : Array(repeating: 0, count: capacity - bars.count) + bars
            let maxH = max(2, size.height - 8)
            let color: Color
            switch status {
            case .listening: color = theme.accent
            case .paused: color = theme.accent.opacity(0.55)
            case .processing, .starting: color = theme.text3.opacity(0.55)
            case .completed: color = theme.text3.opacity(0.75)
            default: color = theme.text3.opacity(0.5)
            }
            for (i, v) in values.enumerated() {
                let h = max(2.0, CGFloat(min(1, max(0, v))) * maxH)
                let x = CGFloat(i) * slot + (slot - barW) / 2
                let rect = CGRect(x: x, y: midY - h / 2, width: barW, height: h)
                ctx.fill(Path(roundedRect: rect, cornerRadius: barW / 2), with: .color(color))
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

// MARK: - Key-value rows (transcript inspector, about, etc.)

struct InfoRow: View {
    let label: String
    let value: String
    var mono: Bool = false
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(app.font(12.5)).foregroundStyle(theme.text2)
            Spacer(minLength: 8)
            Text(value)
                .font(mono ? .system(size: 12, design: .monospaced) : app.font(12.5, .medium))
                .foregroundStyle(theme.text)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
    }
}

/// Labeled settings row used across Settings.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    private let _isOn: SwiftUI.Binding<Bool>
    private var isOn: Bool {
        get { _isOn.wrappedValue }
        nonmutating set { _isOn.wrappedValue = newValue }
    }
    init(title: String, subtitle: String? = nil, isOn: SwiftUI.Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(app.font(13, .medium)).foregroundStyle(theme.text)
                if let s = subtitle { Text(s).font(app.font(11.5)).foregroundStyle(theme.text2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            Toggle("", isOn: _isOn).toggleStyle(CarbonToggleStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct RowDivider: View {
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    var body: some View { Rectangle().fill(theme.hairline).frame(height: 1).padding(.leading, 14) }
}

// MARK: - Empty state

struct EmptyStateView: View {
    let icon: String
    let title: String
    let bodyText: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }
    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.accentSoft).frame(width: 64, height: 64)
                CarbonIcon(name: icon, size: 24, weight: .regular).foregroundStyle(theme.accentText)
            }
            Text(title).font(app.font(17, .semibold)).foregroundStyle(theme.text).multilineTextAlignment(.center)
            Text(bodyText).font(app.font(13)).foregroundStyle(theme.text2).multilineTextAlignment(.center).frame(maxWidth: 380).fixedSize(horizontal: false, vertical: true)
            if let at = actionTitle, let act = action {
                Button(at, action: act).buttonStyle(CarbonButtonStyle(variant: .primary)).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

// MARK: - Flow layout for tag rows

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: min(maxX, maxW == .infinity ? maxX : maxW), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
