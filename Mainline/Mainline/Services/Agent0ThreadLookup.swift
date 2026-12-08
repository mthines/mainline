import Foundation

/// Pure: finds the Agent0 thread that opened a PR. Agent0 signs the PRs it opens with a
/// footer — `🤖 Opened by [Agent0](https://app.dash0.com/goto/agent0?thread_id=<uuid>&dataset=default)`
/// — so the PR body itself names the thread, whatever machine or sandbox it ran on. That
/// makes it the Agent0 counterpart of `AmpThreadLookup`; `Agent0ThreadCache` (impure shell,
/// same directory) fetches the bodies and caches the result. See docs/agents.md § Session reuse.
enum Agent0ThreadLookup {
    /// Only the production host: the default `agent0` harness `resumeCommand` points there, and
    /// a thread id from another stack would not resolve on it.
    static let host = "app.dash0.com"
    static let path = "/goto/agent0"

    /// The thread id in the LAST Agent0 link of a PR description (the latest signature wins when a
    /// later thread re-signed it), or nil. Requires a UUID `thread_id` so a stray or malformed link
    /// never becomes a resume target.
    static func threadId(inBody body: String) -> String? {
        let text = body.replacingOccurrences(of: "&amp;", with: "&")
        guard let regex = try? NSRegularExpression(
            pattern: #"https://app\.dash0\.com/goto/agent0\?[^\s)>\]"'<]+"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range).reversed() {
            guard let r = Range(match.range, in: text),
                  let comps = URLComponents(string: String(text[r])),
                  comps.host == host, comps.path == path,
                  let id = comps.queryItems?.first(where: { $0.name == "thread_id" })?.value,
                  UUID(uuidString: id) != nil else { continue }
            return id.lowercased()
        }
        return nil
    }

    /// The open PRs worth warming: Your PRs (the same set `AmpThreadLookup` warms), minus those
    /// whose cached answer is still current (`cached` maps nodeId → the `updatedAt` it was read at).
    static func prefetchTargets(for prs: [PRSnapshot], myLogin: String,
                                committedPlacement: CommittedPRPlacement,
                                cached: [String: String]) -> [PRSnapshot] {
        guard !myLogin.isEmpty else { return [] }
        return prs.filter {
            $0.state == "open"
                && $0.inboxRole(myLogin: myLogin, committedPlacement: committedPlacement) == .yourPRs
                && cached[$0.nodeId] != $0.updatedAt
        }
    }
}

#if DEBUG
enum Agent0ThreadLookupChecks {
    static func run() {
        let id = "0e78ee23-6aad-4100-baea-6d774e5125b2"
        let footer = "---\n🤖 Opened by [Agent0](https://app.dash0.com/goto/agent0?thread_id=\(id)&dataset=default)"
        assert(Agent0ThreadLookup.threadId(inBody: "## Summary\nx\n\n\(footer)\n\n## Rollout") == id)
        assert(Agent0ThreadLookup.threadId(inBody: "\(footer)\n\(footer)") == id, "a repeated footer is one thread")
        let later = "e6f1f6f2-1111-4222-8333-444455556666"
        assert(Agent0ThreadLookup.threadId(inBody: footer + "\n[Agent0](https://app.dash0.com/goto/agent0?thread_id=\(later))") == later,
               "the last link wins")
        assert(Agent0ThreadLookup.threadId(inBody: "https://app.dash0.com/goto/agent0?dataset=default&amp;thread_id=\(id)") == id,
               "html-escaped ampersands and parameter order")
        assert(Agent0ThreadLookup.threadId(inBody: "https://app.dash0-dev.com/goto/agent0?thread_id=\(id)") == nil, "other stacks are not offered")
        assert(Agent0ThreadLookup.threadId(inBody: "https://app.dash0.com/goto/agent0?thread_id=not-a-uuid") == nil)
        assert(Agent0ThreadLookup.threadId(inBody: "https://app.dash0.com/goto/agent0?auto_submit=true&initial_prompt=hi") == nil)
        assert(Agent0ThreadLookup.threadId(inBody: "https://evil.example/https://app.dash0.com/goto/agentX?thread_id=\(id)") == nil)
        assert(Agent0ThreadLookup.threadId(inBody: "") == nil)
        print("AGENT0 THREAD LOOKUP OK")
    }
}
#endif
