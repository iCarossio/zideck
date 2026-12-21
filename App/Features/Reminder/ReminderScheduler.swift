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
    private static let completionKey = "reminder.lastSessionCompletion"
    private static let logger = Logger(subsystem: "tech.escape.hanzi", category: "Reminder")

    private let defaults = UserDefaults.standard
    private let center = UNUserNotificationCenter.current()
    private var refresh: Task<Void, Never>?
    private var availableIDs: Set<ItemID>?
    private(set) var isEnabled: Bool
    private(set) var minutesSinceMidnight: Int
    private(set) var authorizationDenied = false

    init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        let savedTime = defaults.object(forKey: Self.timeKey) as? Int
        minutesSinceMidnight = savedTime.flatMap { (0..<1_440).contains($0) ? $0 : nil } ?? 20 * 60
    }

    func setEnabled(_ enabled: Bool, using environment: AppEnvironment) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        reschedule(using: environment, requestPermission: enabled)
    }

    func setTime(_ minutes: Int, using environment: AppEnvironment) {
        guard minutes != minutesSinceMidnight else { return }
        minutesSinceMidnight = minutes
        defaults.set(minutes, forKey: Self.timeKey)
        reschedule(using: environment)
    }

    func recordSessionCompletion(using environment: AppEnvironment) {
        defaults.set(environment.clock.now, forKey: Self.completionKey)
        if isEnabled { reschedule(using: environment) }
    }

    func reschedule(
        using environment: AppEnvironment, requestPermission: Bool = false, inBackground: Bool = false
    ) {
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
                try await update(using: environment, requestPermission: requestPermission)
            } catch {
                await removePending(Self.identifiers)
                Self.logger.error("Could not schedule study reminder: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func update(using environment: AppEnvironment, requestPermission: Bool) async throws {
        guard isEnabled else {
            await removePending(Self.identifiers)
            return
        }
        var status = await center.notificationSettings().authorizationStatus
        if isEnabled && requestPermission && status == .notDetermined {
            _ = try await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        authorizationDenied = status == .denied
        guard isEnabled, [.authorized, .provisional, .ephemeral].contains(status) else {
            await removePending(Self.identifiers)
            return
        }

        let dueDates = try await reviewDueDates(using: environment)
        guard isEnabled else {
            await removePending(Self.identifiers)
            return
        }
        let now = environment.clock.now
        let calendar = Calendar.current
        let planner = ReminderPlanner(now: now, calendar: calendar)
        let hour = minutesSinceMidnight / 60
        let minute = minutesSinceMidnight % 60
        let lastCompletion = defaults.object(forKey: Self.completionKey) as? Date
        let studiedToday = lastCompletion.map { $0 <= now && calendar.isDate($0, inSameDayAs: now) } ?? false
        let plans = planner.plans(hour: hour, minute: minute, dueDates: dueDates,
                                  studiedToday: studiedToday, limit: Self.pendingLimit)
        guard !plans.isEmpty else {
            await removePending(Self.identifiers)
            return
        }

        // Queue up to 64 dated daily reminders. Each app launch refreshes the schedule.
        let requests = zip(Self.identifiers, plans).map { id, plan in
            let components = planner.triggerDateComponents(for: plan.date)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            return request(id: id, text: plan.text, trigger: trigger)
        }

        let pending = await center.pendingNotificationRequests()
        guard isEnabled, minutesSinceMidnight == hour * 60 + minute else { return }
        let existing = Dictionary(uniqueKeysWithValues: pending.map { ($0.identifier, $0) })
        for request in requests {
            let previous = existing[request.identifier]
            // The title is compared too, so reminders queued before a rename are replaced.
            if previous?.trigger != request.trigger || previous?.content.title != request.content.title
                || previous?.content.body != request.content.body {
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

    private func request(id: String, text: String, trigger: UNCalendarNotificationTrigger) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Zideck"
        content.body = text
        content.sound = .default
        return UNNotificationRequest(identifier: id, content: content, trigger: trigger)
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
