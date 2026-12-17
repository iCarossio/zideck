import HanziKit
import SwiftUI

struct SentenceSection: View {
    let word: ItemID
    let sentence: Sentence
    let settings: UserSettings

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let compact = typeSize <= .large
        let reading = Pronunciation(
            variety: .standard, position: 0, pinyin: sentence.pinyinMarks,
            pinyinMarks: sentence.pinyinMarks, audioKey: "sent/\(word.key)"
        )

        VStack(alignment: .leading, spacing: compact ? Theme.Space.xs : Theme.Space.sm) {
            HStack {
                Text("Example")
                    .font(Theme.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                AudioButton(style: .inline, accessibilityTitle: "Play sentence") {
                    Task { await environment.audio.play(reading, text: sentence.hanzi) }
                }
            }
            RubyText(sentence: sentence, toneColours: settings.toneColours, highlighting: word.key)
                .accessibilityIdentifier("session-sentence")
            SessionExampleTranslations(values: sentence.translations, displayLangs: settings.displayLangs)
            if let playback = environment.audio.lastPlayback, playback.key == reading.audioKey {
                PlaybackMark(source: playback.source)
            }
        }
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, compact ? Theme.Space.sm : Theme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.button).strokeBorder(Theme.line)
        }
    }
}

struct SessionExampleTranslations: View {
    let values: [Lang: String]
    let displayLangs: [Lang]

    var body: some View {
        var seen: Set<String> = []
        let text = orderedLanguages(displayLangs, available: Set(values.keys))
            .compactMap { values[$0] }
            .filter { seen.insert($0).inserted }
        VStack(alignment: .leading, spacing: Theme.Space.ruby) {
            ForEach(text.indices, id: \.self) { index in
                Text(text[index])
                    .font(index == 0 ? Theme.detail.weight(.medium) : Theme.caption)
                    .foregroundStyle(index == 0 ? Theme.primaryText : Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
