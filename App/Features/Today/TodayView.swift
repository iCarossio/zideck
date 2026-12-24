import HanziKit
import SwiftUI

struct TodayView: View {
    private struct Refresh: Equatable {
        let revision: Int
        let phase: ScenePhase
        let retry: Int
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    @State private var retry = 0

    let model: TodayViewModel
    let start: (ItemKind, Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                if let snapshot = model.snapshot {
                    header(streak: snapshot.streak)
                    deck(.character, snapshot: snapshot)
                    deck(.word, snapshot: snapshot)
                } else if model.loadFailed {
                    title
                    loadError
                } else {
                    title
                    ProgressView("Loading Today…")
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.md)
            .padding(.bottom, Theme.Space.xl)
        }
        .background(Theme.background)
        .foregroundStyle(Theme.primaryText)
        .task(id: Refresh(revision: environment.progressRevision, phase: scenePhase, retry: retry)) {
            guard scenePhase == .active else { return }
            while let snapshot = await model.refresh(using: environment),
                  let refresh = snapshot.refreshDate {
                do {
                    try await Task.sleep(for: .seconds(max(0, refresh.timeIntervalSince(environment.clock.now))))
                } catch {
                    return
                }
            }
        }
    }

    private var title: some View {
        Text("Today")
            .font(Theme.screenTitle)
            .tracking(-0.5)
            .accessibilityAddTraits(.isHeader)
    }

    /// Today is the only heading above the decks. The streak counts reviews across both decks,
    /// so it sits beside the title rather than in either deck.
    private func header(streak days: Int) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: Theme.Space.sm) {
                loadedTitle.fixedSize()
                Spacer(minLength: Theme.Space.sm)
                streak(days).fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                loadedTitle
                streak(days)
            }
        }
    }

    /// The title once the counts have loaded; other screens wait on its identifier.
    private var loadedTitle: some View {
        title.accessibilityIdentifier("today-study")
    }

    private func streak(_ days: Int) -> some View {
        Label {
            Text("\(days) day streak")
                .accessibilityLabel("day streak")
                .accessibilityValue(days.formatted())
                .accessibilityIdentifier("today-streak")
        } icon: {
            Image(systemName: "flame")
                .accessibilityHidden(true)
        }
        .labelStyle(.titleAndIcon)
        .font(Theme.caption.weight(.semibold))
        .foregroundStyle(StatusMark.inProgressColor)
        .padding(.horizontal, Theme.Space.md)
        .padding(.vertical, Theme.Space.xs)
        .background(StatusMark.inProgressColor.opacity(0.12), in: .capsule)
    }

    private func deck(_ kind: ItemKind, snapshot: TodayViewModel.Snapshot) -> some View {
        let deck = snapshot.summary(kind)
        let name = kind == .character ? "characters" : "words"
        let heading = Text(kind == .character ? "Characters" : "Words")
            .font(Theme.gloss)
            .accessibilityAddTraits(.isHeader)
        let idle = !snapshot.canStart(kind) && !snapshot.canStart(kind, newCards: false)
        let meta = meta(deck, name: name, idle: idle, minutes: snapshot.estimatedMinutes(kind), today: snapshot.date)
            .font(Theme.detail)
            .foregroundStyle(Theme.secondaryText)
        return VStack(alignment: .leading, spacing: Theme.Space.md) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.sm) {
                    heading.fixedSize()
                    Spacer(minLength: Theme.Space.sm)
                    meta.fixedSize()
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    heading
                    meta
                }
            }
            if deck.hasResumableWork {
                Text("Session in progress")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("today-\(name)-resume")
            }
            progress(deck, id: "today-\(name)-learned")
            actions(kind, name: name, deck: deck, snapshot: snapshot)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.lg)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(Theme.line)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today-deck-\(name)")
    }

    private func counts(_ deck: SessionEngine.Summary, name: String, minutes: Int) -> some View {
        HStack(spacing: Theme.Space.xs) {
            count(deck.due, "due", spoken: deck.due == 1 ? "review due" : "reviews due", id: "today-\(name)-due")
            separator
            count(deck.newAvailable, "new", spoken: "new", id: "today-\(name)-new")
            if minutes > 0 {
                separator
                Text("\(minutes) min")
                    .monospacedDigit()
                    .accessibilityLabel("about \(minutes) minutes")
            }
        }
    }

    private var separator: some View {
        Text("·").accessibilityHidden(true)
    }

    private func count(_ value: Int, _ label: String, spoken: String, id: String) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Text(value, format: .number)
                .monospacedDigit()
                .accessibilityLabel(spoken)
                .accessibilityValue(value.formatted())
                .accessibilityIdentifier(id)
            Text(label)
                .accessibilityHidden(true)
        }
    }

    /// The deck's counts, or for a deck with nothing to study or review, why: nothing is due today,
    /// or when its next review comes, in local calendar days. The empty state keeps the zero counts
    /// for VoiceOver.
    @ViewBuilder
    private func meta(
        _ deck: SessionEngine.Summary, name: String, idle: Bool, minutes: Int, today: Date
    ) -> some View {
        if idle {
            Text(idleStatus(deck, today: today))
                .accessibilityIdentifier("today-\(name)-next-review")
                .background {
                    counts(deck, name: name, minutes: 0)
                        .foregroundStyle(.clear)
                }
        } else {
            counts(deck, name: name, minutes: minutes)
        }
    }

    private func idleStatus(_ deck: SessionEngine.Summary, today: Date) -> String {
        guard let nextDue = deck.nextDue else { return "Nothing due today" }
        let calendar = Calendar.autoupdatingCurrent
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: nextDue)
        ).day ?? 0
        switch days {
        case ...0: return "Nothing due · next review later today"
        case 1: return "Nothing due · next review tomorrow"
        default: return "Nothing due · next review in \(days.formatted()) days"
        }
    }

    private func progress(_ deck: SessionEngine.Summary, id: String) -> some View {
        let text = "\(deck.learned.formatted()) learned · \(deck.inProgress.formatted()) learning"
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(text)
                .font(Theme.caption)
                .monospacedDigit()
                .foregroundStyle(Theme.secondaryText)
            GeometryReader { geometry in
                let widths = segmentWidths(deck, in: geometry.size.width)
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.accentFill)
                        .frame(width: widths.learned)
                    Rectangle().fill(StatusMark.inProgressColor)
                        .frame(width: widths.inProgress)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface)
                .clipShape(.capsule)
            }
            .frame(height: Theme.Space.sm)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .accessibilityValue("of \(deck.total.formatted())")
        .accessibilityIdentifier(id)
    }

    /// Bar segment widths in proportion to the deck size. Each segment with at least one card
    /// first gets a minimum as wide as the bar is tall, and the rest of the bar is shared in
    /// proportion, so a single card out of thousands stays visible next to the other segment.
    private func segmentWidths(
        _ deck: SessionEngine.Summary, in width: CGFloat
    ) -> (learned: CGFloat, inProgress: CGFloat) {
        let total = CGFloat(max(deck.total, 1))
        let minimum = min(Theme.Space.sm, max(0, width) / 2)
        let nonZero = CGFloat([deck.learned, deck.inProgress].filter { $0 > 0 }.count)
        let shared = max(0, width - nonZero * minimum)
        func segment(_ count: Int) -> CGFloat {
            count > 0 ? minimum + shared * CGFloat(count) / total : 0
        }
        return (segment(deck.learned), segment(deck.inProgress))
    }

    /// Study and Review only share one row at equal width and height. At large text sizes,
    /// where the row no longer fits, they stack at full width. Once nothing is left for today,
    /// the Study button offers another day's worth of new cards.
    private func actions(
        _ kind: ItemKind, name: String, deck: SessionEngine.Summary, snapshot: TodayViewModel.Snapshot
    ) -> some View {
        let resume = deck.hasResumableWork
        let more = snapshot.canStart(kind) ? 0 : deck.moreAvailable
        let title = more > 0 ? "Learn \(more.formatted()) more" : resume ? "Resume" : "Study"
        let noun = more == 1 ? kind.rawValue : name
        let study = CountButton(
            title, count: resume || more > 0 ? nil : deck.due + deck.newAvailable,
            accessibilityTitle: resume ? title : "\(title) \(noun)"
        ) { more > 0 ? learnMore(kind) : start(kind, true) }
            .disabled(more == 0 && !snapshot.canStart(kind))
            .accessibilityIdentifier("today-start-\(name)")
        let review = CountButton("Review", count: deck.reviewOnly, accessibilityTitle: "Review only") {
            start(kind, false)
        }
            .disabled(!snapshot.canStart(kind, newCards: false))
            .accessibilityIdentifier("today-review-only-\(name)")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Space.sm) {
                study
                review
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Theme.Space.sm) {
                study
                review
            }
        }
    }

    private func learnMore(_ kind: ItemKind) {
        Task {
            // If the store cannot be written, the session cannot start either and shows its own error.
            try? await environment.session.learnMore(kind: kind)
            start(kind, true)
        }
    }

    private var loadError: some View {
        ContentUnavailableView {
            Label("Couldn’t load Today", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Your study counts and progress could not be loaded.")
        } actions: {
            Button("Try Again") { retry += 1 }
                .frame(minHeight: Theme.Size.touchTarget)
        }
    }
}
