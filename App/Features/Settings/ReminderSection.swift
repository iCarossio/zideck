import SwiftUI

struct ReminderSection: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(ReminderScheduler.self) private var reminder

    var body: some View {
        Section {
            Toggle("Daily reminder", isOn: Binding(
                get: { reminder.isEnabled },
                set: { reminder.setEnabled($0, using: environment) }
            ))
            .frame(minHeight: Theme.Size.touchTarget)
            .accessibilityIdentifier("settings-daily-reminder")
            .settingsRow()
            if reminder.isEnabled && !reminder.authorizationDenied {
                LabeledContent("Reminder time") {
                    DatePicker("Reminder time", selection: time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .scaleEffect(1.25, anchor: .trailing)
                        .padding(.leading, Theme.Space.xl)
                        .environment(\.timeZone, .gmt)
                        .accessibilityIdentifier("settings-reminder-time")
                }
                .frame(minHeight: Theme.Size.touchTarget)
                .settingsRow()
                Toggle("Number on app icon", isOn: Binding(
                    get: { reminder.showsBadge },
                    set: { reminder.setShowsBadge($0, using: environment) }
                ))
                .frame(minHeight: Theme.Size.touchTarget)
                .accessibilityIdentifier("settings-icon-badge")
                .settingsRow()
                Button("Clear notifications now") { reminder.clearNotifications(using: environment) }
                    .frame(maxWidth: .infinity, minHeight: Theme.Size.touchTarget, alignment: .leading)
                    .disabled(reminder.isCleared)
                    .accessibilityIdentifier("settings-clear-notifications")
                    .settingsRow()
            }
        } header: {
            SettingsHeader("Reminders")
        } footer: {
            if reminder.isEnabled && reminder.authorizationDenied {
                Text("To allow reminders, open iOS Settings, then go to Apps, Zideck, Notifications.")
                    .foregroundStyle(Theme.secondaryText)
            } else if reminder.isEnabled && reminder.isCleared {
                Text("Cleared until your next reminder.")
                    .foregroundStyle(Theme.secondaryText)
            } else if reminder.isEnabled && reminder.showsBadge {
                Text("The red number counts the cards waiting. It goes away once you have studied them all, or when you clear it.")
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // The picker edits a wall-clock time without tying it to a day or daylight-saving change.
    private var time: Binding<Date> {
        Binding(
            get: { Date(timeIntervalSinceReferenceDate: TimeInterval(reminder.minutesSinceMidnight * 60)) },
            set: { date in
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = .gmt
                let parts = calendar.dateComponents([.hour, .minute], from: date)
                if let hour = parts.hour, let minute = parts.minute {
                    reminder.setTime(hour * 60 + minute, using: environment)
                }
            }
        )
    }
}
