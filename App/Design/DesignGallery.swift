#if DEBUG
import HanziKit
import SwiftUI

struct DesignGallery: View {
    private enum Page: String, CaseIterable {
        case ruby = "Ruby"
        case sentence = "Sentence"
        case controls = "Controls"
        case states = "States"
        case details = "Details"
    }

    @State private var page: Page = .ruby
    @State private var toneColours = false
    @State private var rating: Rating = .good
    @State private var samples: Samples?
    @State private var libraryFailed = false
    @State private var variantUnavailable = false
    @State private var selectedDetails: WordDetailsSubject?
    @State private var detailsSettings = UserSettings()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            Text("Design Gallery")
                .font(Theme.screenTitle)
                .foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, Theme.Space.xl)
            sectionPicker
                .padding(.horizontal, Theme.Space.xl)

            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    switch page {
                    case .ruby:
                        if let samples {
                            rubySamples(samples)
                        } else if libraryFailed {
                            EmptyState(title: "Couldn’t open Zideck", message: "The study library could not be opened.")
                        } else {
                            ProgressView("Opening study library…")
                        }
                    case .sentence:
                        sentenceSample
                    case .controls:
                        controls
                    case .states:
                        states
                    case .details:
                        if let samples { detailsSamples(samples) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Theme.Space.xl)
                .padding(.bottom, Theme.Space.xl)
            }
            .id(page)
        }
        .padding(.top, Theme.Space.sm)
        .wordDetailsHost()
        .background(Theme.background.ignoresSafeArea())
        .tint(Theme.accent)
        .task {
            if samples == nil {
                samples = try? Samples()
                libraryFailed = samples == nil
            }
        }
    }

    private var sectionPicker: some View {
        HStack(spacing: Theme.Space.xs) {
            ForEach(Page.allCases, id: \.self) { section in
                let selected = page == section
                Button {
                    page = section
                } label: {
                    Text(section.rawValue)
                        .font(Theme.caption.weight(.semibold))
                        .foregroundStyle(selected ? Theme.primaryText : Theme.secondaryText)
                        .frame(minWidth: Theme.Size.touchTarget, maxWidth: .infinity,
                               minHeight: Theme.Size.touchTarget)
                        .background(selected ? Theme.background : .clear,
                                    in: .rect(cornerRadius: Theme.Radius.cell))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(Theme.Space.xs)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Gallery section")
    }

    private func rubySamples(_ samples: Samples) -> some View {
        Group {
            toneToggle

            HStack(alignment: .bottom, spacing: Theme.Space.xl) {
                RubyText(item: samples.character, toneColours: toneColours)
                    .accessibilityIdentifier("ruby-character")
                Divider().overlay(Theme.line)
                RubyText(item: samples.word, toneColours: toneColours)
                    .accessibilityIdentifier("ruby-word")
                Spacer(minLength: 0)
            }
            .fixedSize(horizontal: false, vertical: true)

            RubyText(item: samples.longWord, toneColours: toneColours)
                .accessibilityIdentifier("ruby-long-word")
        }
    }

    private var toneToggle: some View {
        Button {
            toneColours.toggle()
        } label: {
            HStack {
                Text("Tone colours")
                    .font(Theme.body)
                    .foregroundStyle(Theme.primaryText)
                Spacer()
                Toggle("Tone colours", isOn: .constant(toneColours))
                    .labelsHidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Theme.Size.touchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle("Tone colours", isOn: $toneColours)
        }
    }

    private var sentenceSample: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack {
                Text("Example")
                    .font(Theme.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.sm)
                if let samples {
                    AudioButton(style: .inline, accessibilityTitle: "Play sentence") {
                        Task {
                            let sentence = Samples.sentence
                            let reading = Pronunciation(variety: .standard, position: 0,
                                                        pinyin: Samples.sentencePinyin, pinyinMarks: sentence.pinyinMarks)
                            await samples.play(reading, text: sentence.hanzi)
                        }
                    }
                }
            }

            RubyText(sentence: Samples.sentence, toneColours: toneColours, highlighting: "有心人")
                .accessibilityIdentifier("ruby-sentence")
            Text(Samples.sentence.translations[.en, default: ""])
                .font(Theme.detail.weight(.medium))
                .foregroundStyle(Theme.primaryText)
        }
        .padding(Theme.Space.lg)
        .frame(maxWidth: 268, alignment: .leading)
        .background(Theme.background, in: .rect(cornerRadius: Theme.Radius.button))
        .overlay { RoundedRectangle(cornerRadius: Theme.Radius.button).strokeBorder(Theme.line) }
    }

    private var controls: some View {
        Group {
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                HStack {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text("good, well")
                            .font(Theme.gloss)
                            .foregroundStyle(Theme.primaryText)
                        Text("bon, bien · bueno, bien")
                            .font(Theme.detail)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: Theme.Space.sm)
                    if let samples, let reading = resolve(item: samples.character) {
                        AudioButton {
                            Task { await samples.play(reading, text: samples.character.text) }
                        }
                    }
                }
                Text("fine, all right, okay · convenable, d’accord, agréable · adecuado, de acuerdo")
                    .font(Theme.detail)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("gallery-gloss")
            }

            if let samples, let reading = resolve(item: samples.word, variety: .fullTone) {
                HStack(spacing: Theme.Space.md) {
                    VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                        Text("Also heard, full tone (Taiwan, south)")
                            .font(Theme.smallCaption)
                            .foregroundStyle(Theme.secondaryText)
                        Text(reading.pinyinMarks)
                            .font(Theme.answer)
                            .foregroundStyle(Theme.primaryText)
                        if variantUnavailable {
                            Text("Audio unavailable")
                                .font(Theme.smallCaption)
                                .foregroundStyle(Theme.error)
                        }
                    }
                    Spacer(minLength: 0)
                    AudioButton(label: "台") {
                        Task {
                            variantUnavailable = await samples.play(reading, text: samples.word.text) != .file
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.lg)
                .padding(.vertical, Theme.Space.sm)
                .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.field))
            }

            VStack(spacing: Theme.Space.sm) {
                VerdictBadge(.correct, title: "Your pinyin", answer: "hao", note: "Right. Tone not typed: 3rd")
                VerdictBadge(.partial, title: "Your meaning", answer: "copain", note: "Close: ami, friend")
                VerdictBadge(.wrong, title: "Your meaning", answer: "bad", note: "Expected: good, well")
            }

            HStack(spacing: Theme.Space.sm) {
                grade(.again, interval: "1 min")
                grade(.hard, interval: "6 min")
                grade(.good, interval: "10 min")
                grade(.easy, interval: "4 days")
            }
            PrimaryButton("Start session") { page = .ruby }
        }
    }

    private func grade(_ value: Rating, interval: String) -> some View {
        GradeButton(rating: value, interval: interval, isSelected: rating == value) { rating = value }
    }

    private var states: some View {
        Group {
            HStack(spacing: Theme.Space.lg) {
                ForEach([CardStatus.learned, .learning, .new], id: \.self) { status in
                    let dot = StatusDot(status: status)
                    HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
                        dot.accessibilityHidden(true)
                        Text(dot.title)
                            .font(Theme.smallCaption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }

            VStack(spacing: Theme.Space.lg) {
                EmptyState(title: "Nothing due", message: "You’re caught up on your reviews.")
                Divider().overlay(Theme.line)
                EmptyState(
                    title: "Audio unavailable",
                    message: "This recording could not be played.",
                    icon: "speaker.slash", tint: Theme.error
                )
                Divider().overlay(Theme.line)
                ProgressView("Opening study library…")
                    .font(Theme.detail)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(Theme.Space.xl)
            }
            .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.card))
        }
    }

    private func detailsSamples(_ samples: Samples) -> some View {
        let library = samples.detailsLibrary
        let englishFirst = detailsSettings.displayLangs.first == .en
        return VStack(alignment: .leading, spacing: Theme.Space.lg) {
            Button(englishFirst ? "English first" : "French first") {
                Task {
                    var settings = detailsSettings
                    settings.displayLangs = englishFirst ? [.fr, .en] : [.en, .fr]
                    if (try? await library.progress.save(settings: settings)) != nil {
                        detailsSettings = settings
                    }
                }
            }
            .padding(.vertical, Theme.Space.md)
            .accessibilityIdentifier("details-gallery-language-order")

            HStack(spacing: Theme.Space.sm) {
                detailsButton("学生", subject: .card(ItemID(kind: .word, key: "学生")), library: library)
                detailsButton("什么", subject: .card(ItemID(kind: .word, key: "什么")), library: library)
                detailsButton("好", subject: .card(samples.character.id), library: library)
                detailsButton("一", subject: .card(ItemID(kind: .character, key: "一")), library: library)
            }
            HStack(spacing: Theme.Space.sm) {
                ForEach(samples.detailsExamples, id: \.word) { example in
                    detailsButton(example.word, subject: .example(example), library: library)
                }
            }

            if let sentence = samples.detailsSentence,
               let token = sentence.tokens.first, let id = token.itemID,
               let syllable = RubyText.units(for: sentence.hanzi, pinyinMarks: sentence.pinyinMarks).first?.pinyin {
                HStack(spacing: Theme.Space.sm) {
                    detailsButton(token.text, subject: .card(id, syllables: [syllable]), library: library)
                    Text(sentence.hanzi).font(Theme.detail).foregroundStyle(Theme.secondaryText)
                }
            }
        }
    }

    private func detailsButton(
        _ text: String, subject: WordDetailsSubject, library: WordDetailsModel.Library
    ) -> some View {
        Button {
            selectedDetails = subject
        } label: {
            Text(text)
                .font(Theme.hanziRow)
                .padding(.horizontal, Theme.Space.sm)
                .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
                .background(selectedDetails == subject ? Theme.accentTint : Theme.surface,
                            in: .rect(cornerRadius: Theme.Radius.cell))
        }
        .buttonStyle(.plain)
        .wordDetails(item: subject, isPresented: Binding(
            get: { selectedDetails == subject },
            set: { if !$0 && selectedDetails == subject { selectedDetails = nil } }
        ), library: library)
    }

    private struct Samples {
        let character: Item
        let word: Item
        let longWord: Item
        let detailsLibrary: WordDetailsModel.Library
        let detailsExamples: [ExampleWord]
        let detailsSentence: Sentence?
        private let audio: AudioPlayer

        @MainActor
        init() throws {
            guard let database = Bundle.main.url(forResource: "content", withExtension: "sqlite"),
                  let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
            let content = try ContentStore(path: database.path)
            guard let character = content.item(ItemID(kind: .character, key: "好")),
                  let word = content.item(ItemID(kind: .word, key: "朋友")),
                  let longWord = content.item(ItemID(kind: .word, key: "中华人民共和国"))
            else { throw CocoaError(.fileReadCorruptFile) }
            self.character = character
            self.word = word
            self.longWord = longWord
            let audioLibrary = AudioLibrary(root: resources.appendingPathComponent("Audio"))
            audio = AudioPlayer(library: audioLibrary)
            detailsLibrary = WordDetailsModel.Library(
                content: content, progress: try ProgressStore(), audio: AudioPlayer(library: audioLibrary),
                bundle: .main
            )
            detailsExamples = content.item(ItemID(kind: .character, key: "吗"))?.examples ?? []
            detailsSentence = content.item(ItemID(kind: .word, key: "打破"))?.sentence
        }

        @MainActor
        @discardableResult
        func play(_ reading: Pronunciation, text: String) async -> PlaybackSource? {
            audio.allowSynthesis = reading.variety == .standard
            await audio.play(reading, text: text)
            return audio.lastPlayback?.source
        }

        // CC-CEDICT has this ten-character idiom, including the medial comma.
        static let sentencePinyin = "tian1 xia4 wu2 nan2 shi4 , zhi3 pa4 you3 xin1 ren2"
        static let sentence = Sentence(
            hanzi: "天下无难事，只怕有心人",
            pinyinMarks: Pinyin.marks(sentencePinyin),
            translations: [.en: "Persistence will overcome."]
        )
    }
}
#endif
