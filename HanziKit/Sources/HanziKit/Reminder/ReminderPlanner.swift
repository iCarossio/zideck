import Foundation

public struct ReminderPlanner {
    public struct Plan: Equatable {
        public let date: Date
        public let text: String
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
        return makePlan(date: date, dueCount: dueCount)
    }

    public func triggerDateComponents(for date: Date) -> DateComponents {
        calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    public func plans(hour: Int, minute: Int, dueDates: [Date], studiedToday: Bool, limit: Int) -> [Plan] {
        guard limit > 0, let firstDue = dueDates.min(),
              var date = nextDate(hour: hour, minute: minute, studiedToday: studiedToday) else { return [] }

        if firstDue > date {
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
            plans.append(makePlan(date: date, dueCount: dueDates.count - upcoming.count))
            guard let day = calendar.dateInterval(of: .day, for: date),
                  let following = time(hour: hour, minute: minute, on: day.end), following > date else { break }
            date = following
        }
        return plans
    }

    private func makePlan(date: Date, dueCount: Int) -> Plan {
        let text = dueCount == 1 ? "1 card is waiting" : "\(dueCount.formatted()) cards are waiting"
        return Plan(date: date, text: text)
    }

    private func time(hour: Int, minute: Int, on day: Date) -> Date? {
        calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                      matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }
}
