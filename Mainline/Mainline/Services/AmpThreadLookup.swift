import Foundation

/// Pure: the Amp CLI's thread-search query for a PR, and how to read its `--json` output.
/// Amp links a thread to the PR it opens — including one running in a cloud orb, where the
/// local capture-hook plugin (`SessionRegistry`, `hooks/amp/`) never runs, because the orb's
/// disk is not this Mac's. `AmpThreadLookupCache` (impure shell, same directory) runs the
/// CLI and caches the result; this file is only the query string and the JSON → `Match`
/// mapping, so both are testable with no process launch. See docs/agents.md § Session reuse.
enum AmpThreadLookup {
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
        "pr:\(number) repo:github.com/\(repo)"
    }

    /// Decodes `amp threads search --json`'s array of `{id, title, updatedAt}` objects,
    /// skipping any entry missing an `id` rather than failing the whole parse — a lookup
    /// that can't read one bad entry should still offer the others.
    static func parse(_ json: Data) -> [Match] {
        guard let raw = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return raw.compactMap { entry -> Match? in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            let title = entry["title"] as? String ?? ""
            let updatedRaw = entry["updatedAt"] as? String ?? ""
            let updatedAt = isoFractional.date(from: updatedRaw) ?? iso.date(from: updatedRaw) ?? .distantPast
            return Match(id: id, title: title, updatedAt: updatedAt)
        }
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
        /// never cached, so the next `refresh()` retries instead of treating a hiccup as a
        /// confirmed miss for a full TTL window. `reason` is for display only: e.g. "amp not
        /// found on this Mac", "timed out after 5s", "exited 1: not logged in".
        case unavailable(reason: String)
    }
}

#if DEBUG
enum AmpThreadLookupChecks {
    static func run() {
        assert(AmpThreadLookup.query(repo: "acme/widgets", number: 94) == "pr:94 repo:github.com/acme/widgets",
               "builds the documented query DSL string")

        assert(AmpThreadLookup.parse(Data("not json".utf8)).isEmpty, "unparseable JSON is no matches, not a crash")
        assert(AmpThreadLookup.parse(Data("[]".utf8)).isEmpty, "an empty array is no matches")
        assert(AmpThreadLookup.pick([]) == nil, "nothing to pick from an empty array")

        let onlyJSON = Data("""
        [{"id":"T-1","title":"Only one","updatedAt":"2026-12-03T10:00:00.000Z"}]
        """.utf8)
        let only = AmpThreadLookup.parse(onlyJSON)
        assert(only.count == 1 && only[0].id == "T-1", "parses a single-entry array")
        assert(AmpThreadLookup.pick(only)?.id == "T-1", "picks the only match")

        let severalJSON = Data("""
        [
          {"id":"T-older","title":"Opened the PR","updatedAt":"2026-12-01T08:00:00.000Z"},
          {"id":"T-newer","title":"Still iterating on it","updatedAt":"2026-12-03T10:43:11.164Z"},
          {"title":"No id, skipped"}
        ]
        """.utf8)
        let several = AmpThreadLookup.parse(severalJSON)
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
        assert(AmpThreadLookup.pick(AmpThreadLookup.parse(reversedJSON))?.id == "T-newer",
               "picks by timestamp, not by array position")

        let sampleMatch = AmpThreadLookup.Match(id: "T-1", title: "x", updatedAt: Date(timeIntervalSince1970: 0))
        assert(AmpThreadLookup.LookupOutcome.found(sampleMatch) == AmpThreadLookup.LookupOutcome.found(sampleMatch), "found round-trips as Equatable")
        assert(AmpThreadLookup.LookupOutcome.none != AmpThreadLookup.LookupOutcome.unavailable(reason: "x"), "none and unavailable are distinct cases — a cache must never conflate a confirmed miss with a lookup that could not answer")
        assert(AmpThreadLookup.LookupOutcome.unavailable(reason: "a") != AmpThreadLookup.LookupOutcome.unavailable(reason: "b"), "the reason is part of equality, so a changed diagnostic reads as a changed outcome")

        print("AMP THREAD LOOKUP CHECKS OK")
    }
}
#endif
