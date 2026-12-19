import HanziKit
import SwiftUI

struct FlipCardView: View {
    let item: Item
    let status: StatusKind
    let settings: UserSettings
    let isRevealed: Bool
    let intervals: [Rating: String]
    let reveal: () -> Void
    let useTyping: () -> Void
    let grade: (Rating) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let flip = Motion.flip.resolve(reduceMotion: reduceMotion)
        return VStack(spacing: 0) {
            if !isRevealed {
                Label("No-keyboard mode · grade yourself", systemImage: "rectangle.portrait.and.arrow.right")
                    .font(Theme.smallCaption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, Theme.Space.md)
                    .padding(.vertical, Theme.Space.xs)
                    .background(Theme.background, in: .capsule)
                    .overlay { Capsule().strokeBorder(Theme.line) }
                    .padding(.top, Theme.Space.sm)
            }

            ZStack {
                if isRevealed {
                    raisedCard { back }
                        .transition(faceTransition(from: -180, motion: flip))
                } else {
                    raisedCard { front }
                        .transition(faceTransition(from: 180, motion: flip))
                }
            }
            .animation(flip.animation, value: isRevealed)
            .padding(.vertical, Theme.Space.lg)

            if isRevealed { grading } else { frontActions }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.bottom, Theme.Space.sm)
    }

    private var front: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: Theme.Space.lg) {
                    statusLabel

                    Text(item.text)
                        .font(item.id.kind == .character ? Theme.hanziHero : Theme.hanziWord)
                        .accessibilityIdentifier("session-prompt")

                    Text("Say the pinyin and the meaning in your head, then flip the card.")
                        .font(Theme.detail)
                        .foregroundStyle(Theme.secondaryText)
                        .frame(maxWidth: 240)
                }
                .multilineTextAlignment(.center)
                .padding(Theme.Space.xl)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var back: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                statusLabel
                SessionPronunciation(item: item, flipLayout: true)
                SessionGlosses(item: item, displayLangs: settings.displayLangs, flipLayout: true)
                SessionExamples(item: item, settings: settings, flipLayout: true)
                VariantButtons(item: item, enabledVarieties: settings.enabledVarieties)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.xl)
            .environment(\.autoplaysSessionPronunciation, false)
            .environment(\.showsWordDetails, true)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// Both faces show the status stored before this card is graded.
    private var statusLabel: some View {
        let noun = item.id.kind == .character ? "character" : "word"
        return HStack(spacing: Theme.Space.sm) {
            StatusMark(kind: status, size: Theme.Size.statusDot - 2)
            Text("\(status.title) · \(noun) · rank \(item.rank)")
                .font(Theme.smallCaption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("session-status")
    }

    private var frontActions: some View {
        VStack(spacing: Theme.Space.sm) {
            Button(action: reveal) {
                Label("Show answer", systemImage: "arrow.triangle.2.circlepath")
                    .font(Theme.button)
                    .foregroundStyle(Theme.onAccent)
                    .padding(.vertical, Theme.Space.sm)
                    .frame(maxWidth: .infinity, minHeight: 60)
                    .background(Theme.accentFill, in: .rect(cornerRadius: 18))
            }
            .buttonStyle(.plain)

            Button(action: useTyping) {
                Text("Type the answer instead")
                    .font(Theme.detail.weight(.medium))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var grading: some View {
        VStack(spacing: Theme.Space.sm) {
            Text("How well did you know it?")
                .font(Theme.detail.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.sm), count: typeSize >= .xxLarge ? 2 : 4)
            LazyVGrid(columns: columns, spacing: Theme.Space.sm) {
                gradeButton(.again, title: "Didn't know", prefix: "again · ")
                gradeButton(.hard, title: "Hard")
                gradeButton(.good, title: "Knew it", prefix: "good · ")
                gradeButton(.easy, title: "Easy")
            }
        }
    }

    private func gradeButton(_ rating: Rating, title: String, prefix: String = "") -> some View {
        let highlighted = rating == .good
        let interval = intervals[rating] ?? ""
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.field)
        return Button { grade(rating) } label: {
            VStack(spacing: Theme.Space.ruby) {
                Text(title)
                    .font(Theme.smallCaption.weight(.semibold))
                Text(prefix + interval)
                    .font(Theme.interval)
                    .foregroundStyle(highlighted ? Theme.onAccent : Theme.secondaryText)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(highlighted ? Theme.onAccent : Theme.primaryText)
            .padding(.vertical, Theme.Space.sm)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(highlighted ? Theme.accentFill : Theme.background, in: shape)
            .overlay { if !highlighted { shape.strokeBorder(Theme.line) } }
        }
        .buttonStyle(GradePressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(interval)
    }

    private func raisedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background, in: shape)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.08), radius: 12, y: 8)
    }

    private func faceTransition(from angle: Double, motion: Motion.Resolved) -> AnyTransition {
        guard motion.effect == .rotation else { return motion.transition }
        return .modifier(active: FlipRotation(angle: angle), identity: FlipRotation(angle: 0))
    }
}

private nonisolated struct FlipRotation: ViewModifier, Animatable {
    var angle: Double
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0))
            // Each face is visible only while its front faces the viewer.
            .opacity(abs(angle) < 90 ? 1 : 0)
    }
}
