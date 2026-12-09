import Foundation
import Combine

/// Reads the Agent0 thread link out of PR descriptions (`Agent0ThreadLookup`) and caches it per
/// PR, so the Run Prompt picker can offer "Continue session" for a PR Agent0 opened.
///
/// Prefetches like `AmpThreadLookupCache`: `PRManager` warms Your PRs while the panel is open,
/// and the picker asks for its own PR on open. Bodies come from one batched `nodes(ids:)` request,
/// and an entry is keyed by the PR's `updatedAt` (editing the description bumps it), so a steady
/// poll re-fetches nothing. A failed fetch is not cached — it retries on the next request.
@MainActor
final class Agent0ThreadCache: ObservableObject {
    static let shared = Agent0ThreadCache()

    /// nodeId → (`updatedAt` it was read at, thread id or nil for "no Agent0 link").
    @Published private var entries: [String: (updatedAt: String, threadId: String?)] = [:]
    private var inFlight = Set<String>()
    private var lookups: [String: [CheckedContinuation<String?, Never>]] = [:]
    private var client: GitHubClient?

    func configure(client: GitHubClient) { self.client = client }

    /// The thread that opened `pr`, from the last read of its description. Shown while a newer read
    /// is in flight; nil when there is no link or it has not been read yet.
    func threadId(for pr: PRSnapshot) -> String? { entries[pr.nodeId]?.threadId }

    /// nodeId → `updatedAt` for `Agent0ThreadLookup.prefetchTargets`.
    var cachedVersions: [String: String] { entries.mapValues(\.updatedAt) }

    func lookup(_ pr: PRSnapshot) async -> String? {
        load([pr])
        guard inFlight.contains(pr.nodeId) else { return threadId(for: pr) }
        return await withCheckedContinuation { continuation in
            lookups[pr.nodeId, default: []].append(continuation)
        }
    }

    /// Reads the descriptions of `prs` not already current. Safe to call on every poll or picker open.
    func load(_ prs: [PRSnapshot]) {
        guard let client else { return }
        let stale = prs.filter { entries[$0.nodeId]?.updatedAt != $0.updatedAt && !inFlight.contains($0.nodeId) }
        guard !stale.isEmpty else { return }
        inFlight.formUnion(stale.map(\.nodeId))
        Task { [weak self] in
            var bodies: [String: String] = [:]
            if let token = await KeychainHelper.loadToken(), !token.isEmpty {
                bodies = (try? await client.fetchPRBodies(nodeIds: stale.map(\.nodeId), token: token)) ?? [:]
            }
            guard let self else { return }
            for pr in stale {
                self.inFlight.remove(pr.nodeId)
                // A PR missing from the answer (failed request, unresolvable node) stays uncached.
                if let body = bodies[pr.nodeId] {
                    self.entries[pr.nodeId] = (pr.updatedAt, Agent0ThreadLookup.threadId(inBody: body))
                }
                for continuation in self.lookups.removeValue(forKey: pr.nodeId) ?? [] {
                    continuation.resume(returning: self.threadId(for: pr))
                }
            }
        }
    }
}
