import HanziKit
import SwiftUI

struct CardBackView<AfterMeaning: View>: View {
    struct Review {
        /// The stored status before this answer is graded.
        let status: StatusKind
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
    let settings: UserSettings?
    let review: Review?
    /// The detail pages show the character parts tree under the meaning.
    let showsParts: Bool
    private let afterMeaning: AfterMeaning

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        item: Item, settings: UserSettings? = nil, review: Review? = nil, showsParts: Bool = false,
        @ViewBuilder afterMeaning: () -> AfterMeaning = { EmptyView() }
    ) {
        self.item = item
        self.settings = settings
        self.review = review
        self.showsParts = showsParts
        self.afterMeaning = afterMeaning()
    }

    private var compactWordBack: Bool {
        item.id.kind == .word && item.hasTranslations && item.sentence != nil && typeSize <= .large
    }

    var body: some View {
        let preferences = settings ?? environment.settings ?? UserSettings()
        let keepsWholeRows = review != nil
        let compactBack = compactWordBack || (item.id.kind == .character && review != nil)
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: compactBack ? Theme.Space.sm : Theme.Space.lg) {
                    if let review {
                        StatusChip(kind: review.status, itemKind: item.id.kind)
                            .wholeCardRow()
                    }
                    if review != nil {
                        VStack(alignment: .leading, spacing: Theme.Space.sm) {
                            SessionPronunciation(item: item, verdict: review?.verdict, inlineAudio: true)
                                .wholeCardRow()
                            SessionGlosses(
                                item: item, displayLangs: preferences.displayLangs,
                                emphasizesMeaning: true, verdict: review?.verdict
                            )
                        }
                        VariantButtons(item: item, enabledVarieties: preferences.enabledVarieties)
                            .wholeCardRow()
                    } else {
                        SessionPronunciation(item: item)
                            .wholeCardRow()
                        VariantButtons(item: item, enabledVarieties: preferences.enabledVarieties)
                            .wholeCardRow()
                        SessionGlosses(item: item, displayLangs: preferences.displayLangs)
                        afterMeaning
                    }
                    if showsParts {
                        WordPartsSection(item: item)
                    }
                    if let review {
                        verdicts(review)
                    }
                    SessionExamples(
                        item: item, settings: preferences, emphasizesMeaning: review != nil, verdict: review?.verdict
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.vertical, compactBack ? Theme.Space.sm : Theme.Space.lg)
                // The answer is shown, so every word and character opens its details.
                .environment(\.showsWordDetails, true)
                .environment(\.keepsWholeCardRows, keepsWholeRows)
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
        let pinyinRow = typeSize >= .xxLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Space.xs))
            : AnyLayout(HStackLayout(spacing: Theme.Space.sm))
        return VStack(spacing: Theme.Space.sm) {
            pinyinRow {
                VerdictBadge(
                    review.verdict.pinyin, title: "Your pinyin",
                    answer: review.pinyin.isEmpty ? "—" : review.pinyin, note: review.verdict.note
                )
                .accessibilityIdentifier("session-pinyin-verdict")
                if item.id.kind == .character, let corrected = review.verdict.alternateToneCorrection(for: item) {
                    ToneCorrection(item: item, reading: corrected, mismatches: review.verdict.toneMismatchSyllables)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .wholeCardRow()
            VerdictBadge(
                review.verdict.meaning, title: "Your meaning",
                answer: review.meaning.isEmpty ? "—" : review.meaning
            )
            .accessibilityIdentifier("session-meaning-verdict")
            .wholeCardRow()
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

extension EnvironmentValues {
    @Entry var autoplaysSessionPronunciation = true
    @Entry var keepsWholeCardRows = false
    @Entry var allowsPartialCardRows = false
}

extension View {
    func wholeCardRow() -> some View {
        modifier(WholeCardRow())
    }
}

private struct WholeCardRow: ViewModifier {
    @Environment(\.keepsWholeCardRows) private var keepsWholeRows
    @Environment(\.allowsPartialCardRows) private var allowsPartialRows

    func body(content: Content) -> some View {
        content.visualEffect { effect, geometry in
            let row = geometry.frame(in: .scrollView(axis: .vertical))
            let height = geometry.bounds(of: .scrollView(axis: .vertical))?.height ?? .infinity
            // A row that is taller than the viewport must remain readable as it scrolls past.
            let crossesBottom = row.height <= height && row.minY < height && row.maxY > height
            return effect.opacity(keepsWholeRows && !allowsPartialRows && crossesBottom ? 0 : 1)
        }
    }
}

struct SessionPronunciation: View {
    let item: Item
    var verdict: AnswerVerdict? = nil
    var flipLayout = false
    var inlineAudio = false

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.autoplaysSessionPronunciation) private var autoplays
    @Environment(\.rubyPreferences) private var preferences
    @Environment(\.pixelLength) private var pixelLength
    @State private var showsDetails = false

    var body: some View {
        let standard = item.standardPronunciations
        let mainReading = standard.first
        let mismatches = verdict?.toneMismatchSyllables ?? []
        let correctedReading = verdict?.toneCorrection
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            let usesInlineAudio = inlineAudio || flipLayout
            if usesInlineAudio, item.id.kind == .character {
                characterHeader(mainReading, highlightsTone: correctedReading == mainReading && !mismatches.isEmpty)
            } else {
                HStack(alignment: usesInlineAudio ? .top : .center, spacing: Theme.Space.sm) {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        if flipLayout, !preferences.showPinyin, let mainReading {
                            Text(mainReading.pinyinMarks.isEmpty ? Pinyin.marks(mainReading.pinyin) : mainReading.pinyinMarks)
                                .font(Theme.pinyinWord)
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("session-reading")
                        }
                        RubyText(
                            item: item,
                            toneMismatchSyllables: correctedReading == mainReading ? mismatches : []
                        )
                        .accessibilityIdentifier("session-ruby")
                        AlternateReadings(item: item, excluding: correctedReading)
                    }
                    if !usesInlineAudio { Spacer(minLength: 0) }
                    if mainReading != nil {
                        if usesInlineAudio {
                            inlineAudioButton
                        } else {
                            AudioButton(action: playPronunciation)
                        }
                    }
                }
            }
            if !usesInlineAudio {
                SessionPlaybackMark(item: item)
            }
        }
        .task(id: item.id) {
            if autoplays { await environment.audio.play(item) }
        }
    }

    private func characterHeader(_ reading: Pronunciation?, highlightsTone: Bool) -> some View {
        let marks = reading.map { $0.pinyinMarks.isEmpty ? Pinyin.marks($0.pinyin) : $0.pinyinMarks } ?? ""
        let tone = Pinyin.normalize(marks).tones.first.flatMap { $0 } ?? 5
        let colour = preferences.toneColours ? Theme.tone(tone) : Theme.primaryText
        return HStack(spacing: Theme.Space.lg) {
            if flipLayout {
                characterButton(marks)
                    .accessibilityIdentifier("session-ruby")
            } else {
                characterButton(marks)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(item.text)
                    .accessibilityValue(preferences.showPinyin ? marks : "")
                    .accessibilityIdentifier("session-ruby")
            }
            if reading != nil {
                HStack(spacing: Theme.Space.xs) {
                    if preferences.showPinyin || flipLayout {
                        Text(marks)
                            .font(highlightsTone ? Theme.pinyinTitle.bold() : Theme.pinyinTitle)
                            .foregroundStyle(highlightsTone ? Theme.error : colour)
                            .underline(highlightsTone)
                            .accessibilityIdentifier("session-reading")
                    }
                    inlineAudioButton
                }
            }
        }
    }

    private func characterButton(_ marks: String) -> some View {
        Button { showsDetails = true } label: {
            Text(item.text)
                .font(Theme.hanziTitle)
                .foregroundStyle(Theme.primaryText)
                .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.text), show details")
        .accessibilityValue(flipLayout || preferences.showPinyin ? marks : "")
        .accessibilityAddTraits(showsDetails ? .isSelected : [])
        .wordDetails(item: .card(item.id), isPresented: $showsDetails)
    }

    private var inlineAudioButton: some View {
        // Leave one device pixel for accessibility frame rounding at fractional positions.
        let target = Theme.Size.touchTarget + pixelLength
        return Button(action: playPronunciation) {
            Image(systemName: "speaker.wave.1")
                .font(Theme.audioIcon)
                .foregroundStyle(Theme.accent)
                .frame(width: target, height: target)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play pronunciation")
    }

    private func playPronunciation() {
        Task { await environment.audio.play(item) }
    }
}

private extension AnswerVerdict {
    var toneCorrection: Pronunciation? {
        toneMismatchSyllables.isEmpty ? nil : matchedPronunciation
    }

    func alternateToneCorrection(for item: Item) -> Pronunciation? {
        guard let toneCorrection, toneCorrection != item.standardPronunciations.first else { return nil }
        return toneCorrection
    }
}

private struct SessionPlaybackMark: View {
    let item: Item

    @Environment(AppEnvironment.self) private var environment

    var body: some View {
        let mainReading = item.standardPronunciations.first
        if let mainReading, let playback = environment.audio.lastPlayback,
           playback.key == (mainReading.audioKey ?? "") {
            PlaybackMark(source: playback.source)
                .wholeCardRow()
        }
    }
}

private struct ToneCorrection: View {
    let item: Item
    let reading: Pronunciation
    let mismatches: [Int]

    var body: some View {
        RubyText(item: item, pronunciation: reading, size: .row, toneMismatchSyllables: mismatches)
            .accessibilityIdentifier("session-corrected-ruby")
    }
}

private struct AlternateReadings: View {
    let item: Item
    let excluding: Pronunciation?

    var body: some View {
        let others = item.standardPronunciations.dropFirst().filter { $0 != excluding }
        if !others.isEmpty {
            Text("Also \(others.map(\.pinyinMarks).joined(separator: " · "))")
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
                .wholeCardRow()
        }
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
    var flipLayout = false
    var emphasizesMeaning = false
    var verdict: AnswerVerdict? = nil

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
            if let primary = glosses.first {
                Text(primary)
                    .font(emphasizesMeaning || flipLayout ? .largeTitle.weight(.semibold) : Theme.gloss)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .wholeCardRow()
            }
            if flipLayout {
                if glosses.count > 1 {
                    Text(glosses.dropFirst().joined(separator: " · "))
                        .font(Theme.detail)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .wholeCardRow()
                }
            } else {
                ForEach(glosses.indices.dropFirst(), id: \.self) { index in
                    Text(glosses[index])
                        .font(index == 1 ? Theme.detail : Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .wholeCardRow()
                }
            }
            if flipLayout || emphasizesMeaning {
                SessionPlaybackMark(item: item)
            }
            if item.id.kind == .word, let verdict, let corrected = verdict.alternateToneCorrection(for: item) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Tone correction")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                    ToneCorrection(item: item, reading: corrected, mismatches: verdict.toneMismatchSyllables)
                }
                .wholeCardRow()
            }
            if item.id.kind == .word && !item.hasTranslations {
                Text("English only")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .wholeCardRow()
            }
            if !flipLayout, !synonyms.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        ForEach(synonyms.indices, id: \.self) { index in
                            Text(synonyms[index].joined(separator: ", "))
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                                .wholeCardRow()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Accepted synonyms")
                        .font(Theme.caption.weight(.medium))
                        .frame(minHeight: Theme.Size.touchTarget)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                        .wholeCardRow()
                }
                .tint(Theme.accent)
            }
        }
    }
}

struct SessionExamples: View {
    let item: Item
    let settings: UserSettings
    var flipLayout = false
    var emphasizesMeaning = false
    var verdict: AnswerVerdict? = nil

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.rubyPreferences) private var preferences
    @State private var statuses: [String: StatusKind] = [:]
    @Environment(\.showsWordDetails) private var showsWordDetails
    /// The common word whose details are open.
    @State private var openExample: String?

    var body: some View {
        let sentence = item.id.kind == .word && item.hasTranslations ? item.sentence : nil
        let examples = item.id.kind == .word ? [] : item.examples
        let showsAlternateReadings = item.id.kind == .character && (emphasizesMeaning || flipLayout)
            && item.standardPronunciations.count > 1
        if sentence != nil || !examples.isEmpty || showsAlternateReadings {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                if let sentence {
                    SentenceSection(word: item.id, sentence: sentence, settings: settings)
                        // Keep the sentence visible as it scrolls past the grading bar.
                        .environment(\.allowsPartialCardRows, true)
                } else if !examples.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                        heading("Common words")
                        ForEach(examples, id: \.word) { example in
                            exampleRow(example)
                            Divider()
                        }
                    }
                }
                if showsAlternateReadings {
                    AlternateReadings(item: item, excluding: verdict?.toneCorrection)
                }
                if !flipLayout && preferences.showPinyin && preferences.toneColours && (sentence != nil || !examples.isEmpty) {
                    ToneColourKey()
                        .wholeCardRow()
                }
            }
            .task(id: item.id) { await loadStatuses(examples) }
        }
    }

    /// The status of each common word that is a card of the deck.
    private func loadStatuses(_ examples: [ExampleWord]) async {
        var loaded: [String: StatusKind] = [:]
        for example in examples {
            let id = ItemID(kind: .word, key: example.word)
            guard environment.content.item(id) != nil else { continue }
            do {
                loaded[example.word] = try await StatusKind(environment.progress.state(for: id)?.status)
            } catch {
                continue
            }
        }
        statuses = loaded
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font((emphasizesMeaning || flipLayout ? Theme.smallCaption : Theme.caption).weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(Theme.secondaryText)
            .accessibilityAddTraits(.isHeader)
    }

    private func exampleRow(_ example: ExampleWord) -> some View {
        let units = RubyText.units(for: example.word, pinyinMarks: example.pinyinMarks)
        let isOpen = Binding(
            get: { openExample == example.word },
            set: { open in
                if open { openExample = example.word } else if openExample == example.word { openExample = nil }
            }
        )
        return HStack(spacing: Theme.Space.md) {
            // The whole row outside the audio control opens the word's details, anchored to its ruby.
            HStack(spacing: Theme.Space.md) {
                ExampleRowLayout(spacing: Theme.Space.lg, stackedSpacing: Theme.Space.xs) {
                    RubyText(units: units, size: .row, details: .example(example), detailsOpen: isOpen)
                        .accessibilityIdentifier("session-example-word")
                    if emphasizesMeaning || flipLayout {
                        secondaryTranslations(example.gloss)
                    } else {
                        SessionExampleTranslations(values: example.gloss, displayLangs: settings.displayLangs)
                    }
                }
                Spacer(minLength: 0)
                if let status = statuses[example.word] {
                    StatusMark(kind: status)
                        .accessibilityIdentifier("session-example-status-\(example.word)")
                }
            }
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
            .onTapGesture { if showsWordDetails { openExample = example.word } }
            if !flipLayout {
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
        }
        .padding(.vertical, Theme.Space.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("session-example-row-\(example.word)")
        .wholeCardRow()
    }

    private func secondaryTranslations(_ values: [Lang: String]) -> some View {
        var seen: Set<String> = []
        let translations = orderedLanguages(settings.displayLangs, available: Set(values.keys))
            .compactMap { values[$0] }
            .filter { seen.insert($0).inserted }
        return VStack(alignment: .leading, spacing: Theme.Space.ruby) {
            ForEach(translations, id: \.self) { translation in
                Text(translation)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A common word beside its meanings when both fit on one line at their ideal widths, otherwise the
/// meanings under the word. The word is one view in both arrangements, so its details stay anchored to it.
private struct ExampleRowLayout: Layout {
    let spacing: CGFloat
    let stackedSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal.width, subviews).reduce(CGRect.null) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(_ width: CGFloat?, _ subviews: Subviews) -> [CGRect] {
        guard subviews.count == 2 else {
            return subviews.map { CGRect(origin: .zero, size: $0.sizeThatFits(.unspecified)) }
        }
        let word = subviews[0].sizeThatFits(.unspecified)
        let meaning = subviews[1].sizeThatFits(.unspecified)
        if word.width + spacing + meaning.width <= (width ?? .infinity) + 0.5 {
            let height = max(word.height, meaning.height)
            return [
                CGRect(x: 0, y: (height - word.height) / 2, width: word.width, height: word.height),
                CGRect(x: word.width + spacing, y: (height - meaning.height) / 2,
                       width: meaning.width, height: meaning.height),
            ]
        }
        let available = width ?? word.width
        let fittedWord = subviews[0].sizeThatFits(ProposedViewSize(width: available, height: nil))
        let fittedMeaning = subviews[1].sizeThatFits(ProposedViewSize(width: available, height: nil))
        return [
            CGRect(origin: .zero, size: fittedWord),
            CGRect(x: 0, y: fittedWord.height + stackedSpacing,
                   width: min(fittedMeaning.width, available), height: fittedMeaning.height),
        ]
    }
}

func orderedLanguages(_ preferred: [Lang], available: Set<Lang>) -> [Lang] {
    var seen: Set<Lang> = []
    let selected = preferred.filter { available.contains($0) && seen.insert($0).inserted }
    if !selected.isEmpty { return selected }
    // Keep an item readable when none of its translations are in the selected languages.
    return Lang.allCases.first(where: { available.contains($0) }).map { [$0] } ?? []
}
