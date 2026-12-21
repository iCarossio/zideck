import HanziKit
import SwiftUI

struct CardBackView<AfterMeaning: View>: View {
    struct Review {
        /// The stored status before this answer is graded.
        let status: StatusKind
        let pinyin: String
        let meaning: String
        let verdict: AnswerVerdict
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
            CardScrollView {
                // A session answer is one centred composition; the detail pages keep their reading order.
                VStack(alignment: review != nil ? .center : .leading, spacing: compactBack ? Theme.Space.sm : Theme.Space.lg) {
                    if let review {
                        // The flip back states the rank in its status line; the typed back keeps it beside the chip.
                        HStack(spacing: Theme.Space.sm) {
                            StatusChip(kind: review.status, itemKind: item.id.kind)
                            Text("rank \(item.rank)")
                                .font(Theme.smallCaption.weight(.semibold))
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityLabel("Rank \(item.rank)")
                                .accessibilityIdentifier("session-rank")
                        }
                        .wholeCardRow()
                    }
                    if review != nil {
                        VStack(spacing: Theme.Space.sm) {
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
                .frame(maxWidth: .infinity, alignment: review != nil ? .center : .leading)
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
                    GradeButton(rating: rating, isSelected: review.rating == rating) {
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
    @Entry var insideCardRow = false
    @Entry var revealCardRow: CardRowReveal? = nil
}

extension View {
    func wholeCardRow() -> some View {
        modifier(WholeCardRow())
    }
}

private struct WholeCardRow: ViewModifier {
    @Environment(\.keepsWholeCardRows) private var keepsWholeRows
    @Environment(\.allowsPartialCardRows) private var allowsPartialRows
    @Environment(\.insideCardRow) private var insideCardRow

    func body(content: Content) -> some View {
        content
            .environment(\.insideCardRow, true)
            // Each outermost row is a place where the card may start without cutting a row.
            .background {
                if keepsWholeRows, !insideCardRow {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: CardRows.TopsKey.self, value: [geometry.frame(in: .named(CardRows.space)).minY]
                        )
                    }
                }
            }
            .visualEffect { effect, geometry in
            let row = geometry.frame(in: .scrollView(axis: .vertical))
            let height = geometry.bounds(of: .scrollView(axis: .vertical))?.height ?? .infinity
            // A row that is taller than the viewport must remain readable as it scrolls past.
            let crossesBottom = row.height <= height && row.minY < height && row.maxY > height
            return effect.opacity(keepsWholeRows && !allowsPartialRows && crossesBottom ? 0 : 1)
        }
    }
}

enum CardRows {
    static let space = "card-rows"

    struct TopsKey: PreferenceKey {
        static let defaultValue: [CGFloat] = []
        static func reduce(value: inout [CGFloat], nextValue: () -> [CGFloat]) {
            value.append(contentsOf: nextValue())
        }
    }
}

/// Scrolls a card so that a row comes into view while the card still starts at the top of a whole row.
struct CardRowReveal {
    let reveal: (CGRect) -> Void
    let reset: () -> Void
}

/// The scrolling card of a session answer or a details page.
///
/// On a session answer every outermost row reports its top. The card then always comes to rest at the top of a
/// row, so no row is cut at the top edge: a scroll that settles between two rows moves to the nearer one, and
/// room is added under the content so that the end of the card is also the top of a row.
struct CardScrollView<Content: View>: View {
    private struct Geometry: Equatable {
        var offset: CGFloat = 0
        var viewport: CGFloat = 0
        var content: CGFloat = 0
    }

    @ViewBuilder let content: Content

    @State private var position = ScrollPosition(edge: .top)
    @State private var rowTops: [CGFloat] = []
    @State private var geometry = Geometry()
    /// The height of the content without the room added under it.
    @State private var contentHeight: CGFloat = 0
    /// The offset a reveal starts the card at, kept reachable until the list closes.
    @State private var revealOffset: CGFloat?
    @State private var pendingOffset: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .padding(.bottom, extraBottom)
                .coordinateSpace(.named(CardRows.space))
                .onPreferenceChange(CardRows.TopsKey.self) { rowTops = $0.sorted() }
                .environment(\.revealCardRow, CardRowReveal(reveal: reveal, reset: { revealOffset = nil }))
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Geometry.self) { scroll in
            Geometry(
                offset: scroll.contentOffset.y + scroll.contentInsets.top,
                viewport: scroll.containerSize.height - scroll.contentInsets.top - scroll.contentInsets.bottom,
                content: scroll.contentSize.height
            )
        } action: { _, new in
            geometry = new
            if let target = pendingOffset, target <= new.content - new.viewport + 0.5 {
                pendingOffset = nil
                scroll(to: target)
            }
        }
        .onScrollPhaseChange { old, new in
            // Only a scroll the reader made settles on a row; reveals already start at one.
            guard new == .idle, old == .decelerating || old == .interacting, pendingOffset == nil else { return }
            if let target = restingOffset(near: geometry.offset), abs(target - geometry.offset) > 0.5 {
                scroll(to: target)
            }
        }
    }

    /// The room under the content that lets the card end at the top of a row, or start at a revealed row.
    private var extraBottom: CGFloat {
        let viewport = geometry.viewport
        guard viewport > 0 else { return 0 }
        let naturalEnd = contentHeight - viewport
        var end = max(naturalEnd, revealOffset ?? 0)
        if naturalEnd > 0, let below = rowTops.first(where: { $0 >= naturalEnd - 0.5 }) {
            let above = rowTops.last(where: { $0 < naturalEnd - 0.5 }) ?? 0
            // A row taller than the view is read as it scrolls past, so it needs no room.
            if below - above <= viewport { end = max(end, below) }
        }
        return max(0, end - naturalEnd)
    }

    /// The row top nearest to `offset` that the card can rest at, or nil when the rows give no such place.
    private func restingOffset(near offset: CGFloat) -> CGFloat? {
        guard !rowTops.isEmpty, geometry.viewport > 0 else { return nil }
        let end = geometry.content - geometry.viewport
        let tops = [0] + rowTops
        let above = tops.last { $0 <= offset + 0.5 } ?? 0
        // Inside a row taller than the view the reader may stop anywhere, down to the natural end of the card. The
        // row ends at the next top even when that top lies past the end of the scroll, or at the end of the content.
        let rowEnd = tops.first { $0 > above + 0.5 } ?? contentHeight
        guard rowEnd - above <= geometry.viewport else { return nil }
        let stops = tops.filter { $0 <= end + 0.5 }
        guard let below = stops.first(where: { $0 >= offset - 0.5 }) else { return above }
        return offset - above <= below - offset ? above : below
    }

    /// Scrolls as little as possible to show `row` whole, starting the card at the top of a row so none is cut.
    private func reveal(_ row: CGRect) {
        let visible = geometry
        guard visible.viewport > 0, row.maxY > visible.offset + visible.viewport + 0.5 else { return }
        let start = rowTops.filter { $0 >= row.maxY - visible.viewport - 0.5 && $0 <= row.minY + 0.5 }.min() ?? row.minY
        pendingOffset = start
        // The content may still be growing with the row that was just shown: settle its height first.
        DispatchQueue.main.async {
            guard pendingOffset == start else { return }
            let end = geometry.content - geometry.viewport
            if start > end + 0.5 {
                // The scroll happens once the added room is laid out.
                revealOffset = start
            } else {
                pendingOffset = nil
                scroll(to: start)
            }
        }
    }

    private func scroll(to offset: CGFloat) {
        withAnimation(reduceMotion ? nil : .snappy) {
            position.scrollTo(y: offset)
        }
    }
}

struct SessionPronunciation: View {
    let item: Item
    var verdict: AnswerVerdict? = nil
    var flipLayout = false
    var inlineAudio = false
    /// False on a flip front: the headword is drawn exactly where the answer shows it, and the reading's
    /// line is kept empty so nothing moves when the card flips.
    var revealsAnswer = true

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.autoplaysSessionPronunciation) private var autoplays
    @Environment(\.rubyPreferences) private var preferences
    @State private var showsDetails = false

    var body: some View {
        let standard = item.standardPronunciations
        let mainReading = standard.first
        let mismatches = verdict?.toneMismatchSyllables ?? []
        let correctedReading = verdict?.toneCorrection
        // Session answers play by a tap on the headword, which also opens its details: no separate speaker.
        let isSessionAnswer = inlineAudio || flipLayout
        VStack(alignment: isSessionAnswer ? .center : .leading, spacing: Theme.Space.xs) {
            if isSessionAnswer, item.id.kind == .character {
                characterHeader(mainReading, highlightsTone: correctedReading == mainReading && !mismatches.isEmpty)
            } else {
                HStack(alignment: isSessionAnswer ? .top : .center, spacing: Theme.Space.sm) {
                    VStack(alignment: isSessionAnswer ? .center : .leading, spacing: Theme.Space.xs) {
                        if flipLayout, !preferences.showPinyin, let mainReading {
                            Text(mainReading.pinyinMarks.isEmpty ? Pinyin.marks(mainReading.pinyin) : mainReading.pinyinMarks)
                                .font(Theme.pinyinWord)
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("session-reading")
                                .opacity(revealsAnswer ? 1 : 0)
                                .accessibilityHidden(!revealsAnswer)
                        }
                        RubyText(
                            item: item,
                            toneMismatchSyllables: correctedReading == mainReading ? mismatches : [],
                            hidesPinyin: !revealsAnswer
                        )
                        .accessibilityIdentifier(revealsAnswer ? "session-ruby" : "session-prompt")
                        if revealsAnswer {
                            AlternateReadings(item: item, excluding: correctedReading)
                        }
                    }
                    if !isSessionAnswer {
                        Spacer(minLength: 0)
                        if mainReading != nil {
                            AudioButton(action: playPronunciation)
                        }
                    }
                }
            }
            if !isSessionAnswer {
                SessionPlaybackMark(item: item)
            }
        }
        .task(id: item.id) {
            if autoplays && revealsAnswer { await environment.audio.play(item) }
        }
    }

    private func characterHeader(_ reading: Pronunciation?, highlightsTone: Bool) -> some View {
        let marks = reading.map { $0.pinyinMarks.isEmpty ? Pinyin.marks($0.pinyin) : $0.pinyinMarks } ?? ""
        let tone = Pinyin.normalize(marks).tones.first.flatMap { $0 } ?? 5
        let colour = preferences.toneColours ? Theme.tone(tone) : Theme.primaryText
        return VStack(spacing: Theme.Space.xs) {
            if !revealsAnswer {
                // The same glyph and frame as the answer's character button, which takes its place on flip.
                glyph
                    .accessibilityIdentifier("session-prompt")
                    .transition(.identity)
            } else if flipLayout {
                characterButton(marks)
                    .accessibilityIdentifier("session-ruby")
                    .transition(.identity)
            } else {
                characterButton(marks)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(item.text)
                    .accessibilityValue(preferences.showPinyin ? marks : "")
                    .accessibilityIdentifier("session-ruby")
            }
            if reading != nil, revealsAnswer, preferences.showPinyin || flipLayout {
                Text(marks)
                    .font(highlightsTone ? Theme.pinyinTitle.bold() : Theme.pinyinTitle)
                    .foregroundStyle(highlightsTone ? Theme.error : colour)
                    .underline(highlightsTone)
                    .accessibilityIdentifier("session-reading")
            } else if reading != nil, !revealsAnswer {
                // Holds the reading's line without showing or announcing it.
                Text(marks)
                    .font(Theme.pinyinTitle)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    private var glyph: some View {
        Text(item.text)
            .font(Theme.hanziTitle)
            .foregroundStyle(Theme.primaryText)
            .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
    }

    /// Plays the character once, from its details, which open next to it.
    private func characterButton(_ marks: String) -> some View {
        Button { showsDetails = true } label: {
            glyph.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.text), show details")
        .accessibilityValue(flipLayout || preferences.showPinyin ? marks : "")
        .accessibilityAddTraits(showsDetails ? .isSelected : [])
        .wordDetails(item: .card(item.id), isPresented: $showsDetails)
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
        // Session answers centre the translations under the headword, one line per language in the user's order.
        let centred = emphasizesMeaning || flipLayout
        VStack(alignment: centred ? .center : .leading, spacing: Theme.Space.xs) {
            if let primary = glosses.first {
                Text(primary)
                    .font(centred ? .largeTitle.weight(.semibold) : Theme.gloss)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .wholeCardRow()
            }
            ForEach(glosses.indices.dropFirst(), id: \.self) { index in
                Text(glosses[index])
                    .font(index == 1 || centred ? Theme.detail : Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .wholeCardRow()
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
        .multilineTextAlignment(centred ? .center : .leading)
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
    /// Whether a session answer lists its common words. Each card view starts with them hidden.
    @State private var listsExamples = false
    /// Set when the list opens, until its first word is laid out.
    @State private var revealsExamples = false
    @Environment(\.revealCardRow) private var revealCardRow

    /// Session answers, flipped or typed, keep the common words behind one control.
    private var collapsesExamples: Bool { flipLayout || emphasizesMeaning }

    var body: some View {
        let sentence = item.id.kind == .word && item.hasTranslations ? item.sentence : nil
        let examples = item.id.kind == .word ? [] : item.examples
        let showsExamples = !examples.isEmpty && (!collapsesExamples || listsExamples)
        let showsAlternateReadings = item.id.kind == .character && emphasizesMeaning
            && item.standardPronunciations.count > 1
        if sentence != nil || !examples.isEmpty || showsAlternateReadings {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                if showsAlternateReadings {
                    AlternateReadings(item: item, excluding: verdict?.toneCorrection)
                        .frame(maxWidth: .infinity)
                }
                if let sentence {
                    SentenceSection(word: item.id, sentence: sentence, settings: settings)
                        // Keep the sentence visible as it scrolls past the grading bar.
                        .environment(\.allowsPartialCardRows, true)
                } else if !examples.isEmpty {
                    VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                            if collapsesExamples {
                                examplesToggle
                            } else {
                                heading("Common words")
                            }
                            if showsExamples {
                                ForEach(examples, id: \.word) { example in
                                    exampleRow(example)
                                        // Bring the first word of the list that was just opened into view.
                                        .onGeometryChange(for: CGRect.self) { geometry in
                                            geometry.frame(in: .named(CardRows.space))
                                        } action: { frame in
                                            guard revealsExamples, example.word == examples.first?.word else { return }
                                            revealsExamples = false
                                            revealCardRow?.reveal(frame)
                                        }
                                    Divider()
                                }
                            }
                    }
                }
                if !flipLayout && preferences.showPinyin && preferences.toneColours && (sentence != nil || showsExamples) {
                    ToneColourKey()
                        .wholeCardRow()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .task(id: item.id) { await loadStatuses(examples) }
        }
    }

    /// Shows or hides the common words in place. It never grades, plays audio or changes the session.
    private var examplesToggle: some View {
        Button {
            listsExamples.toggle()
            revealsExamples = listsExamples
            if !listsExamples { revealCardRow?.reset() }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text("Common words")
                    .font(Theme.detail.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(Theme.smallCaption.weight(.semibold))
                    .rotationEffect(.degrees(listsExamples ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, Theme.Space.md)
            .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityValue(listsExamples ? "Expanded" : "Collapsed")
        .accessibilityHint(listsExamples ? "Hides the common words" : "Shows the common words")
        .accessibilityIdentifier("session-common-words")
        .wholeCardRow()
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
