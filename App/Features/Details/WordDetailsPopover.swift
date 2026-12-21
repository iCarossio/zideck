import HanziKit
import SwiftUI

/// Shared by the overlay and sheet for the lifetime of one open presentation.
@MainActor
final class WordDetailsAutoplay {
    private var lastSubject: WordDetailsSubject?

    func claim(_ subject: WordDetailsSubject) -> Bool {
        guard lastSubject != subject else { return false }
        lastSubject = subject
        return true
    }
}

struct WordDetailsPopover: View {
    let subject: WordDetailsSubject
    var library: WordDetailsModel.Library?
    var playback: (any AudioPlaying)?
    var autoplay: WordDetailsAutoplay?
    let close: () -> Void

    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    @AccessibilityFocusState private var headingFocused: Bool
    @State private var loadedDetails: (model: WordDetailsModel, reading: Pronunciation?, alternates: [String])?
    @State private var loadFailed = false
    @State private var audioUnavailable = false
    @State private var localAutoplay = WordDetailsAutoplay()
    @State private var detailsHeight: CGFloat?
    @State private var viewportHeight: CGFloat = 0
    @State private var height: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            if let loadedDetails {
                header(loadedDetails.model, reading: loadedDetails.reading)
                if !loadedDetails.alternates.isEmpty {
                    Text("Also \(loadedDetails.alternates.joined(separator: " · "))")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("word-details-alternates")
                }
                if audioUnavailable {
                    Text("Audio unavailable")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.error)
                }
                ScrollView {
                    details(loadedDetails.model)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                }
                .frame(idealHeight: detailsHeight, maxHeight: detailsHeight)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewportHeight = $0 }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityIdentifier("word-details-scroll")
            } else {
                closeButton.frame(maxWidth: .infinity, alignment: .trailing)
                if loadFailed {
                    Text("Word details unavailable").font(Theme.body)
                } else {
                    ProgressView("Opening word details…")
                }
            }
        }
        .foregroundStyle(Theme.primaryText)
        .padding(Theme.Space.lg)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        // The height the details need with nothing scrolled away, whatever room they are given.
        .preference(key: WordDetailsHeightKey.self, value: height - viewportHeight + (loadedDetails == nil ? 0 : detailsHeight ?? 0))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Word details")
        .accessibilityIdentifier("word-details")
        .task(id: subject) {
            loadedDetails = nil
            loadFailed = false
            audioUnavailable = false
            detailsHeight = nil
            viewportHeight = 0
            do {
                guard let source else { throw CocoaError(.fileNoSuchFile) }
                let loaded = try await WordDetailsModel(subject: subject, library: source)
                if !Task.isCancelled {
                    let reading = occurrenceReading(loaded, in: source) ?? loaded.reading
                    loadedDetails = (model: loaded, reading: reading, alternates: alternateReadings(loaded, in: source))
                    // VoiceOver moves into the details when they open.
                    headingFocused = true
                    if let reading, (autoplay ?? localAutoplay).claim(subject) {
                        await play(reading, text: loaded.text, through: playback ?? source.audio)
                    }
                }
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
    }

    private var source: WordDetailsModel.Library? {
        library ?? environment.map {
            WordDetailsModel.Library(content: $0.content, progress: $0.progress, audio: $0.audio, bundle: $0.bundle)
        }
    }

    private var player: (any AudioPlaying)? { playback ?? source?.audio }

    private func occurrenceReading(_ model: WordDetailsModel, in source: WordDetailsModel.Library) -> Pronunciation? {
        let id: ItemID
        switch subject {
        case let .card(item, syllables) where syllables != nil:
            id = item
        case let .example(word, _):
            id = ItemID(kind: .word, key: word.word)
        default:
            return nil
        }
        guard let item = source.content.item(id), let resources = source.bundle.resourceURL else { return nil }
        let library = AudioLibrary(root: resources.appendingPathComponent("Audio", isDirectory: true))
        let displayed = Pinyin.normalize(model.syllables.joined(separator: " "))
        return (item.standardPronunciations + item.variants(Set(Variety.allCases))).first { reading in
            guard let key = reading.audioKey else { return false }
            let candidate = Pinyin.normalize(reading.pinyin.isEmpty ? reading.pinyinMarks : reading.pinyin)
            return candidate.base == displayed.base
                && candidate.tones.map { $0 ?? 5 } == displayed.tones.map { $0 ?? 5 }
                && library.url(for: key) != nil
        }
    }

    /// The other standard readings of the card, such as kuài beside huì for 会.
    private func alternateReadings(_ model: WordDetailsModel, in source: WordDetailsModel.Library) -> [String] {
        let id: ItemID = switch subject {
        case let .card(item, _): item
        case let .example(word, _): ItemID(kind: .word, key: word.word)
        }
        guard let item = source.content.item(id) else { return [] }
        let shown = Pinyin.normalize(model.syllables.joined(separator: " "))
        var seen = Set<String>()
        return item.standardPronunciations.compactMap { reading in
            let marks = reading.pinyinMarks.isEmpty ? Pinyin.marks(reading.pinyin) : reading.pinyinMarks
            let candidate = Pinyin.normalize(marks)
            let isShown = candidate.base == shown.base
                && candidate.tones.map { $0 ?? 5 } == shown.tones.map { $0 ?? 5 }
            guard !marks.isEmpty, !isShown, seen.insert(marks).inserted else { return nil }
            return marks
        }
    }

    private func play(_ reading: Pronunciation, text: String, through player: any AudioPlaying) async {
        await player.play(reading, text: text)
        if !Task.isCancelled, let audio = player as? AudioPlayer {
            audioUnavailable = audio.lastPlayback == nil || audio.lastPlayback?.source == .missing
        }
    }

    private func header(_ model: WordDetailsModel, reading: Pronunciation?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: Theme.Space.sm) {
                heading(model).fixedSize()
                Spacer(minLength: 0)
                actions(model, reading: reading).fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                actions(model, reading: reading).frame(maxWidth: .infinity, alignment: .trailing)
                heading(model)
            }
        }
    }

    private func heading(_ model: WordDetailsModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(colouredPinyin(model.syllables)).font(Theme.detail)
            Text(model.text).font(.custom("PingFangSC-Regular", size: 32, relativeTo: .title))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.text)
        .accessibilityValue(model.syllables.joined(separator: " "))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("word-details-heading")
        .accessibilityFocused($headingFocused)
    }

    private func colouredPinyin(_ syllables: [String]) -> AttributedString {
        var pinyin = AttributedString()
        for syllable in syllables {
            if !pinyin.characters.isEmpty { pinyin.append(AttributedString(" ")) }
            var run = AttributedString(syllable)
            run.foregroundColor = Theme.tone(Pinyin.normalize(syllable).tones.first.flatMap { $0 } ?? 5)
            pinyin.append(run)
        }
        return pinyin
    }

    private func actions(_ model: WordDetailsModel, reading: Pronunciation?) -> some View {
        HStack(spacing: Theme.Space.xs) {
            if let partOfSpeech = model.partOfSpeech {
                Text(partOfSpeech)
                    .font(Theme.smallCaption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, Theme.Space.sm)
                    .padding(.vertical, Theme.Space.xs)
                    .background(Theme.surface, in: .rect(cornerRadius: 6))
            }
            if let reading, let player {
                button("Play word", icon: "speaker.wave.1", fill: Theme.accentFill, tint: Theme.onAccent) {
                    Task { await play(reading, text: model.text, through: player) }
                }
            }
            closeButton
        }
    }

    private var closeButton: some View {
        button("Close details", icon: "xmark", fill: Theme.surface, tint: Theme.secondaryText, action: close)
    }

    private func button(
        _ title: LocalizedStringKey, icon: String, fill: Color, tint: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(fill, in: .circle)
                .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func details(_ model: WordDetailsModel) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                ForEach(model.meanings.indices, id: \.self) { index in
                    Text(model.meanings[index])
                        .font(index == 0 ? Theme.body.bold() : Theme.caption)
                        .foregroundStyle(index == 0 ? Theme.primaryText : Theme.secondaryText)
                }
            }
            Divider().overlay(Theme.line)
            WordPartsTree(characters: model.characters)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Each character of a word with its meaning, status and parts, as a tree. The details popover and the
/// character and word detail pages show it.
struct WordPartsTree: View {
    let characters: [WordDetailsModel.CharacterDetails]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            ForEach(characters.indices, id: \.self) { index in
                characterTree(characters[index])
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func characterTree(_ character: WordDetailsModel.CharacterDetails) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Space.sm) {
                Text(character.text).font(Theme.hanziRow)
                if let meaning = character.meaning { Text(meaning).font(Theme.detail) }
                Spacer(minLength: 0)
                if let status = character.status {
                    StatusMark(kind: status)
                        .accessibilityIdentifier("word-details-status-\(character.text)")
                }
            }
            if character.isBasicComponent, let part = character.parts.first {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Basic component: cannot be split further")
                    if part.meaning != "basic component", !part.meaning.isEmpty {
                        Text(part.meaning)
                    }
                }
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, Theme.Space.md)
            } else if character.parts.isEmpty {
                Text("No breakdown available")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
            } else {
                VStack(spacing: 0) {
                    ForEach(character.parts.indices, id: \.self) { index in
                        partRow(character.parts[index], isLast: index == character.parts.count - 1)
                    }
                }
                .padding(.leading, Theme.Space.sm + Theme.Space.ruby)
            }
        }
    }

    private func partRow(_ part: CharacterPart, isLast: Bool) -> some View {
        HStack(spacing: Theme.Space.sm) {
            Text(part.part)
                .font(.custom("PingFangSC-Regular", size: 17, relativeTo: .body))
                .padding(.horizontal, Theme.Space.xs)
                .background(Theme.surface, in: .rect(cornerRadius: 5))
            Text(part.meaning)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 0)
        }
        .padding(.vertical, Theme.Space.ruby)
        .padding(.leading, Theme.Space.md)
        .background(alignment: .leading) {
            Canvas { context, size in
                let center = size.height / 2
                let branch = Path { path in
                    path.move(to: CGPoint(x: 1, y: 0))
                    path.addLine(to: CGPoint(x: 1, y: isLast ? center : size.height))
                    path.move(to: CGPoint(x: 1, y: center))
                    path.addLine(to: CGPoint(x: Theme.Space.md, y: center))
                }
                context.stroke(branch, with: .color(Theme.line), lineWidth: 2)
            }
            .accessibilityHidden(true)
        }
    }
}

/// The parts tree of a card, loaded like the details popover, for the detail pages.
struct WordPartsSection: View {
    let item: Item

    @Environment(AppEnvironment.self) private var environment
    @State private var characters: [WordDetailsModel.CharacterDetails] = []

    var body: some View {
        WordPartsTree(characters: characters)
            .task(id: item.id) {
                let library = WordDetailsModel.Library(
                    content: environment.content, progress: environment.progress,
                    audio: environment.audio, bundle: environment.bundle
                )
                characters = (try? await WordDetailsModel(subject: .card(item.id), library: library))?.characters ?? []
            }
    }
}

private struct WordDetailsPresentation: ViewModifier {
    let item: WordDetailsSubject
    @Binding var isPresented: Bool
    var library: WordDetailsModel.Library?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityFocusState private var wordFocused: Bool
    @State private var id = UUID()
    @State private var autoplay = WordDetailsAutoplay()

    func body(content: Content) -> some View {
        presented(content)
            .accessibilityFocused($wordFocused)
            // VoiceOver returns to the word when its details close.
            .onChange(of: isPresented) { wasPresented, presented in
                if wasPresented && !presented {
                    autoplay = WordDetailsAutoplay()
                    wordFocused = true
                }
            }
    }

    @ViewBuilder
    private func presented(_ content: Content) -> some View {
        let binding = $isPresented
        if dynamicTypeSize >= .xxLarge {
            content.sheet(isPresented: $isPresented) {
                WordDetailsPopover(subject: item, library: library, autoplay: autoplay) { binding.wrappedValue = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .presentationBackground(Theme.background)
            }
        } else {
            // The nearest `wordDetailsHost()` draws the panel next to the word.
            content.anchorPreference(key: WordDetailsRequestKey.self, value: .bounds) { anchor in
                isPresented ? WordDetailsRequest(
                    id: id, anchor: anchor, subject: item, library: library, autoplay: autoplay,
                    close: { binding.wrappedValue = false }
                ) : nil
            }
        }
    }
}

extension View {
    func wordDetails(
        item: WordDetailsSubject, isPresented: Binding<Bool>, library: WordDetailsModel.Library? = nil
    ) -> some View {
        modifier(WordDetailsPresentation(item: item, isPresented: isPresented, library: library))
    }
}
