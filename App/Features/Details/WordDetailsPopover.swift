import HanziKit
import SwiftUI

struct WordDetailsPopover: View {
    let subject: WordDetailsSubject
    var library: WordDetailsModel.Library?

    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    @Environment(\.dismiss) private var dismiss
    @State private var model: WordDetailsModel?
    @State private var loadFailed = false
    @State private var audioUnavailable = false
    @State private var detailsHeight: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            if let model {
                header(model)
                if audioUnavailable {
                    Text("Audio unavailable")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.error)
                }
                ScrollView {
                    details(model)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0 }
                }
                .frame(idealHeight: detailsHeight, maxHeight: detailsHeight)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Word details")
        .accessibilityIdentifier("word-details")
        .task(id: subject) {
            model = nil
            loadFailed = false
            audioUnavailable = false
            detailsHeight = nil
            do {
                guard let source else { throw CocoaError(.fileNoSuchFile) }
                let loaded = try await WordDetailsModel(subject: subject, library: source)
                if !Task.isCancelled { model = loaded }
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

    private func header(_ model: WordDetailsModel) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: Theme.Space.sm) {
                heading(model).fixedSize()
                Spacer(minLength: 0)
                actions(model).fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                actions(model).frame(maxWidth: .infinity, alignment: .trailing)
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

    private func actions(_ model: WordDetailsModel) -> some View {
        HStack(spacing: Theme.Space.xs) {
            if let partOfSpeech = model.partOfSpeech {
                Text(partOfSpeech)
                    .font(Theme.smallCaption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, Theme.Space.sm)
                    .padding(.vertical, Theme.Space.xs)
                    .background(Theme.surface, in: .rect(cornerRadius: 6))
            }
            if let reading = model.reading, let audio = source?.audio {
                button("Play word", icon: "speaker.wave.1", fill: Theme.accentFill, tint: Theme.onAccent) {
                    Task {
                        await audio.play(reading, text: model.text)
                        audioUnavailable = audio.lastPlayback == nil || audio.lastPlayback?.source == .missing
                    }
                }
            }
            closeButton
        }
    }

    private var closeButton: some View {
        button("Close details", icon: "xmark", fill: Theme.surface, tint: Theme.secondaryText) { dismiss() }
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
    @State private var anchorView = UIView()

    func body(content: Content) -> some View {
        if dynamicTypeSize >= .xxLarge {
            content.sheet(isPresented: $isPresented) {
                details
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .presentationBackground(Theme.background)
            }
        } else {
            let placement = popoverPlacement
            content
                .background { PopoverAnchor(view: anchorView).allowsHitTesting(false) }
                .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: placement.edge) {
                    details
                        .frame(idealWidth: 350, maxWidth: 358, maxHeight: placement.height)
                        .presentationSizing(.fitted)
                        .presentationBackground(Theme.background)
                        .presentationCompactAdaptation(.popover)
                }
        }
    }

    private var popoverPlacement: (edge: Edge, height: CGFloat) {
        let maximumHeight: CGFloat = 420
        guard let window = anchorView.window else { return (.top, maximumHeight) }

        let anchor = anchorView.convert(anchorView.bounds, to: window)
        let safeArea = window.safeAreaLayoutGuide.layoutFrame
        let above = anchor.minY - safeArea.minY
        let below = safeArea.maxY - anchor.maxY
        // Leave room for the system arrow and the gap around the popover.
        let clearance = Theme.Space.xl
        let opensBelow = below >= maximumHeight + clearance || below >= above
        let availableHeight = (opensBelow ? below : above) - clearance
        return (opensBelow ? .top : .bottom, min(maximumHeight, availableHeight))
    }

    private var details: some View { WordDetailsPopover(subject: item, library: library) }
}

private struct PopoverAnchor: UIViewRepresentable {
    let view: UIView

    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

extension View {
    func wordDetails(
        item: WordDetailsSubject, isPresented: Binding<Bool>, library: WordDetailsModel.Library? = nil
    ) -> some View {
        modifier(WordDetailsPresentation(item: item, isPresented: isPresented, library: library))
    }
}
