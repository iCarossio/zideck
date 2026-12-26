import HanziKit
import OSLog
import UIKit
import UserNotifications

@MainActor
@Observable
final class ReminderScheduler {
    private static let identifier = "daily-study-reminder"
    private static let pendingLimit = 64
    private static let identifiers = [identifier] + (1..<pendingLimit).map { "\(identifier).\($0)" }
    private static let enabledKey = "reminder.enabled"
    private static let timeKey = "reminder.minutesSinceMidnight"
    private static let badgeKey = "reminder.showsBadge"
    private static let clearedKey = "reminder.notificationsCleared"
    private static let completionKey = "reminder.lastSessionCompletion"
    private static let logger = Logger(subsystem: "tech.escape.hanzi", category: "Reminder")

    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private var refresh: Task<Void, Never>?
    private var availableIDs: Set<ItemID>?
    private(set) var isEnabled: Bool
    private(set) var minutesSinceMidnight: Int
    /// Whether the app icon shows how many cards are waiting.
    private(set) var showsBadge: Bool
    /// Whether the learner cleared the number and notifications, and no reminder was due since.
    private(set) var isCleared: Bool
    private(set) var authorizationDenied = false

    init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        showsBadge = defaults.object(forKey: Self.badgeKey) as? Bool ?? true
        isCleared = defaults.object(forKey: Self.clearedKey) != nil
        let savedTime = defaults.object(forKey: Self.timeKey) as? Int
        minutesSinceMidnight = savedTime.flatMap { (0..<1_440).contains($0) ? $0 : nil } ?? 20 * 60
    }

    func setEnabled(_ enabled: Bool, using environment: AppEnvironment) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        forgetClearing()
        reschedule(using: environment)
    }

    func setTime(_ minutes: Int, using environment: AppEnvironment) {
        guard minutes != minutesSinceMidnight else { return }
        minutesSinceMidnight = minutes
        defaults.set(minutes, forKey: Self.timeKey)
        reschedule(using: environment)
    }

    func setShowsBadge(_ shows: Bool, using environment: AppEnvironment) {
        guard shows != showsBadge else { return }
        showsBadge = shows
        defaults.set(shows, forKey: Self.badgeKey)
        if shows { forgetClearing() }
        reschedule(using: environment)
    }

    /// Takes the number off the icon and the reminders out of Notification Center until the next reminder time.
    func clearNotifications(using environment: AppEnvironment) {
        defaults.set(environment.clock.now, forKey: Self.clearedKey)
        isCleared = true
        reschedule(using: environment)
    }

    private func forgetClearing() {
        defaults.removeObject(forKey: Self.clearedKey)
        isCleared = false
    }

    /// Ends a clearing once the reminder time after it has passed.
    private func refreshClearing(now: Date) {
        guard let cleared = defaults.object(forKey: Self.clearedKey) as? Date else { return }
        let time = DateComponents(hour: minutesSinceMidnight / 60, minute: minutesSinceMidnight % 60)
        let next = Calendar.current.nextDate(after: cleared, matching: time, matchingPolicy: .nextTime)
        if now < cleared || next.map({ now >= $0 }) ?? true { forgetClearing() }
    }

    func recordSessionCompletion(using environment: AppEnvironment) {
        defaults.set(environment.clock.now, forKey: Self.completionKey)
        if isEnabled { reschedule(using: environment) }
    }

    func reschedule(using environment: AppEnvironment, inBackground: Bool = false) {
        // Serialize updates so a previous add cannot overwrite a newer time or turn-off.
        let previous = refresh
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        func finishBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        if inBackground && isEnabled {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: Self.identifier) {
                finishBackgroundTask()
            }
        }
        refresh = Task {
            defer { finishBackgroundTask() }
            await previous?.value
            do {
                try await update(using: environment, asksPermission: !inBackground)
            } catch {
                await removePending(Self.identifiers)
                Self.logger.error("Could not schedule study reminder: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func update(using environment: AppEnvironment, asksPermission: Bool) async throws {
        guard isEnabled else {
            await clear()
            return
        }
        var settings = await center.notificationSettings()
        // iOS prompts only while the learner has not decided. Reminders allowed before the app had a badge
        // gain it from a second request, without a prompt.
        let undecided = settings.authorizationStatus == .notDetermined
        let lacksBadge = settings.authorizationStatus == .authorized && settings.badgeSetting == .notSupported
        if asksPermission, undecided || lacksBadge {
            _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
            settings = await center.notificationSettings()
        }
        authorizationDenied = settings.authorizationStatus == .denied
        guard isEnabled, [.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) else {
            await clear()
            return
        }

        let dueDates = try await reviewDueDates(using: environment)
        let new = try await newCards(using: environment)
        guard isEnabled else {
            await clear()
            return
        }
        let now = environment.clock.now
        refreshClearing(now: now)
        if isCleared { await removeDelivered() }
        // The same count as Today's Study buttons. It stays on the icon until those cards are studied
        // or the learner clears it.
        await setBadge(showsBadge && !isCleared ? dueDates.count { $0 <= now } + new.today : 0)
        let calendar = Calendar.current
        let planner = ReminderPlanner(now: now, calendar: calendar)
        let hour = minutesSinceMidnight / 60
        let minute = minutesSinceMidnight % 60
        let lastCompletion = defaults.object(forKey: Self.completionKey) as? Date
        let studiedToday = lastCompletion.map { $0 <= now && calendar.isDate($0, inSameDayAs: now) } ?? false
        let plans = planner.plans(hour: hour, minute: minute, dueDates: dueDates,
                                  newToday: new.today, newPerDay: new.perDay,
                                  studiedToday: studiedToday, limit: Self.pendingLimit)
        guard !plans.isEmpty else {
            await removePending(Self.identifiers)
            return
        }

        // Queue up to 64 dated daily reminders. Each app launch refreshes the schedule.
        let requests = zip(Self.identifiers, plans).map { id, plan in
            let components = planner.triggerDateComponents(for: plan.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            return request(id: id, plan: plan, trigger: trigger)
        }

        let pending = await center.pendingNotificationRequests()
        guard isEnabled, minutesSinceMidnight == hour * 60 + minute else { return }
        let existing = Dictionary(uniqueKeysWithValues: pending.map { ($0.identifier, $0) })
        for request in requests {
            let previous = existing[request.identifier]
            // The title and badge are compared too, so reminders queued by older builds are replaced.
            if previous?.trigger != request.trigger || previous?.content.title != request.content.title
                || previous?.content.body != request.content.body
                || previous?.content.badge != request.content.badge {
                try await center.add(request)
            }
        }
        let unused = Set(Self.identifiers).subtracting(requests.map(\.identifier))
        await removePending(pending.map(\.identifier).filter(unused.contains))
    }

    private func reviewDueDates(using environment: AppEnvironment) async throws -> [Date] {
        let characters = try await environment.progress.states(kind: .character)
        let words = try await environment.progress.states(kind: .word)
        let scheduled = (characters + words).filter { $0.status != .new }
        guard !scheduled.isEmpty else { return [] }
        if availableIDs == nil {
            let content = environment.content
            availableIDs = Set((content.characters(range: 1...Int.max) + content.words(range: 1...Int.max)).map(\.id))
        }
        guard let availableIDs else { return [] }
        return scheduled.compactMap { availableIDs.contains($0.item) ? $0.due : nil }
    }

    /// New cards left to study today, and those every later day brings.
    private func newCards(using environment: AppEnvironment) async throws -> (today: Int, perDay: Int) {
        let settings = try await environment.progress.loadSettings()
        var today = 0
        var perDay = 0
        for kind in ItemKind.allCases {
            let deck = try await environment.session.summary(kind: kind)
            today += deck.newAvailable
            perDay += min(settings.newCardsPerDay(kind), deck.total - deck.learned - deck.inProgress)
        }
        return (today, perDay)
    }

    private func request(
        id: String, plan: ReminderPlanner.Plan, trigger: UNCalendarNotificationTrigger
    ) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Zideck"
        content.body = plan.text
        if showsBadge { content.badge = plan.count as NSNumber }
        content.sound = .default
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
    }

    /// Cancels the queued reminders and takes the badge off the icon.
    private func clear() async {
        await removePending(Self.identifiers)
        await setBadge(0)
    }

    /// A badge that iOS refuses must not cancel the reminders, so its error is ignored.
    private func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    /// Awaited off the main actor for the same reason as `removePending`.
    private func removeDelivered() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
                continuation.resume()
            }
        }
    }

    private func removePending(_ identifiers: [String]) async {
        guard !identifiers.isEmpty else { return }
        // The notification service can block during removal. Await it off the main actor
        // so the next refresh still waits for the current one to finish.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: identifiers)
                continuation.resume()
            }
        }
    }
}
