import HanziKit
import SwiftUI
import UIKit

struct SessionView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ReminderScheduler.self) private var reminder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var model: SessionViewModel
    @FocusState private var field: CardFrontView.Field?
    /// Whether the card shown is a repeat after an Again rating, with the card it was read for.
    @State private var retry: (card: CardKey, isAfterMistake: Bool)?

    /// One showing of a quiz card. The reviewed count tells a repeat of the same card apart.
    private struct CardKey: Hashable {
        let item: ItemID
        let reviewed: Int
    }

    private enum Presentation: Hashable {
        case loading, introduction(ItemID), card(CardKey), summary, failed
    }

    init(kind: ItemKind, scope: SessionScope = .all, newCards: Bool = true) {
        _model = State(initialValue: SessionViewModel(kind: kind, scope: scope, newCards: newCards))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            sessionContent
        }
        // The session card backs, typed and flipped, draw word details here.
        .wordDetailsHost()
        .background {
            if model.typesAnswers {
                StudyKeyboard(submit: keyboardSubmit, grade: keyboardGrade)
                    .frame(width: 0, height: 0)
            }
        }
        .background(ground.ignoresSafeArea())
        .foregroundStyle(Theme.primaryText)
        .interactiveDismissDisabled()
        .onDisappear { model.close() }
        .task { await model.open(using: environment) }
        .task(id: cardKey) {
            guard let cardKey else { return }
            let isAfterMistake = await environment.session.isRetryAfterMistake
            guard !Task.isCancelled else { return }
            retry = (cardKey, isAfterMistake)
        }
        .task(id: frontID) {
            guard frontID != nil else {
                field = nil
                return
            }
            await Task.yield()
            guard !Task.isCancelled, frontID != nil else { return }
            field = .pinyin
        }
        .sensoryFeedback(.success, trigger: completedReviewSession) { _, completed in completed }
        .onChange(of: completedReviewSession) { _, completed in
            if completed { reminder.recordSessionCompletion(using: environment) }
        }
        .alert("Study session", isPresented: Binding(
            get: { model.operationError != nil },
            set: { if !$0 { model.operationError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.operationError ?? "")
        }
    }

    private var presentation: Presentation {
        switch model.phase {
        case let .introduction(item): .introduction(item.id)
        case let .front(item), let .flipped(item), let .back(item, _):
            .card(CardKey(item: item.id, reviewed: model.progress?.reviewed ?? 0))
        case .loading: .loading
        case .complete: .summary
        case .failed: .failed
        }
    }

    private var sessionContent: some View {
        let arrival = Motion.cardArrival.resolve(reduceMotion: reduceMotion)
        let exit = Motion.cardExit.resolve(reduceMotion: reduceMotion)
        let summary = Motion.summary.resolve(reduceMotion: reduceMotion)
        return ZStack {
            switch presentation {
            case .loading:
                ProgressView("Opening session…")
                    .frame(maxHeight: .infinity)
                    .transition(.identity)
            case .introduction, .card:
                cardContent
                    // Animate the card's position and opacity without animating its internal layout.
                    .transaction { $0.animation = nil }
                    .id(presentation)
                    .transition(.asymmetric(insertion: arrival.transition, removal: exit.transition))
                    .zIndex(1)
            case .summary:
                endScreen
                    .transition(.asymmetric(insertion: summary.transition, removal: .identity))
                    .zIndex(1)
            case .failed:
                VStack(spacing: Theme.Space.lg) {
                    Spacer()
                    EmptyState(
                        title: "Couldn’t load the session", message: "Try opening your cards again.",
                        icon: "exclamationmark.triangle", tint: Theme.error
                    )
                    Spacer()
                    PrimaryButton("Try Again") { Task { await model.load() } }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(Theme.Space.xl)
                .transition(.identity)
            }
        }
        .animation(arrival.animation, value: presentation)
    }

    @ViewBuilder
    private var cardContent: some View {
        @Bindable var model = model
        switch model.phase {
        case let .introduction(item):
            IntroductionView(item: item, settings: model.settings) {
                Task { await model.gotIt() }
            }
            .environment(\.autoplaysSessionPronunciation, model.typesAnswers)
            .disabled(model.isBusy)
        case let .front(item), let .flipped(item):
            if model.typesAnswers {
                CardFrontView(
                    item: item, status: model.status, pinyin: $model.pinyin, meaning: $model.meaning,
                    canCheck: model.canCheck, check: { Task { await model.reveal() } },
                    skip: { Task { await model.reveal(skipped: true) } }, field: $field
                )
                .disabled(model.isBusy)
            } else {
                FlipCardView(
                    item: item, status: model.status, settings: model.settings, isRevealed: model.isFlipped,
                    suggestedRating: model.suggestedRating,
                    reveal: { Task { await model.reveal() } },
                    grade: { rating in Task { await model.commit(selfRating: rating) } }
                )
                .disabled(model.isBusy)
            }
        case let .back(item, verdict):
            CardBackView(item: item, settings: model.settings, review: .init(
                status: model.status, pinyin: model.pinyin, meaning: model.meaning, verdict: verdict,
                rating: $model.rating, flagged: model.flagged, overrideMeaning: model.overrideMeaning,
                flag: { Task { await model.flag() } }, commit: { Task { await model.commit() } }
            ))
            .disabled(model.isBusy)
        default:
            EmptyView()
        }
    }

    private var cardKey: CardKey? {
        if case let .card(key) = presentation { return key }
        return nil
    }

    private var showsPreviousMistake: Bool {
        guard let retry, let cardKey else { return false }
        return retry.card == cardKey && retry.isAfterMistake
    }

    private var frontID: ItemID? {
        guard model.typesAnswers, case let .front(item) = model.phase else { return nil }
        return item.id
    }

    private var ground: Color {
        switch model.phase {
        case .front where !model.typesAnswers, .flipped:
            return Theme.surface
        default:
            return Theme.background
        }
    }

    private var completedReviewSession: Bool {
        guard case .complete = model.phase else { return false }
        return (model.progress?.reviewed ?? 0) > 0
    }

    private var keyboardSubmit: (() -> Void)? {
        guard model.typesAnswers else { return nil }
        return switch model.phase {
        case .loading: nil
        case .introduction: { Task { await model.gotIt() } }
        case .front: field == nil ? { field = .pinyin } : nil
        case .back: { Task { await model.commit() } }
        case .flipped: nil
        case .complete: closeSession
        case .failed: { Task { await model.load() } }
        }
    }

    private var keyboardGrade: ((Rating) -> Void)? {
        guard model.typesAnswers, case .back = model.phase else { return nil }
        return { rating in
            if !model.isBusy { model.rating = rating }
        }
    }

    private func closeSession() {
        model.close()
        dismiss()
    }

    private var topBar: some View {
        let done = model.progress?.done ?? 0
        let total = model.progress?.total ?? 0
        let fraction = total > 0 ? Double(done) / Double(total) : 0
        let percent = fraction.formatted(.percent.precision(.fractionLength(0...2)).rounded(rule: .down))
        return VStack(alignment: .leading, spacing: 0) {
            if showsPreviousMistake {
                // Above the progress bar and aligned with its start; read before the card.
                // Upper case on screen only: `textCase` would also upper-case the spoken label.
                Text(String(localized: "Previous mistake").uppercased())
                    .font(Theme.interval.bold())
                    .tracking(0.8)
                    .foregroundStyle(Theme.error)
                    .padding(.leading, Theme.Size.touchTarget + Theme.Space.md)
                    .padding(.top, Theme.Space.xs)
                    .accessibilityLabel("Previous mistake")
                    .accessibilityIdentifier("session-previous-mistake")
            }
            progressRow(done: done, total: total, fraction: fraction, percent: percent)
        }
        .padding(.horizontal, Theme.Space.lg + Theme.Space.xs)
    }

    private func progressRow(done: Int, total: Int, fraction: Double, percent: String) -> some View {
        let motion = Motion.progress.resolve(reduceMotion: reduceMotion)
        return HStack(spacing: Theme.Space.md) {
            Button(action: closeSession) {
                Image(systemName: "xmark")
                    .font(Theme.verdictIcon)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close session")
            .keyboardShortcut(.cancelAction)

            GeometryReader { geometry in
                let fillWidth = geometry.size.width * fraction
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(ground == Theme.surface ? Theme.line : Theme.surface)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("session-progress-track")
                    ZStack(alignment: .leading) {
                        ProgressFill(
                            size: CGSize(width: fillWidth, height: geometry.size.height),
                            animation: motion.effect == .width ? motion.animation : nil
                        )
                        .frame(width: fillWidth)
                        .id(motion.effect == .crossfade ? fraction : nil)
                        .transition(motion.transition)
                    }
                    .animation(motion.effect == .crossfade ? motion.animation : nil, value: fraction)
                }
            }
            .frame(height: 6)

            // The next card to finish, so a session opens on "1 of 5" while the bar is still empty.
            Text("\(min(done + 1, total)) of \(total)")
                .font(Theme.caption.weight(.medium))
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
                .accessibilityValue("\(percent) complete")
                .accessibilityIdentifier("session-progress")

            typingEntry
        }
    }

    /// Switches the flip front to typing for this card. Its place is kept on every session screen, so the
    /// progress bar and the card never shift when it shows or hides.
    @ViewBuilder
    private var typingEntry: some View {
        if model.offersTyping {
            typingButton
        } else {
            typingButton.hidden()
        }
    }

    private var typingButton: some View {
        Button { model.useTyping() } label: {
            Image(systemName: "keyboard")
                .font(Theme.verdictIcon)
                .foregroundStyle(Theme.secondaryText)
                .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Type the answer instead")
        .accessibilityIdentifier("session-type-instead")
    }

    private var endScreen: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: Theme.Space.lg) {
                    if model.progress?.reviewed == 0 {
                        EmptyState(title: "Nothing due", message: "Come back when more cards are ready.")
                    } else {
                        EmptyState(
                            title: "Session complete", message: "Your progress has been saved.",
                            icon: "checkmark.circle", tint: Theme.accent
                        )
                    }
                    Grid(alignment: .leading, horizontalSpacing: Theme.Space.xxl, verticalSpacing: Theme.Space.md) {
                        summaryRow("Reviewed", count: model.progress?.reviewed ?? 0)
                        summaryRow("New", count: model.progress?.introduced ?? 0)
                        summaryRow("Again", count: model.progress?.again ?? 0)
                    }
                    .font(Theme.body)
                    .padding(Theme.Space.xl)
                    .frame(maxWidth: .infinity)
                    .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.card))
                }
                .padding(.vertical, Theme.Space.xxl)
            }
            PrimaryButton("Done", action: closeSession)
                .keyboardShortcut(.defaultAction)
                .padding(.vertical, Theme.Space.md)
        }
        .padding(.horizontal, Theme.Space.xl)
    }

    private func summaryRow(_ label: String, count: Int) -> some View {
        GridRow {
            Text(label)
                .accessibilityValue(count.formatted())
                .accessibilityIdentifier("session-summary-\(label.lowercased())")
            Text(count, format: .number)
                .monospacedDigit()
                .fontWeight(.semibold)
                .gridColumnAlignment(.trailing)
                .accessibilityHidden(true)
        }
    }
}

private struct ProgressFill: UIViewRepresentable {
    let size: CGSize
    let animation: Animation?

    func makeUIView(context: Context) -> FillView {
        let view = FillView()
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "session-progress-fill"
        view.capsule.backgroundColor = UIColor(Theme.accentFill)
        view.capsule.frame.size = size
        view.capsule.layer.cornerRadius = size.height / 2
        view.addSubview(view.capsule)
        return view
    }

    func updateUIView(_ view: FillView, context: Context) {
        guard view.capsule.frame.size != size else { return }
        // The accessible fill view has its final size while its visible capsule animates.
        let resize = {
            view.capsule.frame.size = size
            view.capsule.layer.cornerRadius = size.height / 2
        }
        if let animation {
            UIView.animate(animation, changes: resize)
        } else {
            resize()
        }
    }

    final class FillView: UIView {
        let capsule = UIView()
    }
}
