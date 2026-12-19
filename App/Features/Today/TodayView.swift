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
                header
                if let snapshot = model.snapshot {
                    progress(snapshot)
                    Text("Study")
                        .font(Theme.body.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("today-study")
                    studyCard(.character, snapshot: snapshot)
                    studyCard(.word, snapshot: snapshot)
                } else if model.loadFailed {
                    loadError
                } else {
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

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            if let date = model.snapshot?.date {
                Text(date, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(Theme.caption.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
            }
            Text("Today")
                .font(Theme.screenTitle)
                .tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func progress(_ snapshot: TodayViewModel.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            HStack(alignment: .center, spacing: Theme.Space.sm) {
                Text("Progress")
                    .font(Theme.body.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.sm)
                streak(snapshot.streak)
            }
            progressRow("Characters", deck: snapshot.characters, id: "today-characters-learned")
            progressRow("Words", deck: snapshot.words, id: "today-words-learned")
            StatusKey()
        }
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

    private func progressRow(_ title: String, deck: SessionEngine.Summary, id: String) -> some View {
        let name = Text(title).fontWeight(.semibold)
        let count = Text("\(deck.learned) learned · \(deck.inProgress) in progress")
            .foregroundStyle(Theme.secondaryText)
            .accessibilityIdentifier(id)
        return VStack(alignment: .leading, spacing: Theme.Space.sm) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    name.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: Theme.Space.sm)
                    count.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    name
                    count
                }
            }
            .font(Theme.detail)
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
            .accessibilityHidden(true)
        }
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

    private func studyCard(_ kind: ItemKind, snapshot: TodayViewModel.Snapshot) -> some View {
        let deck = snapshot.summary(kind)
        let isCharacters = kind == .character
        let name = isCharacters ? "characters" : "words"
        let minutes = snapshot.estimatedMinutes(kind)
        return VStack(alignment: .leading, spacing: Theme.Space.sm) {
            HStack(spacing: Theme.Space.md) {
                Text(isCharacters ? "字" : "词语")
                    .font(Theme.hanziRow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(Theme.accent)
                    .padding(Theme.Space.xs)
                    .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                    .background(Theme.accentTint, in: .rect(cornerRadius: Theme.Radius.cell))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Space.ruby) {
                    Text(isCharacters ? "Characters" : "Words")
                        .font(.headline.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(isCharacters ? "One character per card, most frequent first"
                                      : "Whole words, with an example sentence")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Theme.Space.lg) {
                    counts(deck, name: name, minutes: minutes)
                }
                .fixedSize()
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    counts(deck, name: name, minutes: minutes)
                }
            }
            .font(Theme.detail)
            status(deck, kind: kind)
            studyButton(kind, deck: deck, enabled: snapshot.canStart(kind))
                .padding(.top, Theme.Space.xs)
            reviewOnlyButton(kind, count: deck.reviewOnly, enabled: snapshot.canStart(kind, newCards: false))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.lg)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(Theme.line)
        }
    }

    @ViewBuilder
    private func counts(_ deck: SessionEngine.Summary, name: String, minutes: Int) -> some View {
        count(deck.due, deck.due == 1 ? "review due" : "reviews due", id: "today-\(name)-due")
        count(deck.newAvailable, "new", id: "today-\(name)-new")
        if minutes > 0 {
            Text("about \(minutes) min")
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private func count(_ value: Int, _ label: String, id: String) -> some View {
        HStack(spacing: Theme.Space.xs) {
            Text(value, format: .number)
                .fontWeight(.bold)
                .monospacedDigit()
                .accessibilityLabel(label)
                .accessibilityValue(value.formatted())
                .accessibilityIdentifier(id)
            Text(label)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func status(_ deck: SessionEngine.Summary, kind: ItemKind) -> some View {
        let name = kind == .character ? "characters" : "words"
        Group {
            if deck.hasResumableWork {
                Text("Session in progress")
                    .accessibilityIdentifier("today-\(name)-resume")
            } else if deck.isLocked {
                Label("Locked until you learn more characters", systemImage: "lock")
            } else if deck.due == 0 && deck.newAvailable == 0 {
                if let nextDue = deck.nextDue {
                    TimelineView(.everyMinute) { _ in
                        Text("Nothing due. Next review \(relative(nextDue)).")
                    }
                    .accessibilityIdentifier("today-\(name)-next-review")
                } else {
                    Text("Nothing due.")
                        .accessibilityIdentifier("today-\(name)-next-review")
                }
            } else if let batch = deck.characterBatch {
                Text("Batch \(batch.number), ranks \(batch.ranks.lowerBound) to \(batch.ranks.upperBound)")
            }
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.secondaryText)
    }

    private func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: environment.clock.now)
    }

    @ViewBuilder
    private func studyButton(_ kind: ItemKind, deck: SessionEngine.Summary, enabled: Bool) -> some View {
        let name = kind == .character ? "characters" : "words"
        let title = deck.hasResumableWork ? "Resume" : "Study \(name)"
        Group {
            if kind == .character {
                PrimaryButton(title) { start(kind, true) }
            } else {
                Button { start(kind, true) } label: {
                    Text(title)
                        .font(Theme.button)
                        .foregroundStyle(Theme.accent)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, Theme.Space.lg)
                        .padding(.vertical, Theme.Space.sm)
                        .frame(maxWidth: .infinity, minHeight: Theme.Size.button)
                        .background {
                            RoundedRectangle(cornerRadius: Theme.Radius.button)
                                .strokeBorder(Theme.accent, lineWidth: 1.5)
                        }
                        .contentShape(.rect)
                        .opacity(enabled ? 1 : 0.5)
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(!enabled)
        .accessibilityIdentifier("today-start-\(name)")
    }

    private func reviewOnlyButton(_ kind: ItemKind, count: Int, enabled: Bool) -> some View {
        let name = kind == .character ? "characters" : "words"
        let tint = enabled ? Theme.accent : Theme.secondaryText
        return Button { start(kind, false) } label: {
            HStack(spacing: Theme.Space.sm) {
                Text("Review only")
                    .font(Theme.button)
                    .multilineTextAlignment(.center)
                Text(count, format: .number)
                    .font(Theme.caption.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, Theme.Space.sm)
                    .background(enabled ? Theme.accentTint : Theme.surface, in: .capsule)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, Theme.Space.md)
            .padding(.vertical, Theme.Space.xs)
            .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.button)
                    .strokeBorder(enabled ? Theme.accent : Theme.line)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("Review only")
        .accessibilityValue(count.formatted())
        .accessibilityIdentifier("today-review-only-\(name)")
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
