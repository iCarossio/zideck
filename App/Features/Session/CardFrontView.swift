import HanziKit
import SwiftUI

struct CardFrontView: View {
    enum Field: Hashable {
        case pinyin, meaning
    }

    let item: Item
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
                    VStack(spacing: field == nil ? Theme.Space.md : 0) {
                        Text(item.id.kind == .character ? "Character · rank \(item.rank)" : "Word · rank \(item.rank)")
                            .font(Theme.caption.weight(.medium))
                            .foregroundStyle(Theme.secondaryText)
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
