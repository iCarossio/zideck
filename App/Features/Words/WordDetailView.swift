import HanziKit
import SwiftUI

struct WordDetailView: View {
    let item: Item
    let state: CardState?
    let missing: [String]

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var queued = false
    @State private var flagged = false
    @State private var saving = false
    @State private var error: String?

    private var locked: Bool { !missing.isEmpty }

    private var status: CardStatus { state?.status ?? .new }

    var body: some View {
        VStack(spacing: 0) {
            header
            metadata
            Divider()
            CardBackView(item: item, showsParts: true)
            actions
        }
        // The whole page hosts word details, so a tap anywhere outside the panel closes it.
        .wordDetailsHost()
        .background(Theme.background.ignoresSafeArea())
        .foregroundStyle(Theme.primaryText)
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
            Text("Word details")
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
        let dot = StatusDot(status: status)
        return VStack(alignment: .leading, spacing: Theme.Space.xs) {
            HStack(spacing: Theme.Space.md) {
                Text("Rank \(item.rank.formatted())")
                HStack(spacing: Theme.Space.xs + Theme.Space.ruby) {
                    if locked {
                        Label("Locked", systemImage: "lock.fill")
                    } else {
                        dot.accessibilityHidden(true)
                        Text(dot.title)
                    }
                }
            }
            if locked {
                Text("Study these characters to unlock: \(missing.joined(separator: "、"))")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("word-missing-characters")
            }
            Text("Next review: \(nextReview)")
                .accessibilityIdentifier("word-next-review")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.caption)
        .foregroundStyle(Theme.secondaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Space.xl)
        .padding(.bottom, Theme.Space.md)
    }

    private var nextReview: String {
        guard let state, state.status != .new else { return "Not scheduled" }
        let now = environment.clock.now
        guard state.due > now else { return "Due now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: state.due, relativeTo: now)
    }

    private var actions: some View {
        VStack(spacing: Theme.Space.xs) {
            Divider()
            Group {
                if locked {
                    Button {} label: {
                        Text("I already know this")
                            .font(Theme.button)
                            .foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(Theme.Space.sm)
                            .frame(maxWidth: .infinity, minHeight: Theme.Size.button)
                            .background(Theme.surface, in: .rect(cornerRadius: Theme.Radius.button))
                    }
                    .buttonStyle(.plain)
                    .disabled(true)
                } else if status == .new {
                    PrimaryButton(queued ? "First quiz queued" : "I already know this") {
                        Task { await markKnown() }
                    }
                    .disabled(queued || saving)
                }
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.sm)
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

    private func markKnown() async {
        guard !locked, !saving, !queued else { return }
        saving = true
        defer { saving = false }
        do {
            try await environment.session.markKnown(item: item)
            queued = true
        } catch {
            self.error = "Try adding this word to study again."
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
            self.error = "Try flagging this word again."
        }
    }
}
