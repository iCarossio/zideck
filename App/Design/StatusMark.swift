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

/// The compact drawing of a card status: a grey ring for New, an amber half-filled circle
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

struct LearningStatus: View {
    let state: CardState?
    let now: Date

    private var status: CardStatus { state?.status ?? .new }
    private var stability: Double { max(0, state?.stability ?? 0) }
    private var tint: Color { status == .lapsed ? Theme.error : Theme.accent }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("Learning level")
                .font(Theme.smallCaption.weight(.semibold))
                .textCase(.uppercase)
            stages
            if status == .lapsed {
                Text("Relearning")
                    .fontWeight(.bold)
                    .foregroundStyle(tint)
                    .accessibilityAddTraits(.isSelected)
                    .accessibilityIdentifier("learning-stage")
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Text(memory)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityIdentifier("learning-progress")
                ProgressView(value: progress, total: learnedStabilityDays)
                    .progressViewStyle(.linear)
                    .tint(tint)
                    .accessibilityHidden(true)
            }
            if let state, status != .new {
                Divider()
                nextReviewRow(for: state.due)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Theme.Space.lg)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.cell))
    }

    private var stageIndex: Int {
        switch status {
        case .new: 0
        case .learning: 1
        case .review, .lapsed: 2
        case .learned: 3
        }
    }

    private var stages: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Space.xs) {
                stageSegments
            }
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                stageSegments
            }
        }
    }

    private var stageSegments: some View {
        let titles = ["New", "Learning", "Reviewing", "Learned"]
        return ForEach(titles.indices, id: \.self) { index in
            let active = index == stageIndex
            let selected = active && status != .lapsed
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                Capsule()
                    .fill(index <= stageIndex ? tint : Theme.line)
                    .frame(height: Theme.Space.xs)
                    .accessibilityHidden(true)
                Text(titles[index])
                    .font(Theme.smallCaption.weight(active ? .bold : .regular))
                    .foregroundStyle(active ? (status == .lapsed ? tint : Theme.primaryText) : Theme.secondaryText)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier(selected ? "learning-stage" : "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var progress: Double {
        switch status {
        case .new: 0
        case .learned: learnedStabilityDays
        default: min(stability, learnedStabilityDays)
        }
    }

    private var memory: String {
        let days = stability.rounded(.down).formatted()
        switch status {
        case .new: return "Not studied yet."
        case .learned: return "Learned. Memory: \(days) days."
        default:
            let target = learnedStabilityDays.formatted()
            return "Learned when the app expects you to remember it for \(target) days, "
                + "usually after 3 or 4 Good answers in a row. Now: \(days) days."
        }
    }

    private func nextReviewRow(for due: Date) -> some View {
        let upcomingStep = status == .learning && due > now
        let timing = Text(nextReview(for: due))
            .fontWeight(.semibold)
            .foregroundStyle(Theme.primaryText)
            .accessibilityIdentifier("next-review")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.sm) {
                if !upcomingStep {
                    Text("Next review").fixedSize()
                    Spacer(minLength: 0)
                }
                timing.fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                if !upcomingStep { Text("Next review") }
                timing
            }
        }
    }

    private func nextReview(for due: Date) -> String {
        let remaining = due.timeIntervalSince(now)
        guard remaining > 0 else { return "now" }
        if status == .learning {
            return "Next: in \((remaining / 60).rounded(.up).formatted()) min"
        }

        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: due)).day ?? 0
        guard days > 0 else { return "today" }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM"
        return "\(formatter.string(from: due)) · in \(days.formatted()) days"
    }
}
