import HanziKit
import SwiftUI

struct SessionView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ReminderScheduler.self) private var reminder
    @Environment(\.dismiss) private var dismiss
    @State private var model: SessionViewModel
    @FocusState private var field: CardFrontView.Field?
    /// Whether the card shown is a repeat after an Again rating, with the card it was read for.
    @State private var retry: (card: CardKey, isAfterMistake: Bool)?

    /// One showing of a quiz card. The reviewed count tells a repeat of the same card apart.
    private struct CardKey: Equatable {
        let item: ItemID
        let reviewed: Int
    }

    init(kind: ItemKind, scope: SessionScope = .all) {
        _model = State(initialValue: SessionViewModel(kind: kind, scope: scope))
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            topBar
            switch model.phase {
            case .loading:
                ProgressView("Opening session…")
                    .frame(maxHeight: .infinity)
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
                        intervals: model.intervals, reveal: { Task { await model.reveal() } },
                        useTyping: model.useTyping, grade: { rating in Task { await model.commit(selfRating: rating) } }
                    )
                    .id(item.id)
                    .disabled(model.isBusy)
                }
            case let .back(item, verdict):
                CardBackView(item: item, settings: model.settings, review: .init(
                    status: model.status, pinyin: model.pinyin, meaning: model.meaning, verdict: verdict, intervals: model.intervals,
                    rating: $model.rating, flagged: model.flagged, overrideMeaning: model.overrideMeaning,
                    flag: { Task { await model.flag() } }, commit: { Task { await model.commit() } }
                ))
                .disabled(model.isBusy)
            case .complete:
                endScreen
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
            }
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

    private var cardKey: CardKey? {
        switch model.phase {
        case let .front(item), let .flipped(item), let .back(item, _):
            CardKey(item: item.id, reviewed: model.progress?.reviewed ?? 0)
        default:
            nil
        }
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
        case .complete: { dismiss() }
        case .failed: { Task { await model.load() } }
        }
    }

    private var keyboardGrade: ((Rating) -> Void)? {
        guard model.typesAnswers, case .back = model.phase else { return nil }
        return { rating in
            if !model.isBusy { model.rating = rating }
        }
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
        HStack(spacing: Theme.Space.md) {
            Button { dismiss() } label: {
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
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(ground == Theme.surface ? Theme.line : Theme.surface)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("session-progress-track")
                    Capsule()
                        .fill(Theme.accentFill)
                        .frame(width: geometry.size.width * fraction)
                        .accessibilityElement(children: .ignore)
                        .accessibilityIdentifier("session-progress-fill")
                }
            }
            .frame(height: 6)

            Text("\(done) of \(total)")
                .font(Theme.caption.weight(.medium))
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
                .accessibilityValue("\(percent) complete")
                .accessibilityIdentifier("session-progress")
        }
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
            PrimaryButton("Done") { dismiss() }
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
