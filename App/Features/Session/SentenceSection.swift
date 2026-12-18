import HanziKit
import SwiftUI

struct SentenceSection: View {
    let word: ItemID
    let sentence: Sentence
    let settings: UserSettings

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.keepsWholeCardRows) private var keepsWholeRows

    var body: some View {
        let compact = typeSize <= .large
        let reading = Pronunciation(
            variety: .standard, position: 0, pinyin: sentence.pinyinMarks,
            pinyinMarks: sentence.pinyinMarks, audioKey: "sent/\(word.key)"
        )

        // The wireframe's examples: a heading, then each sentence row above a divider.
        VStack(alignment: .leading, spacing: compact ? Theme.Space.xs : Theme.Space.sm) {
            HStack {
                Text("Examples")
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
            .wholeCardRow()
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                RubyText(sentence: sentence, highlighting: word.key)
                    .accessibilityIdentifier("session-sentence")
                    .wholeCardRow()
                SessionExampleTranslations(values: sentence.translations, displayLangs: settings.displayLangs)
                if let playback = environment.audio.lastPlayback, playback.key == reading.audioKey {
                    PlaybackMark(source: playback.source)
                        .wholeCardRow()
                }
            }
            .padding(.bottom, compact ? Theme.Space.xs : Theme.Space.sm)
            if !keepsWholeRows {
                Divider()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    .wholeCardRow()
            }
        }
    }
}
