import HanziKit
import SwiftUI

struct FlipCardView: View {
    let item: Item
    let status: StatusKind
    let settings: UserSettings
    let isRevealed: Bool
    let suggestedRating: Rating
    let reveal: () -> Void
    let grade: (Rating) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// One card for both faces. The front lays out the answer's rows and the grades with the answer kept
    /// out of sight, so the headword and the card frame stay where they are when the answer appears.
    var body: some View {
        let flip = Motion.flip.resolve(reduceMotion: reduceMotion)
        return VStack(spacing: 0) {
            raisedCard { face(flip) }
                .padding(.vertical, Theme.Space.lg)

            if isRevealed {
                grading
            } else {
                // The grades' room, kept empty, unannounced and untappable until the answer shows.
                grading.hidden()
            }
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.bottom, Theme.Space.sm)
        // Until the answer shows, the card and everything under it down to the bottom edge flip on a tap,
        // the place where a grade will appear included. The header above stays separate.
        .contentShape(.rect)
        .gesture(TapGesture().onEnded { reveal() }, including: isRevealed ? .subviews : .all)
        .overlay(alignment: .bottom) {
            if !isRevealed {
                // The strip under the content, over the home indicator. Swipes stay with the system.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: 0)
                    .ignoresSafeArea(.container, edges: .bottom)
                    .contentShape(.rect)
                    .onTapGesture(perform: reveal)
                    .accessibilityHidden(true)
            }
        }
    }

    private func face(_ flip: Motion.Resolved) -> some View {
        CardScrollView {
            VStack(spacing: Theme.Space.lg) {
                statusLabel
                    .wholeCardRow()
                SessionPronunciation(item: item, flipLayout: true, revealsAnswer: isRevealed)
                    .wholeCardRow()
                if isRevealed {
                    Group {
                        SessionGlosses(item: item, displayLangs: settings.displayLangs, flipLayout: true)
                        VariantButtons(item: item, enabledVarieties: settings.enabledVarieties)
                            .wholeCardRow()
                        SessionExamples(item: item, settings: settings, flipLayout: true)
                    }
                    .transition(flip.transition)
                } else {
                    frontHint
                }
            }
            .frame(maxWidth: .infinity)
            .padding(Theme.Space.xl)
            .animation(flip.animation, value: isRevealed)
            .environment(\.autoplaysSessionPronunciation, false)
            .environment(\.showsWordDetails, isRevealed)
            // Like the typed answer, a row the card's edge would cut waits until it can be shown whole.
            .environment(\.keepsWholeCardRows, true)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// The empty lines of the main translation and the next language, then the hint where Common words sits.
    private var frontHint: some View {
        VStack(spacing: Theme.Space.lg) {
            if item.id.kind == .character {
                VStack(spacing: Theme.Space.xs) {
                    Text(verbatim: " ").font(.largeTitle.weight(.semibold))
                    Text(verbatim: " ").font(Theme.detail)
                }
                .hidden()
                .accessibilityHidden(true)
            }
            Button(action: reveal) {
                Text("Tap to flip")
                    .font(Theme.detail.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, Theme.Space.md)
                    .frame(minWidth: Theme.Size.touchTarget, minHeight: Theme.Size.touchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show answer")
            .accessibilityInputLabels(["Show answer", "Tap to flip"])
            .accessibilityIdentifier("session-reveal")
        }
        .transition(.identity)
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

    private var grading: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Space.sm), count: typeSize >= .xxLarge ? 2 : 4)
        return LazyVGrid(columns: columns, spacing: Theme.Space.sm) {
            ForEach(Rating.allCases, id: \.self) { rating in
                GradeButton(rating: rating, isSelected: rating == suggestedRating) { grade(rating) }
            }
        }
    }

    private func raisedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28)
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background, in: shape)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.08), radius: 12, y: 8)
    }
}
