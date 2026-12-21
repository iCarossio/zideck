import HanziKit
import SwiftUI

struct CharacterDetailView: View {
    let item: Item
    let state: CardState?

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var queued = false
    @State private var flagged = false
    @State private var saving = false
    @State private var error: String?

    private var status: CardStatus { state?.status ?? .new }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            CardBackView(item: item, showsParts: true) {
                metadata
            }
            actions
        }
        // The whole page hosts word details, so a tap anywhere outside the panel closes it.
        .wordDetailsHost()
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.primaryText)
        .task { await loadActionState() }
        .alert("Couldn’t save this change", isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var header: some View {
        HStack {
            Text("Character details")
                .font(Theme.gloss)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Theme.Space.sm)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(Theme.verdictIcon)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: Theme.Size.touchTarget, height: Theme.Size.touchTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close details")
        }
        .padding(.horizontal, Theme.Space.xl)
        .padding(.top, Theme.Space.sm)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text("Rank \(item.rank.formatted())")
            LearningStatus(state: state, now: environment.clock.now)
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actions: some View {
        VStack(spacing: Theme.Space.xs) {
            Divider()
            if status == .new {
                Group {
                    if queued {
                        queuedStatus
                    } else {
                        PrimaryButton("I already know this") {
                            Task { await markKnown() }
                        }
                        .disabled(saving)
                    }
                }
                .padding(.horizontal, Theme.Space.xl)
                .padding(.top, Theme.Space.sm)
            }
            Button {
                Task { await flag() }
            } label: {
                Text(flagged ? "Flagged" : "Flag this card")
                    .font(Theme.detail.weight(.medium))
                    .foregroundStyle(flagged ? Theme.secondaryText : Theme.accent)
                    .frame(minHeight: Theme.Size.touchTarget)
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(flagged || saving)
        }
        .padding(.bottom, Theme.Space.sm)
    }

    /// Confirms the queued quiz as readable status text in place of the spent action.
    private var queuedStatus: some View {
        Label {
            Text("First quiz queued")
                .foregroundStyle(Theme.primaryText)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Theme.accent)
        }
        .font(Theme.button)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Theme.Space.lg)
        .padding(.vertical, Theme.Space.sm)
        .frame(maxWidth: .infinity, minHeight: Theme.Size.button)
        .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.button))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("First quiz queued")
        .accessibilityIdentifier("detail-quiz-queued")
    }

    /// Restores a quiz queued or a flag saved in an earlier visit, so neither action repeats.
    private func loadActionState() async {
        let isQueued = status == .new ? (try? await environment.session.isKnownQueued(item.id)) ?? false : false
        let isFlagged = (try? await environment.progress.isFlagged(item.id)) ?? false
        queued = queued || isQueued
        flagged = flagged || isFlagged
    }

    private func markKnown() async {
        guard !saving, !queued else { return }
        saving = true
        defer { saving = false }
        do {
            try await environment.session.markKnown(item: item)
            queued = true
        } catch {
            self.error = "Try adding this character to study again."
        }
    }

    private func flag() async {
        guard !saving, !flagged else { return }
        saving = true
        defer { saving = false }
        do {
            try await environment.progress.flag(item.id, reason: "User flagged this card")
            flagged = true
        } catch {
            self.error = "Try flagging this character again."
        }
    }
}
