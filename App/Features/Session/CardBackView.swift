import HanziKit
import SwiftUI

struct CardBackView: View {
    struct Review {
        let pinyin: String
        let meaning: String
        let verdict: AnswerVerdict
        let intervals: [Rating: String]
        @Binding var rating: Rating
        let flagged: Bool
        let overrideMeaning: () -> Void
        let flag: () -> Void
        let commit: () -> Void
    }

    let item: Item
    var settings: UserSettings? = nil
    var review: Review? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize

    private var compactWordBack: Bool {
        item.id.kind == .word && item.hasTranslations && item.sentence != nil && typeSize <= .large
    }

    var body: some View {
        let preferences = settings ?? environment.settings ?? UserSettings()
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compactWordBack ? Theme.Space.sm : Theme.Space.lg) {
                    SessionPronunciation(
                        item: item, toneColours: preferences.toneColours,
                        verdict: review?.verdict
                    )
                    VariantButtons(item: item, enabledVarieties: preferences.enabledVarieties)
                    SessionGlosses(item: item, displayLangs: preferences.displayLangs)
                    if let review {
                        verdicts(review)
                    }
                    SessionExamples(item: item, settings: preferences)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, compactWordBack ? Theme.Space.sm : Theme.Space.lg)
            }
            .defaultScrollAnchor(.top)
            if let review {
                grading(review)
            }
        }
        .background(Theme.background)
        .task {
            if settings == nil {
                try? await environment.loadSettings()
            }
        }
    }

    private func verdicts(_ review: Review) -> some View {
        VStack(spacing: Theme.Space.sm) {
            VerdictBadge(
                review.verdict.pinyin, title: "Your pinyin",
                answer: review.pinyin.isEmpty ? "—" : review.pinyin, note: review.verdict.note
            )
            .accessibilityIdentifier("session-pinyin-verdict")
            VerdictBadge(
                review.verdict.meaning, title: "Your meaning",
                answer: review.meaning.isEmpty ? "—" : review.meaning
            )
            .accessibilityIdentifier("session-meaning-verdict")
        }
    }

    private func grading(_ review: Review) -> some View {
        let actions = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.md))
        return VStack(spacing: Theme.Space.sm) {
            Divider()
            HStack(spacing: Theme.Space.sm) {
                ForEach(Rating.allCases, id: \.self) { rating in
                    GradeButton(rating: rating, interval: review.intervals[rating], isSelected: review.rating == rating) {
                        review.rating = rating
                    }
                    .keyboardShortcut(KeyEquivalent(Character(String(rating.rawValue))), modifiers: [])
                }
            }
            actions {
                HStack(spacing: Theme.Space.md) {
                    if review.verdict.meaning != .correct {
                        actionLink("I was right", tint: Theme.accent, action: review.overrideMeaning)
                    }
                    Spacer(minLength: 0)
                    actionLink(review.flagged ? "Flagged" : "Flag this card", tint: Theme.secondaryText, action: review.flag)
                        .disabled(review.flagged)
                }
                .layoutPriority(1)
                PrimaryButton("Continue", action: review.commit)
                    .keyboardShortcut(.defaultAction)
                    .fixedSize(horizontal: typeSize < .xxLarge, vertical: false)
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.bottom, Theme.Space.sm)
        .background(Theme.background)
    }

    private func actionLink(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.detail.weight(.medium))
                .foregroundStyle(tint)
                .frame(minHeight: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

struct SessionPronunciation: View {
    let item: Item
    let toneColours: Bool
    var verdict: AnswerVerdict? = nil

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let standard = item.standardPronunciations
        let mainReading = standard.first
        let mismatches = verdict?.toneMismatchSyllables ?? []
        let correctedReading = mismatches.isEmpty ? nil : verdict?.matchedPronunciation
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(alignment: .center, spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    RubyText(
                        item: item, toneColours: toneColours,
                        toneMismatchSyllables: correctedReading == mainReading ? mismatches : []
                    )
                    .accessibilityIdentifier("session-ruby")
                    let others = standard.dropFirst().filter { $0 != correctedReading }
                    if !others.isEmpty {
                        Text("Also \(others.map(\.pinyinMarks).joined(separator: " · "))")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !standard.isEmpty {
                    AudioButton {
                        Task { await environment.audio.play(item) }
                    }
                }
            }
            if let reading = standard.first, let playback = environment.audio.lastPlayback,
               playback.key == (reading.audioKey ?? "") {
                PlaybackMark(source: playback.source)
            }
            if let correctedReading, correctedReading != mainReading {
                Text("Tone correction")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                RubyText(
                    item: item, pronunciation: correctedReading, size: .row, toneColours: toneColours,
                    toneMismatchSyllables: mismatches
                )
                .accessibilityIdentifier("session-corrected-ruby")
            }
        }
        .task(id: item.id) { await environment.audio.play(item) }
    }
}

struct PlaybackMark: View {
    let source: PlaybackSource

    var body: some View {
        switch source {
        case .synthesis:
            Label("Synthetic voice", systemImage: "waveform")
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
        case .missing:
            Label("Audio unavailable", systemImage: "speaker.slash")
                .font(Theme.caption)
                .foregroundStyle(Theme.error)
        case .file:
            EmptyView()
        }
    }
}

struct SessionGlosses: View {
    let item: Item
    let displayLangs: [Lang]

    var body: some View {
        let languages = orderedLanguages(displayLangs, available: Set(item.glosses.filter(\.isPrimary).map(\.lang)))
        let glosses = languages.compactMap { language in
            let values = item.glosses.filter { $0.lang == language && $0.isPrimary }.map(\.text)
            return values.isEmpty ? nil : values.joined(separator: ", ")
        }
        let synonyms = languages.map { language in
            item.glosses.filter { $0.lang == language && !$0.isPrimary }.map(\.text)
        }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            ForEach(glosses.indices, id: \.self) { index in
                Text(glosses[index])
                    .font(index == 0 ? Theme.gloss : index == 1 ? Theme.detail : Theme.caption)
                    .foregroundStyle(index == 0 ? Theme.primaryText : Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if item.id.kind == .word && !item.hasTranslations {
                Text("English only")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            if !synonyms.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        ForEach(synonyms.indices, id: \.self) { index in
                            Text(synonyms[index].joined(separator: ", "))
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Accepted synonyms")
                        .font(Theme.caption.weight(.medium))
                        .frame(minHeight: Theme.Size.touchTarget)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .tint(Theme.accent)
            }
        }
    }
}

struct SessionExamples: View {
    let item: Item
    let settings: UserSettings

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        if item.id.kind == .word {
            if item.hasTranslations, let sentence = item.sentence {
                SentenceSection(word: item.id, sentence: sentence, settings: settings)
            }
        } else if !item.examples.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                heading("Common words")
                ForEach(item.examples, id: \.word) { example in
                    exampleRow(example)
                    Divider()
                }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(Theme.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func exampleRow(_ example: ExampleWord) -> some View {
        let units = RubyText.units(for: example.word, pinyinMarks: example.pinyinMarks)
        let ruby = RubyText(units: units, size: .row, toneColours: settings.toneColours)
            .accessibilityIdentifier("session-example-word")
        let meanings = SessionExampleTranslations(values: example.gloss, displayLangs: settings.displayLangs)
        return HStack(spacing: Theme.Space.md) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.lg) {
                    ruby.fixedSize()
                    meanings
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    ruby
                    meanings
                }
            }
            Spacer(minLength: 0)
            AudioButton(style: .inline, accessibilityTitle: "Play \(example.word)") {
                Task {
                    let word = environment.content.item(ItemID(kind: .word, key: example.word))
                    if let word {
                        await environment.audio.play(word)
                    } else {
                        let reading = Pronunciation(
                            variety: .standard, position: 0, pinyin: example.pinyinMarks,
                            pinyinMarks: example.pinyinMarks
                        )
                        await environment.audio.play(reading, text: example.word)
                    }
                }
            }
        }
        .padding(.vertical, Theme.Space.xs)
    }
}

func orderedLanguages(_ preferred: [Lang], available: Set<Lang>) -> [Lang] {
    var seen: Set<Lang> = []
    let selected = preferred.filter { available.contains($0) && seen.insert($0).inserted }
    if !selected.isEmpty { return selected }
    // Keep an item readable when none of its translations are in the selected languages.
    return Lang.allCases.first(where: { available.contains($0) }).map { [$0] } ?? []
}
