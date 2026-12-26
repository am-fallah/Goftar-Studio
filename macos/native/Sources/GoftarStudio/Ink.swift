// Carbon uses one set of unmodified, appearance-specific Ink PNGs. Decode
// the exact representation so switching screens never reuses a stale 1x image.
import SwiftUI
import AppKit

enum Ink: String, CaseIterable {
    case liveReady = "GoftarLiveReady"
    case mediaImport = "GoftarMediaImport"
    case transcriptEmpty = "GoftarTranscriptEmpty"
    case libraryEmpty = "GoftarLibraryEmpty"
    case modelPacks = "GoftarModelPacks"
    case searchEmpty = "GoftarSearchEmpty"
    case takeSaved = "GoftarTakeSaved"
    case modelOffline = "GoftarModelOffline"

    var width: CGFloat {
        switch self {
        case .liveReady: return 344
        case .mediaImport: return 320
        case .transcriptEmpty, .libraryEmpty: return 300
        case .modelPacks: return 224
        case .searchEmpty: return 230
        case .takeSaved: return 160
        case .modelOffline: return 244
        }
    }

    private static let cache: NSCache<NSString, NSBitmapImageRep> = {
        let c = NSCache<NSString, NSBitmapImageRep>()
        c.totalCostLimit = 8 * 1024 * 1024
        return c
    }()

    func image(scheme: ColorScheme, scale: CGFloat) -> CGImage? {
        let name = rawValue + (scheme == .dark ? "-Dark" : "-Light") + (scale > 1 ? "@2x" : "") + ".png"
        if let bitmap = Self.cache.object(forKey: name as NSString) { return bitmap.cgImage }
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("GoftarArt").appendingPathComponent(name),
              let data = try? Data(contentsOf: file), let bitmap = NSBitmapImageRep(data: data) else { return nil }
        Self.cache.setObject(bitmap, forKey: name as NSString, cost: bitmap.bytesPerRow * bitmap.pixelsHigh)
        return bitmap.cgImage
    }
}

struct InkIllustration: View {
    private let art: Ink
    private let width: CGFloat
    private var scheme = SwiftUI.Environment(\.colorScheme)
    private var scale = SwiftUI.Environment(\.displayScale)

    init(_ art: Ink, width: CGFloat? = nil) {
        self.art = art
        self.width = width ?? art.width
    }

    var body: some View {
        if let image = art.image(scheme: scheme.wrappedValue, scale: scale.wrappedValue) {
            Image(decorative: image, scale: scale.wrappedValue > 1 ? 2 : 1)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .aspectRatio(9 / 5, contentMode: .fit)
                .frame(maxWidth: width)
                .flipsForRightToLeftLayoutDirection(false)
                .environment(\.layoutDirection, .leftToRight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A common optical centre for empty workspaces. Only the artwork shrinks.
struct EmptyWorkspace<Actions: View>: View {
    let art: Ink
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions
    private var _theme = SwiftUI.Environment(\.theme)
    private var theme: Theme { _theme.wrappedValue }
    private var _app = SwiftUI.EnvironmentObject<AppState>()
    private var app: AppState { _app.wrappedValue }

    var body: some View {
        GeometryReader { geo in
            let width = min(art.width, geo.size.width - 36, max(100, (geo.size.height - 164) * 1.8))
            VStack(spacing: 0) {
                InkIllustration(art, width: width)
                    .padding(.bottom, geo.size.height > 420 ? 20 : 10)
                Text(title)
                    .font(app.font(20, .semibold)).foregroundStyle(theme.text)
                    .lineLimit(2).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                if !detail.isEmpty {
                    Text(detail).font(app.font(14)).foregroundStyle(theme.text2)
                        .lineSpacing(3).frame(maxWidth: 400).fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                actions().padding(.top, 20)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.bottom, min(42, geo.size.height * 0.05))
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}
