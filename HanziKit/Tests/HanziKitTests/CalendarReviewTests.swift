import Foundation
import XCTest
@testable import HanziKit

/// Deterministic sequences for `CalendarReviews` with hand-computed literal dates.
///
/// Each sequence is a list of steps separated by "; ":
/// - `tz=<zone>` sets the study calendar's zone (default Europe/Paris).
/// - `max=<days>` sets the maximum interval.
/// - `seed <status> <yyyy-MM-dd HH:mm | -> <yyyy-MM-dd HH:mm>` sets a legacy card
///   state with its last review (or none) and due date.
/// - `log <yyyy-MM-dd HH:mm> <A|H|G|E>` adds a logged rating without scheduling.
/// - `<yyyy-MM-dd HH:mm> <A|H|G|E> =<yyyy-MM-dd | now>` grades the card and checks
///   the due local day (or pending at `now`).
/// - `ease <hundredths>` checks the ease after the previous step.
final class CalendarReviewTests: XCTestCase {
    private static let sequences: [String] = [
        // First passes at 23:59, midnight and across both 2027 Paris DST changes.
        "2027-03-27 23:59 H =2027-03-28; ease 236",
        "2027-03-27 23:59 G =2027-03-30; ease 250",
        "2027-03-27 23:59 E =2027-04-03; ease 260",
        "2027-03-28 23:59 H =2027-03-29",
        "2027-03-28 23:59 G =2027-03-31",
        "2027-03-28 23:59 E =2027-04-04",
        "2027-10-30 23:59 H =2027-10-31",
        "2027-10-30 23:59 G =2027-11-02",
        "2027-10-30 23:59 E =2027-11-06",
        "2027-10-31 23:59 H =2027-11-01",
        "2027-10-31 23:59 G =2027-11-03",
        "2027-10-31 23:59 E =2027-11-07",
        "2027-03-28 00:00 H =2027-03-29",
        "2027-03-28 03:30 G =2027-03-31",
        "2027-10-31 00:00 E =2027-11-07",
        "2027-03-10 09:00 A =now; ease 196",
        // Three misses then a pass on day zero change ease once.
        "2027-04-01 10:00 A =now; 2027-04-01 10:01 A =now; 2027-04-01 10:02 A =now; "
            + "2027-04-01 10:05 G =2027-04-04; ease 196; 2027-04-04 09:00 G =2027-04-10",
        // The same four grades committed at one instant, as under a fixed clock.
        "2027-04-01 10:00 A =now; 2027-04-01 10:00 A =now; 2027-04-01 10:00 A =now; "
            + "2027-04-01 10:00 G =2027-04-04; ease 196",
        // A clock set back between two grades: log order, not timestamps, decides the first rating.
        "2027-04-01 10:00 A =now; 2027-04-01 09:00 E =2027-04-08; ease 196; 2027-04-08 10:00 G =2027-04-22; ease 196",
        // Growth.
        "2027-04-01 10:00 G =2027-04-04; 2027-04-04 09:00 G =2027-04-12; 2027-04-12 08:00 G =2027-05-02; "
            + "2027-05-02 20:00 G =2027-06-21; ease 250",
        "2027-04-01 10:00 E =2027-04-08; 2027-04-08 10:00 E =2027-05-01; 2027-05-01 10:00 E =2027-07-16; ease 280",
        // Hard growth down to the 1.3 ease floor, then a miss at the floor.
        "2027-04-01 10:00 H =2027-04-02; 2027-04-02 10:00 H =2027-04-04; 2027-04-04 10:00 H =2027-04-07; "
            + "2027-04-07 10:00 H =2027-04-11; 2027-04-11 10:00 H =2027-04-16; ease 180; "
            + "2027-04-16 10:00 H =2027-04-22; 2027-04-22 10:00 H =2027-04-30; 2027-04-30 10:00 H =2027-05-10; "
            + "2027-05-10 10:00 H =2027-05-22; ease 130; 2027-05-22 10:00 G =2027-06-07; ease 130; "
            + "2027-06-07 10:00 A =now; ease 130; 2027-06-07 10:05 G =2027-06-10",
        // Lapses.
        "2027-04-01 10:00 G =2027-04-04; 2027-04-04 10:00 G =2027-04-12; 2027-04-12 09:00 A =now; "
            + "2027-04-12 09:05 G =2027-04-15; 2027-04-15 09:00 G =2027-04-21; ease 196",
        "2027-04-01 10:00 A =now; 2027-04-01 10:05 G =2027-04-04; 2027-04-04 10:00 A =now; "
            + "2027-04-04 10:05 G =2027-04-07; 2027-04-07 10:00 A =now; ease 130; "
            + "2027-04-07 10:05 E =2027-04-14; 2027-04-14 10:00 E =2027-04-28; ease 140",
        "2027-04-01 10:00 E =2027-04-08; 2027-04-08 10:00 A =now; 2027-04-09 10:00 H =2027-04-10; "
            + "2027-04-10 10:00 G =2027-04-13; ease 192",
        "2027-04-01 10:00 A =now; 2027-04-15 10:00 E =2027-04-22; ease 206",
        // Late and early reviews use the scheduled interval.
        "2027-04-01 10:00 G =2027-04-04; 2027-04-20 10:00 G =2027-04-28",
        "2027-04-01 10:00 G =2027-04-04; 2027-04-30 10:00 E =2027-05-10; ease 260",
        "2027-04-01 10:00 G =2027-04-04; 2027-04-02 10:00 G =2027-04-10",
        // Midnight and DST growth.
        "2027-04-01 23:59 G =2027-04-04; 2027-04-04 00:00 G =2027-04-12",
        "2027-03-27 23:59 G =2027-03-30; 2027-03-30 07:00 G =2027-04-07",
        "2027-03-25 10:00 G =2027-03-28; 2027-03-28 23:59 G =2027-04-05",
        "2027-10-30 23:59 H =2027-10-31; 2027-10-31 23:59 H =2027-11-02",
        "2027-10-28 10:00 G =2027-10-31; 2027-10-31 23:59 G =2027-11-08",
        "2027-10-28 10:00 E =2027-11-04",
        "2027-12-29 22:00 G =2028-01-01; 2028-01-01 10:00 E =2028-01-11",
        "2028-02-26 10:00 G =2028-02-29; 2028-02-29 10:00 G =2028-03-08",
        // Mixed ratings.
        "2027-04-01 10:00 G =2027-04-04; 2027-04-04 10:00 H =2027-04-08; 2027-04-08 10:00 E =2027-04-20; "
            + "2027-04-20 10:00 G =2027-05-20; ease 246",
        // Interrupted sessions: a miss saved yesterday, a miss logged without its state,
        // and a miss and pass later on the same day.
        "2027-04-01 10:00 A =now; 2027-04-02 09:00 G =2027-04-05; ease 196; 2027-04-05 09:00 G =2027-04-11",
        "seed review 2027-03-20 10:00 2027-03-30 10:00; log 2027-03-30 09:00 A; "
            + "2027-03-30 09:10 G =2027-04-02; ease 196",
        "2027-04-01 10:00 G =2027-04-04; 2027-04-04 08:00 A =now; 2027-04-04 21:00 E =2027-04-11; ease 196",
        // Legacy history and states.
        "log 2027-03-01 10:00 A; log 2027-03-01 10:01 G; log 2027-03-01 10:11 G; "
            + "seed review 2027-03-01 10:11 2027-03-04 10:11; 2027-03-04 09:00 G =2027-03-10; ease 196",
        "seed review 2027-02-01 10:00 2027-02-15 10:00; 2027-02-15 10:00 G =2027-03-22; ease 250",
        "log 2027-03-10 10:00 A; seed lapsed 2027-03-10 10:00 2027-03-10 10:01; "
            + "2027-03-10 10:01 G =2027-03-13; ease 196",
        "log 2027-03-10 10:00 G; seed learning 2027-03-10 10:00 2027-03-10 10:10; "
            + "2027-03-10 10:10 G =2027-03-13; ease 250",
        "seed review - 2027-03-20 00:00; 2027-03-25 10:00 G =2027-03-28",
        "seed review 2027-03-20 10:00 2027-03-10 10:00; 2027-03-25 10:00 G =2027-03-28",
        "log 2027-01-05 10:00 E; log 2027-01-05 10:01 A; log 2027-01-12 10:00 E; "
            + "seed learned 2027-01-12 10:00 2027-02-11 10:00; 2027-02-20 10:00 G =2027-05-12; ease 270",
        // Maximum interval.
        "max=30; 2027-04-01 10:00 G =2027-04-04; 2027-04-04 10:00 G =2027-04-12; "
            + "2027-04-12 10:00 G =2027-05-02; 2027-05-02 10:00 G =2027-06-01",
        "max=2; 2027-04-01 10:00 E =2027-04-03",
        "max=100; seed review 2027-01-01 10:00 2028-02-05 10:00; 2028-02-05 10:00 G =2028-05-15",
        // Other study calendars.
        "tz=Asia/Shanghai; 2027-03-28 23:59 G =2027-03-31",
        "tz=America/New_York; 2027-03-13 23:59 H =2027-03-14; 2027-03-14 23:59 H =2027-03-16",
        "tz=America/New_York; 2027-11-06 23:30 G =2027-11-09",
        "tz=Pacific/Kiritimati; 2027-03-28 00:30 E =2027-04-04",
        "tz=Pacific/Pago_Pago; 2027-12-31 23:59 G =2028-01-03",
        // Santiago skips midnight on 5 September 2027: that day still counts as one.
        "tz=America/Santiago; 2027-09-05 01:00 H =2027-09-06; 2027-09-06 00:00 H =2027-09-08",
        "tz=America/Santiago; 2027-09-04 10:00 H =2027-09-05; 2027-09-05 12:00 H =2027-09-07",
    ]

    func testSequencesMatchLiteralLocalDates() throws {
        var datesChecked = 0
        for sequence in Self.sequences {
            datesChecked += try run(sequence)
        }
        print("CalendarReviewTests: \(Self.sequences.count) sequences, \(datesChecked) literal dates")
        XCTAssertGreaterThanOrEqual(Self.sequences.count, 50)
        XCTAssertGreaterThanOrEqual(datesChecked, 50)
    }

    // MARK: - Driver

    /// Runs one sequence and returns the number of literal dates it checked.
    private func run(_ sequence: String) throws -> Int {
        var calendar = Self.calendar("Europe/Paris")
        var maximum = FSRS.maximumIntervalDays
        var state: CardState?
        var history: [CalendarReviews.PastRating] = []
        var lastEase: Int?
        var checked = 0
        let item = ItemID(kind: .word, key: "时间")

        for step in sequence.components(separatedBy: "; ") {
            let parts = step.split(separator: " ").map(String.init)
            let context = "\(sequence) at \(step)"
            if step.hasPrefix("tz=") {
                calendar = Self.calendar(String(step.dropFirst(3)))
            } else if step.hasPrefix("max=") {
                maximum = try XCTUnwrap(Int(step.dropFirst(4)), context)
            } else if parts[0] == "seed" {
                let status = try XCTUnwrap(CardStatus(rawValue: parts[1]), context)
                let lastReview = parts[2] == "-" ? nil : try Self.date("\(parts[2]) \(parts[3])", calendar)
                let dueIndex = parts[2] == "-" ? 3 : 4
                let due = try Self.date("\(parts[dueIndex]) \(parts[dueIndex + 1])", calendar)
                state = CardState(item: item, status: status, due: due, lastReview: lastReview)
            } else if parts[0] == "log" {
                let at = try Self.date("\(parts[1]) \(parts[2])", calendar)
                history.append(.init(reviewedAt: at, rating: try Self.rating(parts[3], context)))
            } else if parts[0] == "ease" {
                XCTAssertEqual(lastEase, Int(parts[1]), context)
            } else {
                let now = try Self.date("\(parts[0]) \(parts[1])", calendar)
                let rating = try Self.rating(parts[2], context)
                let scheduler = CalendarReviews(calendar: calendar, maximumInterval: maximum)
                let decision = scheduler.schedule(rating: rating, now: now, previous: state, history: history)
                lastEase = decision.easeHundredths
                history.append(.init(reviewedAt: now, rating: rating))

                var next = state ?? CardState(item: item)
                if parts[3] == "=now" {
                    XCTAssertEqual(rating, .again, context)
                    XCTAssertEqual(decision.due, now, context)
                    XCTAssertTrue(decision.isPending, context)
                    next.status = [.review, .learned, .lapsed].contains(next.status) ? .lapsed : .learning
                } else {
                    let expected = try Self.date("\(parts[3].dropFirst()) 00:00", calendar)
                    XCTAssertEqual(decision.due, expected, context)
                    XCTAssertEqual(decision.due, calendar.startOfDay(for: decision.due), context)
                    XCTAssertGreaterThan(decision.due, calendar.startOfDay(for: now), context)
                    XCTAssertFalse(calendar.isDate(decision.due, inSameDayAs: now), context)
                    checked += 1
                    next.status = .review
                }
                next.lastReview = now
                next.due = decision.due
                state = next
            }
        }
        return checked
    }

    private static func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// Parses `yyyy-MM-dd HH:mm` as a local time in `calendar`.
    private static func date(_ text: String, _ calendar: Calendar) throws -> Date {
        let numbers = text.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        guard numbers.count == 5 else { throw CocoaError(.formatting) }
        let components = DateComponents(
            year: numbers[0], month: numbers[1], day: numbers[2], hour: numbers[3], minute: numbers[4]
        )
        return try XCTUnwrap(calendar.date(from: components), text)
    }

    private static func rating(_ letter: String, _ context: String) throws -> Rating {
        let ratings: [String: Rating] = ["A": .again, "H": .hard, "G": .good, "E": .easy]
        return try XCTUnwrap(ratings[letter], context)
    }
}
