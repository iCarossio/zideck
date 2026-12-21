import Foundation

/// Calendar-day review scheduler adapted from Wozniak's SM-2.
///
/// The owner asked for MosaLingua-style scheduling. MosaLingua documents a modified
/// Wozniak algorithm but not its coefficients, so this is an adaptation of the
/// published SM-2 approach (https://www.super-memory.org/english/ol/sm2.htm) with
/// owner-proposed first intervals. It does not claim MosaLingua parity.
///
/// Rules:
/// - `.again` keeps the card pending: it is due at `now`, in the current session.
/// - A first pass (a new card, a card without interval history, or a pass after a
///   miss) is due 1, 3 or 7 local days ahead for `.hard`, `.good` or `.easy`.
/// - A later pass grows the previous scheduled interval `D` with the updated ease
///   `E`: Hard `max(1, ceil(1.2 * D))`, Good `max(3, ceil(D * E))`, Easy
///   `max(7, ceil(D * (E + 0.5)))`, capped at `maximumInterval`.
/// - Due dates are the start of the target local day in `calendar`, so a pass is
///   never repeated later on the same study day.
/// - Local days are counted by their Gregorian date in the calendar's time zone,
///   not by elapsed time, so a DST change that skips midnight does not shorten a
///   day.
///
/// Ease follows SM-2 with q = 1, 3, 4, 5 for Again, Hard, Good, Easy, starting at
/// 2.5 with a floor of 1.3. Only the first rating of a card on each local study
/// day changes ease, including legacy history. Ease is derived from logged
/// ratings only; FSRS difficulty is never read. Ease is kept in exact hundredths
/// (SM-2 deltas are -0.54, -0.14, 0, +0.10) and intervals are computed with
/// integer ceiling division, so results have no floating-point ties.
///
/// The calculator is pure: it reads no storage and no clock.
public struct CalendarReviews: Sendable, Hashable {
    /// One logged rating of a card.
    public struct PastRating: Sendable, Hashable {
        public var reviewedAt: Date
        public var rating: Rating

        public init(reviewedAt: Date, rating: Rating) {
            self.reviewedAt = reviewedAt
            self.rating = rating
        }
    }

    /// The scheduling decision for one rating.
    public struct Decision: Sendable, Hashable {
        /// `now` for a pending miss, otherwise the start of the target local day.
        public var due: Date
        /// Whole local days from the study day to `due`; 0 for a pending miss.
        public var intervalDays: Int
        /// Ease after this rating, in hundredths (250 means 2.5).
        public var easeHundredths: Int

        public var isPending: Bool { intervalDays == 0 }
        public var ease: Double { Double(easeHundredths) / 100 }
    }

    public static let initialEaseHundredths = 250
    public static let minimumEaseHundredths = 130

    /// Days ahead for a first pass, by rating.
    public static func firstPassDays(for rating: Rating) -> Int {
        switch rating {
        case .again: 0
        case .hard: 1
        case .good: 3
        case .easy: 7
        }
    }

    /// SM-2 ease change in hundredths: `0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)`.
    public static func easeDeltaHundredths(for rating: Rating) -> Int {
        let q: Int
        switch rating {
        case .again: q = 1
        case .hard: q = 3
        case .good: q = 4
        case .easy: q = 5
        }
        let miss = 5 - q
        return 10 - miss * (8 + miss * 2)
    }

    /// The study calendar; its time zone decides local days.
    public var calendar: Calendar
    /// Longest interval in days, clamped like `FSRS.maximumInterval`.
    public var maximumInterval: Int

    public init(calendar: Calendar, maximumInterval: Int = FSRS.maximumIntervalDays) {
        self.calendar = calendar
        self.maximumInterval = min(max(maximumInterval, FSRS.minimumIntervalDays), FSRS.maximumIntervalDays)
    }

    /// Schedules `rating` given at `now`.
    ///
    /// `previous` is the card state before this rating (nil for a new card) and
    /// `history` the ratings committed before this one, in log order. History is
    /// replayed in that order, never re-sorted by timestamp, so a clock set back
    /// between two grades cannot change which rating was first on a day. Pass the
    /// same pre-grade history to the preview and the commit of a grade, never
    /// history that already holds it, so the grade is applied once.
    public func schedule(
        rating: Rating,
        now: Date,
        previous: CardState?,
        history: [PastRating]
    ) -> Decision {
        var (ease, easeDays) = replay(history)
        if !easeDays.contains(dayNumber(now)) {
            ease = Self.applying(rating, to: ease)
        }

        guard rating != .again else {
            return Decision(due: now, intervalDays: 0, easeHundredths: ease)
        }

        let days: Int
        if let previousDays = previousIntervalDays(previous: previous, history: history) {
            days = Self.grownInterval(rating: rating, previousDays: previousDays, easeHundredths: ease)
        } else {
            days = Self.firstPassDays(for: rating)
        }
        let interval = min(days, maximumInterval)
        return Decision(due: startOfLocalDay(interval, after: now), intervalDays: interval, easeHundredths: ease)
    }

    /// Ease in hundredths after the committed ratings in `history`, in log order.
    public func easeHundredths(history: [PastRating]) -> Int {
        replay(history).ease
    }

    /// Whole local days from the day of `lastReview` to the day of `due`, at least 0.
    public func scheduledDays(from lastReview: Date, to due: Date) -> Int {
        max(0, dayNumber(due) - dayNumber(lastReview))
    }

    /// Growth for a later pass with integer ceiling division.
    static func grownInterval(rating: Rating, previousDays: Int, easeHundredths: Int) -> Int {
        let d = previousDays
        switch rating {
        case .again:
            return 0
        case .hard:
            return max(1, (d * 12 + 9) / 10)
        case .good:
            return max(3, (d * easeHundredths + 99) / 100)
        case .easy:
            return max(7, (d * (easeHundredths + 50) + 99) / 100)
        }
    }

    private static func applying(_ rating: Rating, to ease: Int) -> Int {
        max(minimumEaseHundredths, ease + easeDeltaHundredths(for: rating))
    }

    /// Replays `history` in log order. Only the first logged rating on each local
    /// day changes ease; `days` holds the local days that already did.
    private func replay(_ history: [PastRating]) -> (ease: Int, days: Set<Int>) {
        var ease = Self.initialEaseHundredths
        var days: Set<Int> = []
        for entry in history where days.insert(dayNumber(entry.reviewedAt)).inserted {
            ease = Self.applying(entry.rating, to: ease)
        }
        return (ease, days)
    }

    /// The previous scheduled interval `D`, or nil when this pass is a first pass.
    private func previousIntervalDays(previous: CardState?, history: [PastRating]) -> Int? {
        guard let previous, let lastReview = previous.lastReview else { return nil }
        switch previous.status {
        case .new, .learning, .lapsed:
            return nil
        case .review, .learned:
            break
        }
        if history.last?.rating == .again {
            return nil
        }
        return min(scheduledDays(from: lastReview, to: previous.due), maximumInterval)
    }

    private func startOfLocalDay(_ days: Int, after now: Date) -> Date {
        let local = localCalendar
        let (year, month, day) = Self.civilDate(dayNumber(now) + days)
        guard let target = local.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else {
            return local.startOfDay(for: now)
        }
        return local.startOfDay(for: target)
    }

    /// A Gregorian calendar in the study time zone, used to read local dates.
    private var localCalendar: Calendar {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        return local
    }

    /// Days since 1970-01-01 of the local date of `date`, independent of DST.
    private func dayNumber(_ date: Date) -> Int {
        let parts = localCalendar.dateComponents([.year, .month, .day], from: date)
        return Self.dayNumber(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
    }

    /// Proleptic Gregorian day number (Hinnant's days_from_civil).
    private static func dayNumber(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// Inverse of `dayNumber(year:month:day:)` (Hinnant's civil_from_days).
    private static func civilDate(_ number: Int) -> (year: Int, month: Int, day: Int) {
        let z = number + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }
}
