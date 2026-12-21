import HanziKit
import SwiftUI

struct PrimaryButton: View {
    private let title: String
    private let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.button)
                .foregroundStyle(Theme.onAccent)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.sm)
                .frame(maxWidth: .infinity, minHeight: Theme.Size.button)
                .background(Theme.accentFill, in: .rect(cornerRadius: Theme.Radius.button))
                .opacity(isEnabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
    }
}

/// One of a pair of equal actions, such as Study and Review only on a Today deck. The count
/// badge stays visible at zero, so a disabled action still shows why it is unavailable.
struct CountButton: View {
    private let title: String
    private let count: Int?
    private let accessibilityTitle: String?
    private let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, count: Int?, accessibilityTitle: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.count = count
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.sm) {
                Text(title)
                    .font(Theme.button)
                    .multilineTextAlignment(.center)
                if let count {
                    Text(count, format: .number)
                        .font(Theme.caption.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .foregroundStyle(isEnabled ? Theme.onAccent : Theme.secondaryText)
                        .padding(.horizontal, isEnabled ? Theme.Space.sm : 0)
                        .padding(.vertical, Theme.Space.ruby)
                        .frame(minWidth: Theme.Space.xl + Theme.Space.ruby)
                        .background(isEnabled ? Theme.accentFill : .clear, in: .capsule)
                }
            }
            .foregroundStyle(isEnabled ? Theme.accent : Theme.secondaryText)
            .padding(.horizontal, Theme.Space.sm)
            .padding(.vertical, Theme.Space.sm)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.button, maxHeight: .infinity)
            .background(isEnabled ? Theme.accentTint : Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(count.map { $0.formatted() } ?? "")
        .accessibilityInputLabels([accessibilityTitle ?? title, title])
    }
}

struct GradeButton: View {
    let rating: Rating
    var interval: String? = nil
    var isSelected: Bool? = nil
    let action: () -> Void

    private var selected: Bool { isSelected ?? (rating == .good) }

    private var title: String {
        switch rating {
        case .again: "Again"
        case .hard: "Hard"
        case .good: "Good"
        case .easy: "Easy"
        }
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: Theme.Space.ruby) {
                Text(title)
                    .font(Theme.detail.weight(.semibold))
                if let interval {
                    Text(interval)
                        .font(Theme.interval)
                        .foregroundStyle(selected ? Theme.onAccent : Theme.secondaryText)
                }
            }
            .foregroundStyle(selected ? Theme.onAccent : Theme.primaryText)
            .multilineTextAlignment(.center)
            .padding(.vertical, Theme.Space.sm)
            .frame(minWidth: Theme.Size.touchTarget, maxWidth: .infinity, minHeight: Theme.Size.button)
            .background(selected ? Theme.accentFill : Theme.background, in: shape)
            .overlay {
                if !selected {
                    shape.strokeBorder(Theme.line)
                }
            }
        }
        .buttonStyle(GradePressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(interval ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shape: RoundedRectangle { .rect(cornerRadius: Theme.Radius.field) }
}

struct GradePressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let press = Motion.gradePress.resolve(reduceMotion: reduceMotion)
        let scale: CGFloat
        if case let .scale(value) = press.effect { scale = value } else { scale = 1 }
        return configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed && press.effect == .crossfade ? 0.84 : 1)
            .animation(press.animation, value: configuration.isPressed)
            .sensoryFeedback(.selection, trigger: configuration.isPressed) { _, isPressed in isPressed }
    }
}

/// A status mark for a stored card state; StatusMark draws it.
struct StatusDot: View {
    let status: CardStatus

    var body: some View {
        StatusMark(kind: kind)
    }

    var kind: StatusKind { StatusKind(status) }

    var title: String { kind.title }
}

struct AudioButton: View {
    enum Style {
        case main, variant, inline
    }

    let label: String?
    let style: Style
    let accessibilityTitle: String?
    let action: () -> Void

    init(
        label: String? = nil, style: Style? = nil, accessibilityTitle: String? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.style = style ?? (label == nil ? .main : .variant)
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: Theme.Space.ruby) {
                Image(systemName: "speaker.wave.1")
                    .font(Theme.audioIcon)
                if let label {
                    Text(label)
                        .font(Theme.smallCaption.weight(.semibold))
                }
            }
            .foregroundStyle(style == .main ? Theme.onAccent : Theme.accent)
            .frame(width: diameter, height: diameter)
            .background(style == .main ? Theme.accentFill : Theme.background.opacity(style == .variant ? 1 : 0),
                        in: .circle)
            .overlay {
                if style == .variant {
                    Circle().strokeBorder(Theme.line)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle ?? (style == .variant ? "Play regional variant" : "Play pronunciation"))
        .accessibilityValue(label ?? "")
    }

    private var diameter: CGFloat { style == .main ? Theme.Size.field : Theme.Size.touchTarget }
}

struct VerdictBadge: View {
    private let verdict: FieldVerdict
    private let title: String?
    private let answer: String?
    private let note: String?

    init(_ verdict: FieldVerdict, title: String? = nil, answer: String? = nil, note: String? = nil) {
        self.verdict = verdict
        self.title = title
        self.answer = answer
        self.note = note
    }

    var body: some View {
        if title == nil, answer == nil, note == nil {
            icon.accessibilityLabel(verdictLabel)
        } else {
            HStack(spacing: Theme.Space.md) {
                icon.accessibilityLabel(verdictLabel)
                VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                    if let title {
                        Text(title)
                            .font(Theme.smallCaption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    if let answer {
                        Text(answer)
                            .font(Theme.answer)
                            .foregroundStyle(Theme.primaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let note {
                    Text(note)
                        .font(Theme.smallCaption)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 130, alignment: .trailing)
                }
            }
            .padding(.horizontal, Theme.Space.lg)
            .padding(.vertical, Theme.Space.md)
            .background(Theme.background, in: shape)
            .overlay { shape.strokeBorder(Theme.line) }
            .accessibilityElement(children: .combine)
        }
    }

    private var shape: RoundedRectangle { .rect(cornerRadius: Theme.Radius.field) }

    private var verdictLabel: String {
        switch verdict {
        case .correct: "Correct"
        case .partial: "Close"
        case .wrong: "Incorrect"
        case .selfRated: "Self-rated"
        }
    }

    private var icon: some View {
        let appearance: (symbol: String, colour: Color) = switch verdict {
        case .correct: ("checkmark", Theme.success)
        case .partial: ("minus", Theme.warning)
        case .wrong: ("xmark", Theme.error)
        case .selfRated: ("person", Theme.secondaryText)
        }
        return Image(systemName: appearance.symbol)
            .font(Theme.verdictIcon)
            .foregroundStyle(appearance.colour)
            .frame(width: Theme.Size.verdictIcon)
    }
}

struct EmptyState: View {
    let title: String
    let message: String
    var icon: String = "tray"
    var tint: Color = Theme.secondaryText

    var body: some View {
        VStack(spacing: Theme.Space.sm) {
            Image(systemName: icon)
                .font(Theme.pinyinTitle)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(Theme.gloss)
                .foregroundStyle(Theme.primaryText)
            Text(message)
                .font(Theme.detail)
                .foregroundStyle(Theme.secondaryText)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(Theme.Space.xl)
    }
}
