import Foundation

/// Pure: the Amp CLI's thread-search query for a PR, and how to read its `--json` output.
/// Amp links a thread to the PR it opens — including one running in a cloud orb, where the
/// local capture-hook plugin (`SessionRegistry`, `hooks/amp/`) never runs, because the orb's
/// disk is not this Mac's. `AmpThreadLookupCache` (impure shell, same directory) runs the
/// CLI and caches the result; this file is only the query string and the JSON → `Match`
/// mapping, so both are testable with no process launch. See docs/agents.md § Session reuse.
enum AmpThreadLookup {
    struct Request: Hashable {
        let repo: String
        let number: Int

        init(repo: String, number: Int) {
            self.repo = repo.lowercased()
            self.number = number
        }

        init(_ pr: PRSnapshot) {
            self.init(repo: pr.repoFullName, number: pr.number)
        }
    }

    /// One thread `amp threads search` returned for a PR.
    struct Match: Equatable {
        let id: String
        let title: String
        let updatedAt: Date
    }

    /// The query DSL string `amp threads search --help` documents: `pr:<n>
    /// repo:<host>/<owner>/<repo>`. Mainline only ever asks about GitHub PRs, so the host is
    /// always `github.com`.
    static func query(repo: String, number: Int) -> String {
        "author:me pr:\(number) repo:github.com/\(repo)"
    }

    static func prefetchRequests(for prs: [PRSnapshot], myLogin: String,
                                 committedPlacement: CommittedPRPlacement) -> [Request] {
        guard !myLogin.isEmpty else { return [] }
        return prs.filter {
            $0.state == "open" && $0.inboxRole(myLogin: myLogin, committedPlacement: committedPlacement) == .yourPRs
        }.map(Request.init)
    }

    /// Decodes `amp threads search --json`'s array of `{id, title, updatedAt}` objects,
    /// skipping any entry missing an `id` rather than failing the whole parse — a lookup
    /// that can't read one bad entry should still offer the others.
    static func parse(_ json: Data) -> [Match]? {
        guard let raw = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return nil }
        let iso = ISO8601DateFormatter()
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let matches = raw.compactMap { entry -> Match? in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            let title = entry["title"] as? String ?? ""
            let updatedRaw = entry["updatedAt"] as? String ?? ""
            let updatedAt = isoFractional.date(from: updatedRaw) ?? iso.date(from: updatedRaw) ?? .distantPast
            return Match(id: id, title: title, updatedAt: updatedAt)
        }
        return !raw.isEmpty && matches.isEmpty ? nil : matches
    }

    /// Of however many threads are linked to one PR, the one to offer: the most recently
    /// updated — typically whichever thread is still open on the PR, or the one that opened
    /// it if nothing has touched it since. Computed here rather than trusted from the CLI's
    /// own ordering, so a result list in any order still picks correctly.
    static func pick(_ matches: [Match]) -> Match? {
        matches.max(by: { $0.updatedAt < $1.updatedAt })
    }

    /// What one lookup attempt (`AmpThreadLookupCache.run`) found. Distinct from a plain
    /// `Match?` because a cache must never treat a lookup that could not answer the same as
    /// one that answered "no thread": only `.found`/`.none` are safe to cache for the TTL —
    /// `.unavailable` means try again next time, the same rule `KeychainHelper`'s token cache
    /// applies to a transient Keychain read failure. Carries a short human-readable reason —
    /// not cached, read-only diagnostics so a user whose lookup never finds a thread can see
    /// WHY instead of a bare "didn't work" (see `AmpThreadLookupCache.lastDiagnostic`).
    enum LookupOutcome: Equatable {
        /// The lookup ran to completion and found a thread to offer.
        case found(Match)
        /// The lookup ran to completion and found no thread linked to this PR — a stable
        /// negative, safe to cache.
        case none
        /// The lookup could not tell (amp not found, a timed-out process, a non-zero exit) —
        /// Never recorded as a miss. A short retry delay protects against repeated failures.
        case unavailable(reason: String)
        case rateLimited(retryAfter: TimeInterval?)
    }

    static func rateLimit(in diagnostic: String, now: Date) -> LookupOutcome? {
        let text = diagnostic.lowercased()
        let status429 = #"\b(?:http(?:/\d(?:\.\d)?)?\s+|status(?:\s+code)?\s*[:=]?\s*)429\b|\b429\s+too many requests\b"#
        guard text.contains("too many requests") || text.contains("rate limit exceeded")
                || text.contains("rate limited") || text.range(of: status429, options: .regularExpression) != nil
        else { return nil }
        let retry = diagnostic.split(whereSeparator: \.isNewline).compactMap { line -> TimeInterval? in
            guard let header = line.range(of: "retry-after:", options: .caseInsensitive) else { return nil }
            let value = line[header.upperBound...].trimmingCharacters(in: .whitespaces)
            if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 { return seconds }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return formatter.date(from: value).map { max(0, $0.timeIntervalSince(now)) }
        }.first
        return .rateLimited(retryAfter: retry)
    }

    /// Scheduling and cache policy shared by overview prefetches and interactive lookups.
    struct Schedule {
        private struct Entry {
            let match: Match?
            let fetchedAt: Date
        }

        private struct Failure {
            let reason: String
            let at: Date
        }

        private static let hitTTL: TimeInterval = 300
        private static let missTTL: TimeInterval = 60
        private static let staleHitTTL: TimeInterval = 1_800
        private static let failureTTL: TimeInterval = 15
        private static let budgetWindow: TimeInterval = 30
        private static let backgroundBudget = 5
        private static let maxConcurrent = 2

        private var entries: [Request: Entry] = [:]
        private var failures: [Request: Failure] = [:]
        private var background: [Request] = []
        private var interactive: Request?
        private var awaited: [Request] = []
        private var active: Set<Request> = []
        private var backgroundStarts: [Date] = []
        private var pausedUntil = Date.distantPast
        private var consecutiveLimits = 0

        func match(_ request: Request) -> Match? {
            entries[request]?.match
        }

        func isLoading(_ request: Request, now: Date) -> Bool {
            active.contains(request) || ((interactive == request || awaited.contains(request)) && now >= pausedUntil)
        }

        func diagnostic(_ request: Request, now: Date) -> String? {
            if now < pausedUntil { return "Amp rate limited · paused lookups" }
            if let failure = failures[request] { return failure.reason }
            if let entry = entries[request], entry.match == nil { return "no linked thread you own" }
            return nil
        }

        mutating func prefetch(_ requests: [Request], now: Date) {
            expireEntries(now: now)
            failures = failures.filter { now.timeIntervalSince($0.value.at) < Self.failureTTL }
            var seen: Set<Request> = []
            background = requests.filter {
                $0 != interactive && !awaited.contains($0) && seen.insert($0).inserted && needsLookup($0, now: now)
            }
        }

        mutating func expireEntries(now: Date) {
            entries = entries.filter { now.timeIntervalSince($0.value.fetchedAt) < Self.staleHitTTL }
        }

        var nextHitExpiry: Date? {
            entries.values.filter { $0.match != nil }.map { $0.fetchedAt.addingTimeInterval(Self.staleHitTTL) }.min()
        }

        mutating func prioritize(_ request: Request) {
            guard let index = background.firstIndex(of: request) else { return }
            background.remove(at: index)
            background.insert(request, at: 0)
        }

        mutating func request(_ request: Request?, now: Date) {
            interactive = request.flatMap { !awaited.contains($0) && needsLookup($0, now: now) ? $0 : nil }
            if let request { background.removeAll { $0 == request } }
        }

        /// An explicit action must finish even if the picker closes or changes target.
        mutating func enqueue(_ request: Request, now: Date) {
            guard !awaited.contains(request), needsLookup(request, now: now) else { return }
            awaited.append(request)
            if interactive == request { interactive = nil }
            background.removeAll { $0 == request }
        }

        private func needsLookup(_ request: Request, now: Date) -> Bool {
            if active.contains(request) { return false }
            if let failure = failures[request], now.timeIntervalSince(failure.at) < Self.failureTTL { return false }
            guard let entry = entries[request] else { return true }
            let ttl = entry.match == nil ? Self.missTTL : Self.hitTTL
            return now.timeIntervalSince(entry.fetchedAt) >= ttl
        }

        mutating func startNext(now: Date) -> Request? {
            guard active.count < Self.maxConcurrent, now >= pausedUntil else { return nil }
            if !awaited.isEmpty {
                let request = awaited.removeFirst()
                active.insert(request)
                return request
            }
            if let request = interactive {
                interactive = nil
                active.insert(request)
                return request
            }
            backgroundStarts.removeAll { now.timeIntervalSince($0) >= Self.budgetWindow }
            guard !background.isEmpty, backgroundStarts.count < Self.backgroundBudget else { return nil }
            let request = background.removeFirst()
            backgroundStarts.append(now)
            active.insert(request)
            return request
        }

        func nextWake(now: Date) -> Date? {
            guard active.count < Self.maxConcurrent, !awaited.isEmpty || interactive != nil || !background.isEmpty else { return nil }
            if !awaited.isEmpty || interactive != nil { return pausedUntil > now ? pausedUntil : nil }
            let budgetUntil = backgroundStarts.count >= Self.backgroundBudget
                ? backgroundStarts[0].addingTimeInterval(Self.budgetWindow) : .distantPast
            let wake = max(pausedUntil, budgetUntil)
            return wake > now ? wake : nil
        }

        mutating func finish(_ request: Request, outcome: LookupOutcome, now: Date) {
            active.remove(request)
            // A successful explicit lookup may have been queued again by a poll while waiting.
            background.removeAll { $0 == request }
            switch outcome {
            case .found, .none:
                let match: Match?
                if case .found(let found) = outcome { match = found } else { match = nil }
                entries[request] = Entry(match: match, fetchedAt: now)
                failures.removeValue(forKey: request)
                if now >= pausedUntil { consecutiveLimits = 0 }
            case .unavailable(let reason):
                failures[request] = Failure(reason: reason, at: now)
            case .rateLimited(let retryAfter):
                if now >= pausedUntil { consecutiveLimits = min(consecutiveLimits + 1, 5) }
                let delay = retryAfter ?? 60 * pow(2, Double(max(0, consecutiveLimits - 1)))
                pausedUntil = max(pausedUntil, now.addingTimeInterval(max(1, delay)))
            }
        }
    }
}

#if DEBUG
enum AmpThreadLookupChecks {
    static func run() {
        assert(AmpThreadLookup.query(repo: "acme/widgets", number: 94) == "author:me pr:94 repo:github.com/acme/widgets",
               "only searches threads owned by the active Amp account")

        assert(AmpThreadLookup.parse(Data("not json".utf8)) == nil, "unparseable JSON cannot confirm a miss")
        assert(AmpThreadLookup.parse(Data("[]".utf8)) == [], "an empty array confirms a miss")
        assert(AmpThreadLookup.pick([]) == nil, "nothing to pick from an empty array")

        let onlyJSON = Data("""
        [{"id":"T-1","title":"Only one","updatedAt":"2026-12-03T10:00:00.000Z"}]
        """.utf8)
        let only = AmpThreadLookup.parse(onlyJSON) ?? []
        assert(only.count == 1 && only[0].id == "T-1", "parses a single-entry array")
        assert(AmpThreadLookup.pick(only)?.id == "T-1", "picks the only match")

        let severalJSON = Data("""
        [
          {"id":"T-older","title":"Opened the PR","updatedAt":"2026-12-01T08:00:00.000Z"},
          {"id":"T-newer","title":"Still iterating on it","updatedAt":"2026-12-03T10:43:11.164Z"},
          {"title":"No id, skipped"}
        ]
        """.utf8)
        let several = AmpThreadLookup.parse(severalJSON) ?? []
        assert(several.count == 2, "an entry with no id is skipped, not crashed on")
        assert(AmpThreadLookup.pick(several)?.id == "T-newer",
               "picks the most-recently-updated thread when several are linked to the same PR")

        // Order in the JSON must not matter — `pick` compares timestamps, never trusts position.
        let reversedJSON = Data("""
        [
          {"id":"T-newer","title":"x","updatedAt":"2026-12-03T10:43:11.164Z"},
          {"id":"T-older","title":"x","updatedAt":"2026-12-01T08:00:00.000Z"}
        ]
        """.utf8)
        assert(AmpThreadLookup.pick(AmpThreadLookup.parse(reversedJSON) ?? [])?.id == "T-newer",
               "picks by timestamp, not by array position")

        let sampleMatch = AmpThreadLookup.Match(id: "T-1", title: "x", updatedAt: Date(timeIntervalSince1970: 0))
        assert(AmpThreadLookup.LookupOutcome.found(sampleMatch) == AmpThreadLookup.LookupOutcome.found(sampleMatch), "found round-trips as Equatable")
        assert(AmpThreadLookup.LookupOutcome.none != AmpThreadLookup.LookupOutcome.unavailable(reason: "x"), "none and unavailable are distinct cases — a cache must never conflate a confirmed miss with a lookup that could not answer")
        assert(AmpThreadLookup.LookupOutcome.unavailable(reason: "a") != AmpThreadLookup.LookupOutcome.unavailable(reason: "b"), "the reason is part of equality, so a changed diagnostic reads as a changed outcome")

        overviewChecks()
        print("AMP OVERVIEW PREFETCH SCOPE CHECKS OK")
        scheduleChecks(match: sampleMatch)
        print("AMP PREFETCH, CACHE AND BACKOFF CHECKS OK")
        awaitedLookupChecks(match: sampleMatch)
        print("AMP AWAITED LOOKUP LIFETIME CHECKS OK")
    }

    private static func overviewChecks() {
        func pr(_ number: Int, author: String, state: String = "open", committed: Bool = false) -> PRSnapshot {
            PRSnapshot(nodeId: "\(number)", number: number, title: "", htmlUrl: "", repoFullName: "Acme/Widgets",
                       isDraft: false, state: state, ciStatus: .unknown, reviewState: .none, commentCount: 0,
                       updatedAt: "", author: author, requestedReviewers: [], viewerIsCommitter: committed)
        }
        let prs = [pr(1, author: "me"), pr(2, author: "teammate"),
                   pr(3, author: "me", state: "closed"), pr(4, author: "bot", committed: true)]
        let requests = AmpThreadLookup.prefetchRequests(for: prs, myLogin: "ME", committedPlacement: .yourPRs)
        assert(requests.map(\.number) == [1, 4], "only open PRs in Your PRs are warmed")
        let prioritized = AmpThreadLookup.prefetchRequests(for: prs, myLogin: "me", committedPlacement: .prioritizedReview)
        assert(prioritized.map(\.number) == [1], "review PRs are excluded even when prioritized")
        assert(AmpThreadLookup.prefetchRequests(for: prs, myLogin: "", committedPlacement: .yourPRs).isEmpty)
    }

    private static func scheduleChecks(match: AmpThreadLookup.Match) {
        let now = Date(timeIntervalSince1970: 1_000)
        let prs = (1...7).map { AmpThreadLookup.Request(repo: "acme/widgets", number: $0) }
        let review = AmpThreadLookup.Request(repo: "acme/widgets", number: 99)
        var queue = AmpThreadLookup.Schedule()
        queue.prefetch(prs, now: now)
        queue.prioritize(prs[1])
        assert(queue.startNext(now: now) == prs[1], "the focused owned PR leads the warmup")
        assert(queue.startNext(now: now) == prs[0])
        queue.request(review, now: now)
        queue.prefetch(prs + [review], now: now)
        assert(queue.startNext(now: now) == nil, "foreground and background share the two-process cap")
        queue.finish(prs[1], outcome: .found(match), now: now)
        assert(queue.startNext(now: now) == review, "the picker goes first when a slot opens")
        queue.request(review, now: now)
        queue.finish(review, outcome: .none, now: now)
        assert(!queue.isLoading(review, now: now), "requests for an active PR are deduplicated")
        queue.finish(prs[0], outcome: .none, now: now)
        for request in prs[2...4] {
            assert(queue.startNext(now: now) == request)
            queue.finish(request, outcome: .none, now: now)
        }
        assert(queue.startNext(now: now) == nil, "the sixth background start waits for the budget window")
        assert(queue.nextWake(now: now) == now.addingTimeInterval(30))
        assert(queue.startNext(now: now.addingTimeInterval(30)) == prs[5])

        var cache = AmpThreadLookup.Schedule()
        cache.finish(prs[0], outcome: .found(match), now: now)
        cache.finish(prs[1], outcome: .none, now: now)
        cache.request(AmpThreadLookup.Request(repo: "ACME/Widgets", number: 1), now: now)
        assert(cache.startNext(now: now) == nil, "opening a warmed PR uses the hit without another request")
        cache.prefetch(prs, now: now.addingTimeInterval(60))
        assert(cache.startNext(now: now.addingTimeInterval(60)) == prs[1], "misses expire before hits")
        let stale = now.addingTimeInterval(300)
        assert(cache.match(prs[0]) == match, "show the hit while revalidating")
        cache.request(prs[0], now: stale)
        assert(cache.startNext(now: stale) == prs[0], "a hit can be refreshed after five minutes")
        cache.finish(prs[0], outcome: .unavailable(reason: "offline"), now: stale)
        assert(cache.match(prs[0]) == match, "errors preserve the last successful lookup")
        let expiry = now.addingTimeInterval(1_800)
        assert(cache.nextHitExpiry == expiry, "hit expiration can wake a picker without queued work")
        cache.expireEntries(now: expiry)
        assert(cache.match(prs[0]) == nil, "old hits eventually stop being offered")

        assert(AmpThreadLookup.rateLimit(in: "HTTP 429\nRetry-After: 75", now: now) == .rateLimited(retryAfter: 75))
        assert(AmpThreadLookup.rateLimit(in: "git could not find pull request 429", now: now) == nil)
        var throttled = AmpThreadLookup.Schedule()
        throttled.finish(prs[0], outcome: .rateLimited(retryAfter: nil), now: now)
        throttled.request(review, now: now)
        assert(throttled.startNext(now: now) == nil, "rate limits pause foreground and background")
        let firstRetry = now.addingTimeInterval(60)
        assert(throttled.nextWake(now: now) == firstRetry)
        assert(throttled.startNext(now: firstRetry) == review)
        throttled.finish(review, outcome: .rateLimited(retryAfter: nil), now: firstRetry)
        throttled.request(review, now: firstRetry)
        assert(throttled.nextWake(now: firstRetry) == firstRetry.addingTimeInterval(120))
        var retryAfter = AmpThreadLookup.Schedule()
        retryAfter.finish(prs[0], outcome: .rateLimited(retryAfter: 75), now: now)
        retryAfter.prefetch(prs, now: now)
        assert(retryAfter.nextWake(now: now) == now.addingTimeInterval(75))
        retryAfter.prefetch([], now: now)
        assert(retryAfter.nextWake(now: now) == nil, "leaving the overview clears queued prefetches")
    }

    private static func awaitedLookupChecks(match: AmpThreadLookup.Match) {
        let now = Date(timeIntervalSince1970: 1_000)
        let requests = (1...4).map { AmpThreadLookup.Request(repo: "acme/widgets", number: $0) }
        let target = requests[2]
        let other = requests[3]
        for picker in [nil, other] as [AmpThreadLookup.Request?] {
            var queue = AmpThreadLookup.Schedule()
            queue.prefetch(requests, now: now)
            assert(queue.startNext(now: now) == requests[0])
            assert(queue.startNext(now: now) == requests[1])
            queue.request(target, now: now)
            queue.enqueue(target, now: now)
            queue.enqueue(target, now: now)
            queue.request(picker, now: now)
            queue.prefetch([], now: now)
            assert(queue.isLoading(target, now: now) && queue.match(target) == nil,
                   "a waiter cannot complete empty when picker or overview work is cleared/replaced")
            assert(queue.startNext(now: now) == nil, "awaited lookups respect busy capacity")
            queue.enqueue(other, now: now)
            queue.finish(requests[0], outcome: .none, now: now)
            assert(queue.startNext(now: now) == target, "the oldest awaited action gets the next slot")
            assert(queue.isLoading(target, now: now), "the waiter stays loading until its lookup finishes")
            queue.enqueue(target, now: now)
            queue.finish(target, outcome: .found(match), now: now)
            assert(!queue.isLoading(target, now: now) && queue.match(target) == match,
                   "the waiter receives its match, not the picker's replacement result")
            queue.enqueue(target, now: now)
            assert(!queue.isLoading(target, now: now), "a cache hit completes without another lookup")
            assert(queue.startNext(now: now) == other, "queued and active duplicates never run again")
            queue.finish(other, outcome: .none, now: now)
            queue.enqueue(other, now: now)
            assert(!queue.isLoading(other, now: now) && queue.match(other) == nil,
                   "a confirmed no-match completes and remains cached")
            assert(queue.startNext(now: now) == nil)
        }

        var paused = AmpThreadLookup.Schedule()
        paused.finish(requests[0], outcome: .rateLimited(retryAfter: 75), now: now)
        paused.enqueue(target, now: now)
        paused.request(nil, now: now)
        assert(paused.startNext(now: now) == nil && !paused.isLoading(target, now: now),
               "a rate limit still lets the caller return its fallback rather than wait through backoff")
        assert(paused.diagnostic(target, now: now) == "Amp rate limited · paused lookups")
        let retry = now.addingTimeInterval(75)
        assert(paused.nextWake(now: now) == retry)
        assert(paused.startNext(now: retry) == target, "retained work still obeys Retry-After")
        paused.finish(target, outcome: .unavailable(reason: "offline"), now: retry)
        paused.enqueue(target, now: retry)
        assert(!paused.isLoading(target, now: retry) && paused.startNext(now: retry) == nil,
               "failed awaited lookups keep the existing short failure backoff")
    }
}
#endif
