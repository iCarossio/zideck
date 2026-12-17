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
    let start: (ItemKind) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                header
                if let snapshot = model.snapshot {
                    characterSession(snapshot)
                    if snapshot.startKind == nil {
                        done(nextDue: snapshot.nextDue)
                    }
                    progress(snapshot)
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

    private func characterSession(_ snapshot: TodayViewModel.Snapshot) -> some View {
        VStack(spacing: Theme.Space.xl) {
            HStack(alignment: .top, spacing: Theme.Space.md) {
                metric(snapshot.characters.due, "reviews due", id: "today-characters-due")
                metric(snapshot.characters.newAvailable, "new characters", id: "today-characters-new")
                metric(snapshot.streak, "day streak", id: "today-streak")
            }
            if snapshot.canStart(.character) {
                PrimaryButton("Start session") { start(.character) }
                    .accessibilityIdentifier("today-start-characters")
                if let batch = snapshot.characters.characterBatch {
                    Text("Batch \(batch.number), ranks \(batch.ranks.lowerBound) to \(batch.ranks.upperBound)")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(Theme.Space.xl)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card)
                .strokeBorder(Theme.line)
        }
    }

    private func progress(_ snapshot: TodayViewModel.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Progress")
                .font(Theme.body.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            progressRow("Characters", deck: snapshot.characters, id: "today-characters-learned")
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                progressRow("Words", deck: snapshot.words, id: "today-words-learned")
                VStack(alignment: .leading, spacing: Theme.Space.lg) {
                    HStack(alignment: .top, spacing: Theme.Space.md) {
                        metric(snapshot.words.due, "reviews due", id: "today-words-due")
                        metric(snapshot.words.newAvailable, "new words", id: "today-words-new")
                    }
                    if snapshot.words.isLocked {
                        Label("Locked until you learn more characters", systemImage: "lock")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondaryText)
                    } else if snapshot.canStart(.word) {
                        PrimaryButton("Start word session") { start(.word) }
                            .accessibilityIdentifier("today-start-words")
                    }
                }
                .padding(Theme.Space.lg)
                .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.button))
            }
        }
    }

    private func progressRow(_ title: String, deck: SessionEngine.Summary, id: String) -> some View {
        let name = Text(title).fontWeight(.semibold)
        let count = Text("\(deck.learned) learned · \(deck.inProgress) in progress")
            .foregroundStyle(Theme.secondaryText)
            .accessibilityIdentifier(id)
        let fraction = deck.total > 0 ? Double(deck.learned) / Double(deck.total) : 0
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
                Capsule().fill(Theme.surface)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Theme.accent)
                            .frame(width: geometry.size.width * fraction)
                    }
            }
            .frame(height: Theme.Space.sm)
            .accessibilityHidden(true)
        }
    }

    private func metric(_ value: Int, _ label: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.ruby) {
            Text(value, format: .number)
                .font(.title.bold())
                .monospacedDigit()
                .accessibilityLabel(label)
                .accessibilityValue(value.formatted())
                .accessibilityIdentifier(id)
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func done(nextDue: Date?) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Label("Done for today", systemImage: "checkmark.circle")
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
            if let nextDue {
                Text("Next review: \(nextDue.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()))")
                    .accessibilityIdentifier("today-next-review")
            } else {
                Text("No reviews scheduled")
            }
        }
        .font(Theme.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Space.lg)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.button))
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
