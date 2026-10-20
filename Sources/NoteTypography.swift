import Foundation

/// Stable persisted values. Rhythm changes spacing only; font and size remain
/// independent preferences. Standard matches the existing editor defaults.
enum NoteRhythm: String, CaseIterable, Identifiable {
    case standard = "standard"
    case airy = "airy"
    case compact = "compact"

    var id: String { rawValue }

    var localizedName: String { L10n.text("rhythm.\(rawValue)") }
    var localizedDescription: String { L10n.text("rhythm.\(rawValue).description") }

    /// Extra space between paragraphs, as a fraction of the font's line height.
    var spacingFactor: CGFloat {
        switch self {
        case .standard: 0.3
        case .airy: 0.5
        case .compact: 0.15
        }
    }

    /// Points added to the font's natural line height, matching ParagraphStyle.
    var lineHeightExtraSpacing: CGFloat {
        switch self {
        case .standard: 2
        case .airy: 4
        case .compact: 0
        }
    }

    /// Never less than 15: task markers hang to the left of the text column.
    var horizontalInset: CGFloat {
        switch self {
        case .standard, .compact: 15
        case .airy: 20
        }
    }

    var verticalInset: CGFloat {
        switch self {
        case .standard: 6
        case .airy: 10
        case .compact: 4
        }
    }
}
