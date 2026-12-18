import HanziKit
import SwiftUI

struct CardFrontView: View {
    enum Field: Hashable {
        case pinyin, meaning
    }

    let item: Item
    let status: StatusKind
    @Binding var pinyin: String
    @Binding var meaning: String
    let canCheck: Bool
    let check: () -> Void
    let skip: () -> Void

    @FocusState.Binding var field: Field?
    @State private var answerResponders = AnswerTextField.Responders()

    private var englishOnly: Bool { item.id.kind == .word && !item.hasTranslations }
    private var meaningTitle: String {
        englishOnly ? "Meaning" : "Meaning in English, French or Spanish"
    }

    private var promptFont: Font {
        guard item.id.kind == .character else { return Theme.hanziWord }
        return field == nil ? Theme.hanziHero : .custom("PingFangSC-Regular", size: 73, relativeTo: .title)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: field == nil ? Theme.Space.lg : Theme.Space.xs) {
                    VStack(spacing: field == nil ? Theme.Space.md : Theme.Space.xs) {
                        StatusChip(kind: status, itemKind: item.id.kind)
                        if englishOnly {
                            Text("English only")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                        Button { field = .pinyin } label: {
                            Text(item.text)
                                .font(promptFont)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(field == nil ? .defaultAction : nil)
                        .accessibilityHint("Enter a pinyin answer")
                        .accessibilityIdentifier("session-prompt")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    answerField("Pinyin (tones optional)") {
                        AnswerTextField(
                            text: $pinyin, placeholder: "Type pinyin", returnKeyType: .next,
                            accessibilityLabel: "Pinyin (tones optional)", accessibilityIdentifier: "session-pinyin",
                            focus: $field, field: .pinyin, responders: answerResponders
                        ) {
                            answerResponders.focusMeaning()
                            field = .meaning
                        }
                        .focused($field, equals: .pinyin)
                    }

                    answerField(meaningTitle) {
                        AnswerTextField(
                            text: $meaning, placeholder: englishOnly ? "in English" : "Type a meaning", returnKeyType: .go,
                            accessibilityLabel: englishOnly ? "Meaning in English" : meaningTitle,
                            accessibilityIdentifier: "session-meaning", focus: $field, field: .meaning,
                            responders: answerResponders, onReturn: submit
                        )
                        .focused($field, equals: .meaning)
                    }

                    PrimaryButton("Check", action: submit)
                        .disabled(!canCheck)
                    Button {
                        field = nil
                        skip()
                    } label: {
                        Text("I don't know yet, show me")
                            .font(Theme.detail.weight(.medium))
                            .foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("session-skip")
                }
                .padding(.horizontal, Theme.Space.xl)
                .padding(.bottom, field == nil ? Theme.Space.xl : Theme.Space.xs)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(field == nil ? .basedOnSize : .always)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func submit() {
        guard canCheck else {
            field = .pinyin
            return
        }
        field = nil
        check()
    }

    private func answerField<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: field == nil ? Theme.Space.sm : Theme.Space.xs) {
            Text(title)
                .font(Theme.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            control()
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Theme.line)
                        .frame(height: 1)
                }
        }
    }
}

/// The stored status of the card being studied, shown above the prompt and above the answer.
struct StatusChip: View {
    /// #FEF3E2 from the approved wireframe in light; a faint amber over the dark background.
    private static let inProgressFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(StatusMark.inProgressColor).withAlphaComponent(0.2)
            : UIColor(red: 0xFE / 255, green: 0xF3 / 255, blue: 0xE2 / 255, alpha: 1)
    })

    let kind: StatusKind
    let itemKind: ItemKind

    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        switch kind {
        case .new: Theme.secondaryText
        case .inProgress: colorScheme == .dark ? Theme.warning : StatusMark.inProgressColor
        case .learned: Theme.accent
        }
    }

    private var fill: Color {
        switch kind {
        case .new: Theme.surface
        case .inProgress: Self.inProgressFill
        case .learned: Theme.accentTint
        }
    }

    var body: some View {
        let noun = itemKind == .character ? "character" : "word"
        HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
            StatusMark(kind: kind, size: Theme.Size.statusDot - 2)
            Text("\(kind.title) · \(noun)")
                .foregroundStyle(tint)
        }
        .font(Theme.smallCaption.weight(.semibold))
        .padding(.horizontal, Theme.Space.md - Theme.Space.ruby)
        .padding(.vertical, Theme.Space.xs)
        .background(fill, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(kind.title)
        .accessibilityValue(noun)
        .accessibilityIdentifier("session-status")
    }
}
