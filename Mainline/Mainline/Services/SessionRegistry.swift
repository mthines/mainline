import Foundation

/// Which session (recorded by a capture hook outside Mainline) created a PR, so a later
/// prompt on that PR can resume it instead of starting fresh. See `docs/agents.md` § Session
/// reuse and `hooks/README.md` for the Claude Code / Amp capture hooks that write this file.
///
/// Pure value type; `SessionRegistryStore` (below) owns the file. Mirrors `HookRunLedger`
/// (`PRHookEngine.swift`): same `.config/mainline` directory, same cap-and-evict-oldest shape.
struct SessionRegistry: Codable, Equatable {
    struct Entry: Codable, Equatable {
        /// `"claude"` or `"amp"` — also the harness key `PromptConfig.harnesses` looks up to
        /// resume with (see `HarnessConfig.resumeCommand`).
        var agent: String
        var sessionId: String
        var recordedAt: Date
    }

    var version: Int = 1
    private(set) var sessions: [String: Entry] = [:]

    /// Caps the file size; a capture hook fires for every PR anyone creates, forever.
    static let maxEntries = 500

    /// `"owner/repo#number"`, matching how a capture hook can see a PR (it only has the URL
    /// `gh pr create` prints, never Mainline's internal nodeId). Case-insensitive on
    /// `owner/repo` — GitHub repo names are case-insensitive, and capture hooks across
    /// different shells may not agree on case.
    static func key(repo: String, number: Int) -> String { "\(repo.lowercased())#\(number)" }

    /// The session recorded for this PR, if any.
    func entry(repo: String, number: Int) -> Entry? { sessions[Self.key(repo: repo, number: number)] }

    /// Records (or overwrites) the session for a PR; the newest capture wins. Evicts the
    /// oldest entries (by `recordedAt`) once over `maxEntries`.
    mutating func record(repo: String, number: Int, agent: String, sessionId: String, now: Date = Date()) {
        sessions[Self.key(repo: repo, number: number)] = Entry(agent: agent, sessionId: sessionId, recordedAt: now)
        if sessions.count > Self.maxEntries {
            let drop = sessions.sorted { $0.value.recordedAt < $1.value.recordedAt }
                .prefix(sessions.count - Self.maxEntries).map(\.key)
            for k in drop { sessions.removeValue(forKey: k) }
        }
    }
}

/// Impure shell: loads and saves `~/.config/mainline/sessions.json`. Capture hooks (outside
/// this app) write the same file directly (atomically: temp file + rename), so this is read
/// fresh at each use rather than cached or polled — it has no UI to keep live.
extension SessionRegistry {
    static var fileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/mainline/sessions.json")
    }

    static func load() -> SessionRegistry {
        guard let data = try? Data(contentsOf: fileURL),
              let registry = try? JSONDecoder.sessionRegistry.decode(SessionRegistry.self, from: data) else {
            return SessionRegistry()
        }
        return registry
    }

    func save() {
        guard let data = try? JSONEncoder.sessionRegistry.encode(self) else { return }
        try? FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

private extension JSONDecoder {
    static let sessionRegistry: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

private extension JSONEncoder {
    static let sessionRegistry: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

#if DEBUG
enum SessionRegistryChecks {
    static func run() {
        var registry = SessionRegistry()
        assert(registry.entry(repo: "Acme/Widgets", number: 7) == nil, "starts empty")

        registry.record(repo: "acme/widgets", number: 7, agent: "claude", sessionId: "abc-123",
                        now: Date(timeIntervalSince1970: 1))
        let found = registry.entry(repo: "Acme/Widgets", number: 7)
        assert(found?.agent == "claude" && found?.sessionId == "abc-123", "records and reads back, case-insensitively on repo")

        registry.record(repo: "acme/widgets", number: 7, agent: "amp", sessionId: "T-9",
                        now: Date(timeIntervalSince1970: 2))
        assert(registry.entry(repo: "acme/widgets", number: 7)?.sessionId == "T-9", "a later capture overwrites the earlier one")

        registry.record(repo: "acme/other", number: 7, agent: "claude", sessionId: "zzz",
                        now: Date(timeIntervalSince1970: 3))
        assert(registry.entry(repo: "acme/widgets", number: 7)?.sessionId == "T-9", "a different repo does not collide")

        var big = SessionRegistry()
        for i in 0..<(SessionRegistry.maxEntries + 10) {
            big.record(repo: "acme/widgets", number: i, agent: "claude", sessionId: "s\(i)",
                      now: Date(timeIntervalSince1970: Double(i)))
        }
        assert(big.sessions.count == SessionRegistry.maxEntries, "caps at maxEntries")
        assert(big.entry(repo: "acme/widgets", number: 0) == nil, "drops the oldest entry")
        assert(big.entry(repo: "acme/widgets", number: SessionRegistry.maxEntries + 9) != nil, "keeps the newest entry")

        let round = try? JSONDecoder.sessionRegistryForTest.decode(SessionRegistry.self, from: JSONEncoder.sessionRegistryForTest.encode(registry))
        assert(round == registry, "round-trips through JSON")

        print("SESSION REGISTRY CHECKS OK")
    }
}

private extension JSONDecoder {
    static let sessionRegistryForTest: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

private extension JSONEncoder {
    static let sessionRegistryForTest: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
#endif
