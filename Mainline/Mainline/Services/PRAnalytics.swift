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

/// Pure date windows, GitHub search strings, cache rules and series for the Analytics tab.
///
/// Every number is a search `issueCount`, so nothing pages through PRs. Day and week
/// boundaries follow the passed calendar (the user's locale: week start and time zone),
/// and every search date carries that zone's offset so GitHub cuts days where the user does.
/// Each plotted value is a `Slot`; a slot whose period ended before it was fetched never
/// changes again, which is what lets `AnalyticsStore` keep it on disk.
enum PRAnalytics {

    static let weekCount = 13      // ≈ 3 months
    static let openDayCount = 30

    /// How long after a period ends its count may still move: search indexes a merge
    /// or close a little after it happens.
    static let settleDelay: TimeInterval = 15 * 60
    /// How long a count for a period still in progress is reused.
    static let maxAge: TimeInterval = 10 * 60
    /// Cached counts for periods that ended longer ago than this are dropped.
    static let cacheHorizon: TimeInterval = 120 * 24 * 3600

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
        var lastWeekStart: Date
        var thisWeekStart: Date
        /// `openDayCount` days ending today.
        var openDays: [DateInterval]
    }

    enum Chart: CaseIterable {
        case weekly, weekOverWeek, open
    }

    /// One plotted value: the sum of `queries`' counts for the period ending at `end`.
    struct Slot: Equatable {
        /// Stable across fetches: the search itself, or for an open-PR day its still-open
        /// search. Never the per-query counts, which shift between the two open searches
        /// as PRs close while their sum stays fixed.
        let key: String
        let queries: [String]
        let end: Date
        let chart: Chart
    }

    struct CachedValue: Codable, Equatable {
        let value: Int
        let end: Date
        let fetchedAt: Date
    }

    struct WeekOverWeek: Equatable {
        var weekdayLabels: [String]
        /// Running total of merges per weekday. `thisWeek` stops at today.
        var lastWeek: [Int]
        var thisWeek: [Int]
    }

    /// Each chart is nil until every one of its values is known, so it draws whole.
    struct Report: Equatable {
        var weekly: [Point]?
        var weekOverWeek: WeekOverWeek?
        var openPerDay: [Point]?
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

    /// Every value a report needs, grouped by chart in display order.
    static func slots(base: String, windows w: Windows, calendar: Calendar) -> [Slot] {
        func merged(_ interval: DateInterval, _ chart: Chart) -> Slot {
            let q = mergedQuery(base: base, in: interval, calendar: calendar)
            return Slot(key: q, queries: [q], end: interval.end, chart: chart)
        }
        return w.weeks.map { merged($0, .weekly) }
            + w.mergeDays.map { merged($0, .weekOverWeek) }
            + w.openDays.map { day in
                let q = openQueries(base: base, day: day, calendar: calendar)
                return Slot(key: "open " + q.stillOpen, queries: [q.stillOpen, q.closedLater], end: day.end, chart: .open)
            }
    }

    // MARK: - Cache rules

    /// A value fetched after its period settled can be kept forever.
    static func isFinal(_ cached: CachedValue) -> Bool {
        cached.fetchedAt >= cached.end.addingTimeInterval(settleDelay)
    }

    static func isUsable(_ cached: CachedValue, now: Date) -> Bool {
        isFinal(cached) || now.timeIntervalSince(cached.fetchedAt) < maxAge
    }

    /// What goes to disk: final values inside the horizon. The rest is cheap to refetch.
    static func persistable(_ cache: [String: CachedValue], now: Date) -> [String: CachedValue] {
        cache.filter { isFinal($0.value) && now.timeIntervalSince($0.value.end) < cacheHorizon }
    }

    // MARK: - Series

    static func report(values: [String: Int], slots: [Slot], windows w: Windows, calendar: Calendar) -> Report {
        func series(_ chart: Chart) -> [Int]? {
            let wanted = slots.filter { $0.chart == chart }
            let found = wanted.compactMap { values[$0.key] }
            return found.count == wanted.count ? found : nil
        }
        var report = Report()
        if let weekly = series(.weekly), weekly.count == w.weeks.count {
            report.weekly = zip(w.weeks, weekly).map { Point(date: $0.start, value: $1) }
        }
        if let perDay = series(.weekOverWeek) {
            report.weekOverWeek = WeekOverWeek(weekdayLabels: weekdayLabels(calendar: calendar),
                                               lastWeek: cumulative(Array(perDay.prefix(7))),
                                               thisWeek: cumulative(Array(perDay.dropFirst(7))))
        }
        if let open = series(.open), open.count == w.openDays.count {
            report.openPerDay = zip(w.openDays, open).map { Point(date: $0.start, value: $1) }
        }
        return report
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

        let slots = PRAnalytics.slots(base: "org:a", windows: w, calendar: cal)
        assert(slots.count == 13 + 10 + 30 && slots.flatMap(\.queries).count == 13 + 10 + 60,
               "one value per week, per merge day and per open day; two searches per open day")
        assert(Set(slots.map(\.key)).count == slots.count, "slot keys are unique")
        assert(slots.last!.queries == [open.stillOpen, open.closedLater] && slots.last!.end == day.end, "open slot")

        // Distinct values per slot, so a misplaced slice shows up as a wrong number.
        let numbers = (0..<13).map { 100 + $0 } + [1, 2, 0, 3, 0, 0, 4,   5, 0, 6] + (0..<30).map { 1000 + $0 }
        let all = Dictionary(uniqueKeysWithValues: zip(slots.map(\.key), numbers))
        let r = PRAnalytics.report(values: all, slots: slots, windows: w, calendar: cal)
        assert(r.weekly?.map(\.value) == Array(100...112) && r.weekly?.last?.date == w.thisWeekStart, "weekly, oldest first")
        assert(r.weekOverWeek?.lastWeek == [1, 3, 3, 6, 6, 6, 10], "last week running total, all 7 days")
        assert(r.weekOverWeek?.thisWeek == [5, 5, 11], "this week running total stops at today")
        assert(r.weekOverWeek?.weekdayLabels == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], "weekdays from Monday")
        assert(r.openPerDay?.first?.value == 1000 && r.openPerDay?.last?.value == 1029, "open per day, oldest first")

        var partial = all
        partial[slots.last!.key] = nil
        let p = PRAnalytics.report(values: partial, slots: slots, windows: w, calendar: cal)
        assert(p.openPerDay == nil && p.weekly == r.weekly && p.weekOverWeek == r.weekOverWeek,
               "a chart missing one value waits; the others draw")

        let end = day.end
        let early = PRAnalytics.CachedValue(value: 1, end: end, fetchedAt: end.addingTimeInterval(60))
        let settled = PRAnalytics.CachedValue(value: 1, end: end, fetchedAt: end.addingTimeInterval(PRAnalytics.settleDelay))
        assert(!PRAnalytics.isFinal(early) && PRAnalytics.isFinal(settled), "final only once the index settled")
        let later = end.addingTimeInterval(3600)
        assert(!PRAnalytics.isUsable(early, now: later) && PRAnalytics.isUsable(settled, now: later.addingTimeInterval(1e7)),
               "a stale unsettled value is refetched, a final one is kept")
        let inProgress = PRAnalytics.CachedValue(value: 1, end: end, fetchedAt: now)
        assert(PRAnalytics.isUsable(inProgress, now: now.addingTimeInterval(PRAnalytics.maxAge - 1))
               && !PRAnalytics.isUsable(inProgress, now: now.addingTimeInterval(PRAnalytics.maxAge)), "in-progress max age")
        let old = PRAnalytics.CachedValue(value: 1, end: end.addingTimeInterval(-PRAnalytics.cacheHorizon - 1), fetchedAt: end)
        let kept = PRAnalytics.persistable(["early": early, "settled": settled, "old": old], now: later)
        assert(Set(kept.keys) == ["settled"], "only final values inside the horizon are saved")

        var sunday = cal
        sunday.firstWeekday = 1
        assert(PRAnalytics.weekdayLabels(calendar: sunday).first == "Sun", "weekdays follow the locale")
        assert(PRAnalytics.cumulative([]) == [], "empty running total")
    }
}
#endif
