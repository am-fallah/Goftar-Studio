// Pure layout breakpoints shared by the SwiftUI views and the CLI self-tests. Keeping the rules here
// means responsive column visibility and sidebar limits can be regression-tested without a window.
import Foundation
import CoreGraphics

/// Visible secondary columns for the Library list at a given content width. Header and rows read the same
/// value so they can never disagree. Columns drop in priority order: type first, then words and language.
public struct LibraryColumns: Equatable, Sendable {
    public var words: Bool
    public var duration: Bool
    public var language: Bool
    public var type: Bool
    public var modified: Bool

    public static let wordsWidth: CGFloat = 58
    public static let durationWidth: CGFloat = 64
    public static let languageWidth: CGFloat = 104
    public static let typeWidth: CGFloat = 78
    public static let modifiedWidth: CGFloat = 124

    public init(words: Bool, duration: Bool, language: Bool, type: Bool, modified: Bool) {
        self.words = words
        self.duration = duration
        self.language = language
        self.type = type
        self.modified = modified
    }

    public static let wide = LibraryColumns(words: true, duration: true, language: true, type: true, modified: true)
    public static let medium = LibraryColumns(words: true, duration: true, language: true, type: false, modified: true)
    public static let compact = LibraryColumns(words: false, duration: true, language: false, type: false, modified: true)

    /// Content width (window minus sidebar, not window width).
    public static func forWidth(_ width: CGFloat) -> LibraryColumns {
        if width >= 940 { return wide }
        if width >= 800 { return medium }
        return compact
    }

    /// Combined width of the visible secondary columns (excluding spacing and the trailing action column).
    public var secondaryWidth: CGFloat {
        (words ? Self.wordsWidth : 0) + (duration ? Self.durationWidth : 0) + (language ? Self.languageWidth : 0)
            + (type ? Self.typeWidth : 0) + (modified ? Self.modifiedWidth : 0)
    }

    /// Column count including the flexible name column and the trailing row-action column.
    public var columnCount: Int {
        2 + [words, duration, language, type, modified].filter { $0 }.count
    }
}

/// Shared breakpoints and clamps for the adaptive shell.
public enum StudioLayout {
    public static let studioInspectorMinWidth: CGFloat = 900
    public static let modelsInspectorMinWidth: CGFloat = 680
    public static let libraryWideFilterMinWidth: CGFloat = 900
    public static let libraryMediumFilterMinWidth: CGFloat = 740
    public static let sidebarMinWidth: CGFloat = 180
    public static let sidebarMaxWidth: CGFloat = 320
    public static let sidebarDefaultWidth: CGFloat = 212
    public static let sidebarCollapsedWidth: CGFloat = 60

    public static func clampedSidebarWidth(_ width: CGFloat) -> CGFloat {
        guard width.isFinite else { return sidebarDefaultWidth }
        return min(sidebarMaxWidth, max(sidebarMinWidth, width.rounded()))
    }

    /// Content width available to a screen for a given window width and sidebar state.
    public static func contentWidth(windowWidth: CGFloat, sidebarWidth: CGFloat, collapsed: Bool) -> CGFloat {
        let sidebar = collapsed ? sidebarCollapsedWidth : clampedSidebarWidth(sidebarWidth)
        return max(0, windowWidth - sidebar - (collapsed ? 0 : 6))
    }
}
