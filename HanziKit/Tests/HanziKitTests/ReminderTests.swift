import Foundation
import UserNotifications
import XCTest
@testable import HanziKit

@MainActor
final class ReminderTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    func testCountsReviewsDueAtTheReminderAcrossBothDecks() async throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "content_fixture", withExtension: "sqlite", subdirectory: "Fixtures"
        ))
        let content = try ContentStore(path: url.path)
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 18))
        let progress = try ProgressStore(clock: clock, calendar: calendar)
        let session = SessionEngine(content: content, progress: progress, clock: clock)
        let planner = ReminderPlanner(now: clock.now, calendar: calendar)
        let reminderTime = try XCTUnwrap(planner.nextDate(hour: 20, minute: 0, studiedToday: false))

        let character = try XCTUnwrap(content.characters(range: 1...1).first)
        let word = try XCTUnwrap(content.words(range: 1...10).first)
        let otherCharacter = try XCTUnwrap(content.characters(range: 2...2).first)
        try await progress.save(state: CardState(item: character.id, status: .review, due: clock.now))
        try await progress.save(state: CardState(item: word.id, status: .review, due: reminderTime))
        try await progress.save(state: CardState(item: otherCharacter.id, status: .review,
                                                 due: reminderTime.addingTimeInterval(60)))

        let characters = try await session.summary(kind: .character, at: reminderTime)
        let words = try await session.summary(kind: .word, at: reminderTime)
        let plan = planner.plan(hour: 20, minute: 0, dueCount: characters.due + words.due, studiedToday: false)
        XCTAssertEqual(plan?.date, try date(month: 12, day: 15, hour: 20))
        XCTAssertEqual(plan?.text, "2 cards are waiting")

        let plans = planner.plans(hour: 20, minute: 0, dueDates: try await dueDates(in: progress),
                                  studiedToday: false, limit: 2)
        XCTAssertEqual(plans.map(\.date), [reminderTime, try date(month: 12, day: 16, hour: 20)])
        XCTAssertEqual(plans.map(\.text), ["2 cards are waiting", "3 cards are waiting"])
    }

    func testSchedulesConsecutiveDaysFromTheEarliestFutureReview() async throws {
        let url = try XCTUnwrap(Bundle.module.url(
            forResource: "content_fixture", withExtension: "sqlite", subdirectory: "Fixtures"
        ))
        let content = try ContentStore(path: url.path)
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 18))
        let progress = try ProgressStore(clock: clock, calendar: calendar)
        let character = try XCTUnwrap(content.characters(range: 1...1).first)
        let word = try XCTUnwrap(content.words(range: 1...10).first)
        try await progress.save(state: CardState(item: character.id, status: .review,
                                                 due: try date(month: 12, day: 16, hour: 20, minute: 1)))
        try await progress.save(state: CardState(item: word.id, status: .review,
                                                 due: try date(month: 12, day: 16, hour: 9)))

        // Compute both dates before the first delivery, with no replanning between them.
        let plans = ReminderPlanner(now: clock.now, calendar: calendar)
            .plans(hour: 20, minute: 0, dueDates: try await dueDates(in: progress), studiedToday: false, limit: 2)
        XCTAssertEqual(plans.map(\.date), [try date(month: 12, day: 16, hour: 20),
                                          try date(month: 12, day: 17, hour: 20)])
        XCTAssertEqual(plans.map(\.text), ["1 card is waiting", "2 cards are waiting"])
    }

    func testNoReminderWithoutDueCards() throws {
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 18))
        let planner = ReminderPlanner(now: clock.now, calendar: calendar)
        XCTAssertNil(planner.plan(hour: 20, minute: 0, dueCount: 0, studiedToday: false))
        XCTAssertNil(planner.plan(hour: 20, minute: 0, dueCount: -1, studiedToday: true))
        XCTAssertTrue(planner.plans(hour: 20, minute: 0, dueDates: [], studiedToday: false, limit: 2).isEmpty)
    }

    func testNewCardsAreCountedEveryDayUntilTheyAreStudied() throws {
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 18))
        let planner = ReminderPlanner(now: clock.now, calendar: calendar)
        let evenings = try (15...17).map { try date(month: 12, day: $0, hour: 20) }

        let fresh = planner.plans(hour: 20, minute: 0, dueDates: [], newToday: 5, newPerDay: 10,
                                  studiedToday: false, limit: 3)
        XCTAssertEqual(fresh.map(\.date), evenings)
        XCTAssertEqual(fresh.map(\.count), [5, 10, 10])

        // Nothing is left today, and a review joins the new cards from tomorrow on.
        let finished = planner.plans(hour: 20, minute: 0, dueDates: [try date(month: 12, day: 16, hour: 9)],
                                     newToday: 0, newPerDay: 10, studiedToday: false, limit: 3)
        XCTAssertEqual(finished.map(\.date), Array(evenings.dropFirst()))
        XCTAssertEqual(finished.map(\.text), ["11 cards are waiting", "11 cards are waiting"])
    }

    func testStudyingTodayOrReachingTheChosenTimeMovesTheReminderToTomorrow() throws {
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 19))
        let tomorrow = try date(month: 12, day: 16, hour: 20)
        let studied = ReminderPlanner(now: clock.now, calendar: calendar)
            .plan(hour: 20, minute: 0, dueCount: 1, studiedToday: true)
        XCTAssertEqual(studied?.date, tomorrow)
        XCTAssertEqual(studied?.text, "1 card is waiting")
        let plans = ReminderPlanner(now: clock.now, calendar: calendar)
            .plans(hour: 20, minute: 0, dueDates: [clock.now], studiedToday: true, limit: 2)
        XCTAssertEqual(plans.map(\.date), [tomorrow, try date(month: 12, day: 17, hour: 20)])
        XCTAssertEqual(plans.map(\.text), ["1 card is waiting", "1 card is waiting"])

        clock.advance(by: 3_600)
        let atReminderTime = ReminderPlanner(now: clock.now, calendar: calendar)
        XCTAssertEqual(atReminderTime.nextDate(hour: 20, minute: 0, studiedToday: false), tomorrow)

        clock.advance(by: 60)
        let afterReminderTime = ReminderPlanner(now: clock.now, calendar: calendar)
        XCTAssertEqual(afterReminderTime.nextDate(hour: 20, minute: 0, studiedToday: false), tomorrow)
    }

    func testMidnightAndInvalidTime() throws {
        let clock = TestClock(now: try date(month: 12, day: 31, hour: 23, minute: 59))
        let planner = ReminderPlanner(now: clock.now, calendar: calendar)
        let midnight = calendar.date(byAdding: .minute, value: 1, to: clock.now)
        XCTAssertEqual(planner.nextDate(hour: 0, minute: 0, studiedToday: false), midnight)
        XCTAssertNil(planner.nextDate(hour: 24, minute: 0, studiedToday: false))
        XCTAssertNil(planner.nextDate(hour: 20, minute: 60, studiedToday: false))
    }

    func testDatedTriggerUsesLocalDateComponentsWithoutATimeZone() throws {
        let clock = TestClock(now: try date(month: 12, day: 15, hour: 18))
        let planner = ReminderPlanner(now: clock.now, calendar: calendar)
        let reminderTime = try XCTUnwrap(planner.nextDate(hour: 20, minute: 0, studiedToday: false))
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: planner.triggerDateComponents(for: reminderTime), repeats: false
        )

        XCTAssertEqual(trigger.dateComponents, DateComponents(year: 2026, month: 12, day: 15, hour: 20, minute: 0))
    }

    func testDaylightSavingGapAndRepeatedTime() throws {
        let clock = TestClock(now: try date(month: 3, day: 29, hour: 0))
        let spring = ReminderPlanner(now: clock.now, calendar: calendar)
        XCTAssertEqual(spring.nextDate(hour: 2, minute: 30, studiedToday: false),
                       try date(month: 3, day: 29, hour: 3))
        let springPlans = spring.plans(hour: 2, minute: 30, dueDates: [clock.now], studiedToday: false, limit: 2)
        XCTAssertEqual(springPlans.map(\.date), [try date(month: 3, day: 29, hour: 3),
                                                try date(month: 3, day: 30, hour: 2, minute: 30)])

        clock.now = try date(month: 10, day: 25, hour: 0)
        let autumn = ReminderPlanner(now: clock.now, calendar: calendar)
        let first = try XCTUnwrap(autumn.nextDate(hour: 2, minute: 30, studiedToday: false))
        XCTAssertEqual(first.timeIntervalSince(clock.now), 2.5 * 3_600)
        clock.now = first.addingTimeInterval(60)
        let afterFirst = ReminderPlanner(now: clock.now, calendar: calendar)
        XCTAssertEqual(afterFirst.nextDate(hour: 2, minute: 30, studiedToday: false),
                       try date(month: 10, day: 26, hour: 2, minute: 30))
    }

    private func dueDates(in progress: ProgressStore) async throws -> [Date] {
        let characters = try await progress.states(kind: .character)
        let words = try await progress.states(kind: .word)
        return (characters + words).map(\.due)
    }

    private func date(month: Int, day: Int, hour: Int, minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day,
                                                       hour: hour, minute: minute)))
    }
}
