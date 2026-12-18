import HanziKit
import SwiftUI

/// The three states a learner sees. In progress covers learning, review and lapsed cards.
enum StatusKind: CaseIterable {
    case new, inProgress, learned

    init(_ status: CardStatus?) {
        switch status {
        case nil, .new: self = .new
        case .learning, .review, .lapsed: self = .inProgress
        case .learned: self = .learned
        }
    }

    var title: String {
        switch self {
        case .new: "New"
        case .inProgress: "In progress"
        case .learned: "Learned"
        }
    }
}

/// The only drawing of a card status: a grey ring for New, an amber half-filled circle
/// for In progress and a solid accent circle for Learned.
struct StatusMark: View {
    static let newColor = Color(red: 0x8A / 255, green: 0x90 / 255, blue: 0x9C / 255)
    static let inProgressColor = Color(red: 0xB4 / 255, green: 0x53 / 255, blue: 0x09 / 255)
    private static let stroke: CGFloat = 2

    let kind: StatusKind
    var size: CGFloat = Theme.Size.statusDot

    var body: some View {
        mark
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel(kind.title)
    }

    @ViewBuilder private var mark: some View {
        switch kind {
        case .new:
            Circle().strokeBorder(Self.newColor, lineWidth: Self.stroke)
        case .inProgress:
            Circle()
                .strokeBorder(Self.inProgressColor, lineWidth: Self.stroke)
                .background {
                    Rectangle()
                        .fill(Self.inProgressColor)
                        .frame(width: size / 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .clipShape(.circle)
                }
        case .learned:
            Circle().fill(Theme.accentFill)
        }
    }
}

/// The three marks with their words in one row.
struct StatusKey: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.lg) { entries }
                .fixedSize()
            VStack(alignment: .leading, spacing: Theme.Space.xs) { entries }
        }
    }

    private var entries: some View {
        ForEach(StatusKind.allCases, id: \.self) { kind in
            HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
                StatusMark(kind: kind).accessibilityHidden(true)
                Text(kind.title)
                    .font(Theme.smallCaption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }
}
