import Foundation

/// Whose PRs the Analytics tab counts.
enum AnalyticsAudience: String, CaseIterable, Identifiable {
    case mine       // author:@me
    case everyone   // every PR in the selected scope (or every org you track)

    var id: String { rawValue }

    var label: String {
        switch self {
        case .mine:     return "Mine"
        case .everyone: return "Everyone"
        }
    }
}

/// Pure date windows, GitHub search strings and series for the Analytics tab.
///
/// Every number is a search `issueCount`, so nothing pages through PRs. Day and week
/// boundaries follow the passed calendar (the user's locale: week start and time zone),
/// and every search date carries that zone's offset so GitHub cuts days where the user does.
enum PRAnalytics {

    static let weekCount = 13      // ≈ 3 months
    static let openDayCount = 30

    struct Point: Identifiable, Equatable {
        let date: Date
        let value: Int
        var id: Date { date }
    }

    /// The periods one report covers, oldest first.
    struct Windows: Equatable {
        /// `weekCount` calendar weeks; the last is the current (partial) week.
        var weeks: [DateInterval]
        /// Every day of last week and this week, up to and including today.
        var mergeDays: [DateInterval]
        /// The 7 days of last week, then the 7 days of this week (future days included).
        var lastWeekStart: Date
        var thisWeekStart: Date
        /// `openDayCount` days ending today.
        var openDays: [DateInterval]
    }

    struct Report: Equatable {
        var weekly: [Point]
        var weekdayLabels: [String]
        /// Running total of merges per weekday. `thisWeek` stops at today.
        var lastWeekCumulative: [Int]
        var thisWeekCumulative: [Int]
        var openPerDay: [Point]
        var fetchedAt: Date
    }

    // MARK: - Scope

    /// The search qualifiers for whose PRs to count, or nil when "Everyone" has no org
    /// to look in (an unscoped search would count all of GitHub).
    static func baseQualifier(audience: AnalyticsAudience, scope: PRScope?, knownOrgs: [String]) -> String? {
        switch audience {
        case .mine:
            return (["author:@me"] + [scope?.rawValue].compactMap { $0 }).joined(separator: " ")
        case .everyone:
            if let scope { return scope.rawValue }
            // GitHub ORs repeated org: qualifiers.
            let orgs = knownOrgs.filter { !$0.isEmpty }.map { "org:\($0)" }
            return orgs.isEmpty ? nil : orgs.joined(separator: " ")
        }
    }

    // MARK: - Windows

    static func windows(now: Date, calendar: Calendar) -> Windows {
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)!
        let weeks: [DateInterval] = (0..<weekCount).reversed().map { back in
            let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek.start)!
            return calendar.dateInterval(of: .weekOfYear, for: start)!
        }
        let lastWeekStart = calendar.date(byAdding: .weekOfYear, value: -1, to: thisWeek.start)!
        let today = calendar.startOfDay(for: now)
        let mergeDays = days(from: lastWeekStart, through: today, calendar: calendar)
        let firstOpenDay = calendar.date(byAdding: .day, value: -(openDayCount - 1), to: today)!
        let openDays = days(from: firstOpenDay, through: today, calendar: calendar)
        return Windows(weeks: weeks, mergeDays: mergeDays, lastWeekStart: lastWeekStart,
                       thisWeekStart: thisWeek.start, openDays: openDays)
    }

    private static func days(from start: Date, through last: Date, calendar: Calendar) -> [DateInterval] {
        var out: [DateInterval] = []
        var day = start
        while day <= last {
            let interval = calendar.dateInterval(of: .day, for: day)!
            out.append(interval)
            day = interval.end
        }
        return out
    }

    // MARK: - Queries

    /// `2026-12-29T23:59:59+01:00` in the calendar's time zone.
    static func stamp(_ date: Date, calendar: Calendar) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = calendar.timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// The last second inside the interval; GitHub's `a..b` ranges are inclusive.
    private static func lastSecond(of interval: DateInterval) -> Date { interval.end.addingTimeInterval(-1) }

    static func mergedQuery(base: String, in interval: DateInterval, calendar: Calendar) -> String {
        "is:pr is:merged \(base) merged:\(stamp(interval.start, calendar: calendar))..\(stamp(lastSecond(of: interval), calendar: calendar))"
    }

    /// Open at the end of the day = still open and created by then, plus created by then
    /// and closed after. Not "created minus closed": GitHub's `closed:` misses some old
    /// closed PRs (≈ 680 in dash0hq), which would inflate every day by a constant.
    static func openQueries(base: String, day: DateInterval, calendar: Calendar) -> (stillOpen: String, closedLater: String) {
        let t = stamp(lastSecond(of: day), calendar: calendar)
        return ("is:pr is:open \(base) created:<=\(t)",
                "is:pr \(base) created:<=\(t) closed:>\(t)")
    }

    /// Every search a report needs, in the order `report(...)` reads the counts back.
    static func queries(base: String, windows w: Windows, calendar: Calendar) -> [String] {
        w.weeks.map { mergedQuery(base: base, in: $0, calendar: calendar) }
            + w.mergeDays.map { mergedQuery(base: base, in: $0, calendar: calendar) }
            + w.openDays.flatMap { day -> [String] in
                let q = openQueries(base: base, day: day, calendar: calendar)
                return [q.stillOpen, q.closedLater]
            }
    }

    // MARK: - Series

    static func report(counts: [Int], windows w: Windows, calendar: Calendar, fetchedAt: Date) -> Report? {
        guard counts.count == w.weeks.count + w.mergeDays.count + 2 * w.openDays.count else { return nil }
        var rest = counts[...]
        func take(_ n: Int) -> [Int] { defer { rest = rest.dropFirst(n) }; return Array(rest.prefix(n)) }

        let weekly = zip(w.weeks, take(w.weeks.count)).map { Point(date: $0.start, value: $1) }

        let perDay = take(w.mergeDays.count)
        let lastWeek = Array(perDay.prefix(7))
        let thisWeek = Array(perDay.dropFirst(7))

        let open = take(2 * w.openDays.count)
        let openPerDay = w.openDays.enumerated().map { i, day in
            Point(date: day.start, value: open[2 * i] + open[2 * i + 1])
        }

        return Report(weekly: weekly, weekdayLabels: weekdayLabels(calendar: calendar),
                      lastWeekCumulative: cumulative(lastWeek), thisWeekCumulative: cumulative(thisWeek),
                      openPerDay: openPerDay, fetchedAt: fetchedAt)
    }

    static func cumulative(_ counts: [Int]) -> [Int] {
        var total = 0
        return counts.map { total += $0; return total }
    }

    /// Short weekday names starting at the calendar's first weekday ("Mon" … "Sun").
    static func weekdayLabels(calendar: Calendar) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
}

#if DEBUG
enum PRAnalyticsChecks {
    static func run() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Vienna")!
        cal.firstWeekday = 2   // Monday
        cal.locale = Locale(identifier: "en_US_POSIX")
        // Wednesday 2026-12-30 17:00 Vienna (16:00 UTC).
        let now = ISO8601DateFormatter().date(from: "2026-12-30T16:00:00Z")!
        let w = PRAnalytics.windows(now: now, calendar: cal)
        func s(_ d: Date) -> String { PRAnalytics.stamp(d, calendar: cal) }

        assert(w.weeks.count == 13, "13 weeks")
        assert(s(w.weeks.last!.start) == "2026-12-28T00:00:00+01:00", "current week starts Monday local")
        assert(s(w.weeks.first!.start) == "2026-10-05T00:00:00+02:00", "first week 12 weeks back, in summer time")
        assert(s(w.lastWeekStart) == "2026-12-21T00:00:00+01:00", "last week starts a week earlier")
        assert(w.mergeDays.count == 10, "7 days last week + Mon–Wed this week")
        assert(s(w.mergeDays.last!.start) == "2026-12-30T00:00:00+01:00", "merge days end today")
        assert(w.openDays.count == 30 && s(w.openDays.first!.start) == "2026-12-01T00:00:00+01:00",
               "30 open days ending today")

        let day = w.openDays.last!
        assert(PRAnalytics.mergedQuery(base: "org:a", in: day, calendar: cal)
               == "is:pr is:merged org:a merged:2026-12-30T00:00:00+01:00..2026-12-30T23:59:59+01:00",
               "merged range is inclusive and stops one second before the next day")
        let open = PRAnalytics.openQueries(base: "org:a", day: day, calendar: cal)
        assert(open.stillOpen == "is:pr is:open org:a created:<=2026-12-30T23:59:59+01:00", "still open")
        assert(open.closedLater == "is:pr org:a created:<=2026-12-30T23:59:59+01:00 closed:>2026-12-30T23:59:59+01:00",
               "closed after the day")

        assert(PRAnalytics.baseQualifier(audience: .mine, scope: nil, knownOrgs: ["a"]) == "author:@me", "mine")
        assert(PRAnalytics.baseQualifier(audience: .mine, scope: .repo("a/b"), knownOrgs: []) == "author:@me repo:a/b",
               "mine within a scope")
        assert(PRAnalytics.baseQualifier(audience: .everyone, scope: .org("x"), knownOrgs: ["a", "b"]) == "org:x",
               "everyone in the selected scope")
        assert(PRAnalytics.baseQualifier(audience: .everyone, scope: nil, knownOrgs: ["a", "b"]) == "org:a org:b",
               "everyone across known orgs")
        assert(PRAnalytics.baseQualifier(audience: .everyone, scope: nil, knownOrgs: []) == nil,
               "everyone with nowhere to look")

        let queries = PRAnalytics.queries(base: "org:a", windows: w, calendar: cal)
        assert(queries.count == 13 + 10 + 60, "one search per week, per merge day, two per open day")
        // Distinct values per slot, so a misplaced slice shows up as a wrong number.
        let counts = (0..<13).map { 100 + $0 }
            + [1, 2, 0, 3, 0, 0, 4,   5, 0, 6]
            + (0..<30).flatMap { [1000 + $0, 10] }
        let r = PRAnalytics.report(counts: counts, windows: w, calendar: cal, fetchedAt: now)!
        assert(r.weekly.map(\.value) == Array(100...112) && r.weekly.last!.date == w.thisWeekStart, "weekly, oldest first")
        assert(r.lastWeekCumulative == [1, 3, 3, 6, 6, 6, 10], "last week running total, all 7 days")
        assert(r.thisWeekCumulative == [5, 5, 11], "this week running total stops at today")
        assert(r.openPerDay.first!.value == 1010 && r.openPerDay.last!.value == 1039, "open = still open + closed later")
        assert(r.weekdayLabels == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], "weekdays from Monday")
        assert(PRAnalytics.report(counts: [1], windows: w, calendar: cal, fetchedAt: now) == nil, "wrong count count")

        var sunday = cal
        sunday.firstWeekday = 1
        assert(PRAnalytics.weekdayLabels(calendar: sunday).first == "Sun", "weekdays follow the locale")
        assert(PRAnalytics.cumulative([]) == [], "empty running total")
    }
}
#endif
