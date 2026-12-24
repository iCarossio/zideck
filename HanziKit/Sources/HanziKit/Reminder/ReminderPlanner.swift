import Foundation

public struct ReminderPlanner {
    public struct Plan: Equatable {
        public let date: Date
        /// Cards waiting at `date`: the reminder's text and the app icon badge.
        public let count: Int

        public var text: String {
            count == 1 ? "1 card is waiting" : "\(count.formatted()) cards are waiting"
        }
    }

    private let now: Date
    private let calendar: Calendar

    public init(now: Date, calendar: Calendar = .autoupdatingCurrent) {
        self.now = now
        self.calendar = calendar
    }

    public func nextDate(hour: Int, minute: Int, studiedToday: Bool) -> Date? {
        guard (0..<24).contains(hour), (0..<60).contains(minute),
              let day = calendar.dateInterval(of: .day, for: now) else { return nil }
        if !studiedToday, let today = time(hour: hour, minute: minute, on: day.start),
           calendar.isDate(today, inSameDayAs: now), today > now {
            return today
        }
        return time(hour: hour, minute: minute, on: day.end)
    }

    public func plan(hour: Int, minute: Int, dueCount: Int, studiedToday: Bool) -> Plan? {
        guard dueCount > 0, let date = nextDate(hour: hour, minute: minute, studiedToday: studiedToday) else {
            return nil
        }
        return Plan(date: date, count: dueCount)
    }

    public func triggerDateComponents(for date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    /// One reminder per day with cards waiting, for up to `limit` days. New cards wait every day until they are
    /// studied: `newToday` are left today, and each later day brings `newPerDay`.
    public func plans(
        hour: Int, minute: Int, dueDates: [Date], newToday: Int = 0, newPerDay: Int = 0,
        studiedToday: Bool, limit: Int
    ) -> [Plan] {
        let bringsNewCards = newToday > 0 || newPerDay > 0
        guard limit > 0, bringsNewCards || !dueDates.isEmpty,
              var date = nextDate(hour: hour, minute: minute, studiedToday: studiedToday) else { return [] }

        if !bringsNewCards, let firstDue = dueDates.min(), firstDue > date {
            guard let day = calendar.dateInterval(of: .day, for: firstDue),
                  let sameDay = time(hour: hour, minute: minute, on: day.start),
                  let eligible = sameDay >= firstDue ? sameDay : time(hour: hour, minute: minute, on: day.end)
            else { return [] }
            date = eligible
        }

        var upcoming = dueDates.sorted()[...]
        var plans: [Plan] = []
        for _ in 0..<limit {
            while let due = upcoming.first, due <= date {
                upcoming.removeFirst()
            }
            let new = calendar.isDate(date, inSameDayAs: now) ? newToday : newPerDay
            let count = dueDates.count - upcoming.count + new
            if count > 0 { plans.append(Plan(date: date, count: count)) }
            guard let day = calendar.dateInterval(of: .day, for: date),
                  let following = time(hour: hour, minute: minute, on: day.end), following > date else { break }
            date = following
        }
        return plans
    }

    private func time(hour: Int, minute: Int, on day: Date) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                      matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }
}
