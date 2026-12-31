import Foundation

// MARK: - Error Types

enum GitHubAPIError: Error, LocalizedError {
    case unauthorized
    case rateLimited(retryAfter: Int)   // seconds
    case notModified                    // 304 — no changes
    case cancelled                      // request cancelled (popover closed) — benign
    case serverError(Int)               // 5xx — transient GitHub server error; retry next poll
    case networkError(URLError)
    case decodingError(Error)
    case unknown(Int)                   // HTTP status code
    case actionFailed(String)           // GraphQL top-level errors on a mutation (HTTP 200, data:null)

    var errorDescription: String? {
        switch self {
        case .actionFailed(let message):
            return message
        case .unauthorized:
            return "GitHub token is invalid or expired."
        case .rateLimited(let seconds):
            let at = RateLimitClassifier.clockLabel(Date().addingTimeInterval(TimeInterval(seconds)))
            return "GitHub rate limit reached — resumes at \(at)."
        case .notModified:
            return "No changes since last poll."
        case .cancelled:
            return "Request cancelled."
        case .serverError(let code):
            return "GitHub server error (\(code)) — will retry."
        case .networkError(let err):
            return "Network error: \(err.localizedDescription)"
        case .decodingError(let err):
            return "Failed to decode GitHub response: \(err.localizedDescription)"
        case .unknown(let code):
            return "Unexpected HTTP status: \(code)"
        }
    }
}

// MARK: - Merge Method

/// The resolved GraphQL `PullRequestMergeMethod` actually sent to GitHub.
/// Distinct from `MergeMethodPreference` (the user's setting, which includes `.auto`).
enum GitHubMergeMethod {
    case merge
    case squash
    case rebase

    /// The GraphQL enum literal (`PullRequestMergeMethod`) sent as the `$method` variable.
    var graphQLValue: String {
        switch self {
        case .merge:  return "MERGE"
        case .squash: return "SQUASH"
        case .rebase: return "REBASE"
        }
    }
}

// MARK: - GraphQL Response Models (private to this file)

private struct GraphQLResponse: Decodable {
    let data: GraphQLData?
    let errors: [GraphQLError]?
}

private struct GraphQLError: Decodable {
    let message: String
    let type: String?
}

private extension Array where Element == GraphQLError {
    /// GitHub reports a bad, expired or under-scoped token as a FORBIDDEN error at
    /// HTTP 200, so every query maps it onto `.unauthorized`.
    var containsForbidden: Bool {
        contains { ($0.type ?? "").uppercased().contains("FORBIDDEN") }
    }
}

private struct GraphQLData: Decodable {
    let search: GraphQLSearch
}

/// Response envelope for the single-PR fetch (`repository { pullRequest }`).
/// Reuses `GraphQLNode` for the PR itself so it flows through `makeSnapshot`.
private struct GraphQLSinglePRResponse: Decodable {
    let data: GraphQLSinglePRData?
    let errors: [GraphQLError]?
}

private struct GraphQLSinglePRData: Decodable {
    let repository: GraphQLSinglePRRepository?
}

private struct GraphQLSinglePRRepository: Decodable {
    let pullRequest: GraphQLNode?
}

/// Response envelope for the fetch-by-node-id query (`node(id:) { ... }`).
private struct GraphQLNodeByIdResponse: Decodable {
    let data: GraphQLNodeByIdData?
    let errors: [GraphQLError]?
}

private struct GraphQLNodeByIdData: Decodable {
    let node: GraphQLNode?
}

/// Response for the light committed-PR candidate search: just enough per node
/// to decide `viewerIsCommitter`.
private struct GraphQLCommittedCandidatesResponse: Decodable {
    struct Body: Decodable { let search: Search }
    struct Search: Decodable {
        let pageInfo: PageInfo?
        let nodes: [Node]
    }
    struct PageInfo: Decodable {
        let hasNextPage: Bool
        let endCursor: String?
    }
    struct Node: Decodable {
        let id: String?
        let commitAuthors: GraphQLCommitAuthors?
    }
    let data: Body?
    let errors: [GraphQLError]?
}

/// Response for `nodes(ids:)` with the full PR selection. An id GitHub can no
/// longer resolve comes back as a `null` entry plus a NOT_FOUND error.
private struct GraphQLNodesResponse: Decodable {
    struct Body: Decodable { let nodes: [GraphQLNode?] }
    let data: Body?
    let errors: [GraphQLError]?
}

/// Response for `nodes(ids:) { id state }`.
private struct GraphQLNodeStatesResponse: Decodable {
    struct Body: Decodable { let nodes: [Node?] }
    struct Node: Decodable {
        let id: String?
        let state: String?   // OPEN | CLOSED | MERGED
    }
    let data: Body?
    let errors: [GraphQLError]?
}

private struct GraphQLCountsResponse: Decodable {
    /// Keyed by alias; `rateLimit` decodes here too, with no `issueCount`.
    struct Count: Decodable { let issueCount: Int? }
    let data: [String: Count?]?
    let errors: [GraphQLError]?
}

private struct GraphQLNodeBodiesResponse: Decodable {
    struct Body: Decodable { let nodes: [Node?] }
    struct Node: Decodable {
        let id: String?
        let body: String?
    }
    let data: Body?
    let errors: [GraphQLError]?
}

private struct GraphQLSearch: Decodable {
    let nodes: [GraphQLNode]
}

/// A search node. Non-PR results decode to all-nil (we filter them out).
private struct GraphQLNode: Decodable {
    let id: String?
    let number: Int?
    let title: String?
    let url: String?
    let isDraft: Bool?
    let merged: Bool?
    let closed: Bool?
    let state: String?           // OPEN | CLOSED | MERGED
    let reviewDecision: String?  // APPROVED | CHANGES_REQUESTED | REVIEW_REQUIRED | null
    let updatedAt: String?
    let author: GraphQLActor?
    let repository: GraphQLRepository?
    let comments: GraphQLCountWithAuthors?
    let reviews: GraphQLCountWithAuthors?
    let commits: GraphQLCommits?
    // Triage Cockpit additions
    let mergeable: String?       // MERGEABLE | CONFLICTING | UNKNOWN
    let headRefName: String?
    let baseRefName: String?
    let additions: Int?
    let deletions: Int?
    let reviewRequests: GraphQLReviewRequests?
    let reviewThreads: GraphQLReviewThreads?
    let labels: GraphQLLabels?
    let isInMergeQueue: Bool?
    let mergeQueueEntry: GraphQLMergeQueueEntry?
    let latestReviews: GraphQLLatestReviews?
    let latestOpinionatedReviews: GraphQLLatestReviews?   // excludes comment-only reviews
    let commitAuthors: GraphQLCommitAuthors?
}

/// The PR's first commits' authors (incl. `Co-authored-by` trailers GitHub maps
/// to users), aliased as `commitAuthors` so it doesn't collide with the
/// `commits(last: 1)` CI-rollup selection. Used to derive `viewerIsCommitter`.
private struct GraphQLCommitAuthors: Decodable {
    struct CommitNode: Decodable { let commit: Commit? }
    struct Commit: Decodable { let authors: Authors? }
    struct Authors: Decodable { let nodes: [Author] }
    struct Author: Decodable { let user: User? }
    struct User: Decodable { let login: String? }
    let nodes: [CommitNode]

    /// Every GitHub-linked commit-author login (unlinked git identities have no user).
    var logins: [String] {
        nodes.flatMap { $0.commit?.authors?.nodes ?? [] }.compactMap { $0.user?.login }
    }
}

/// The most recent review per author, from `latestReviews`. Used to determine
/// whether the authenticated viewer's own latest review is an approval.
private struct GraphQLLatestReviews: Decodable {
    let nodes: [GraphQLLatestReviewNode]
}

private struct GraphQLLatestReviewNode: Decodable {
    let state: String?               // APPROVED | CHANGES_REQUESTED | COMMENTED | ...
    let author: GraphQLTypedActor?
}

private struct GraphQLReviewThreads: Decodable {
    let nodes: [GraphQLReviewThreadNode]
}

private struct GraphQLReviewThreadNode: Decodable {
    let isResolved: Bool?
}

private struct GraphQLReviewRequests: Decodable {
    let nodes: [GraphQLReviewRequestNode]
}

private struct GraphQLReviewRequestNode: Decodable {
    let requestedReviewer: GraphQLRequestedReviewer?
}

/// A requested reviewer is either a User (has `login`) or a Team (has `slug`/`name`).
/// GraphQL inline fragments populate whichever applies.
private struct GraphQLRequestedReviewer: Decodable {
    let login: String?  // ... on User
    let slug: String?   // ... on Team
    let name: String?   // ... on Team
}

/// Response model for REST `/repos/{owner}/{repo}/issues/{number}/comments`.
/// Only the fields needed to find the preview-deployment comment and its body.
private struct IssueComment: Decodable {
    struct User: Decodable { let login: String? }
    let user: User?
    let body: String?
}

/// Response model for REST `/repos/{owner}/{repo}/pulls/{number}/files`.
struct PRFile: Decodable {
    let filename: String
    let additions: Int
    let deletions: Int
    /// GitHub file status: "added" | "modified" | "removed" | "renamed" | "changed".
    var status: String? = nil
}

/// PR author actor — now carries `__typename` so we can detect Bot authors
/// the same way review/comment authors are detected. The `CodingKeys` alias
/// maps the GraphQL `__typename` wire name.
private struct GraphQLActor: Decodable {
    let typename: String?
    let login: String?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case login
    }
}

/// `mergeQueueEntry { state position }` — non-null only while the PR sits in a merge queue.
private struct GraphQLMergeQueueEntry: Decodable {
    let state: String?
    let position: Int?
}

/// Labels container decoded from `labels(first: 10) { nodes { name } }`.
private struct GraphQLLabels: Decodable {
    struct LabelNode: Decodable { let name: String? }
    let nodes: [LabelNode]
}

private struct GraphQLRepository: Decodable {
    let nameWithOwner: String
    let mergeCommitAllowed: Bool?
    let squashMergeAllowed: Bool?
    let rebaseMergeAllowed: Bool?
}

private struct GraphQLCount: Decodable {
    let totalCount: Int
}

/// Count plus the latest node's author, used to detect whether the most recent
/// comment/review was authored by a bot. `nodes` is fetched with `last: 1`.
private struct GraphQLCountWithAuthors: Decodable {
    let totalCount: Int
    let nodes: [GraphQLAuthoredNode]?
}

private struct GraphQLAuthoredNode: Decodable {
    let author: GraphQLTypedActor?
}

/// An actor carrying its GraphQL `__typename` (e.g. "Bot", "User") and login.
/// GitHub returns `__typename == "Bot"` for GitHub App / bot authors; app
/// committers also carry a login ending in `[bot]`.
private struct GraphQLTypedActor: Decodable {
    let typename: String?
    let login: String?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case login
    }
}

private struct GraphQLCommits: Decodable {
    let nodes: [GraphQLCommitNode]
}

private struct GraphQLCommitNode: Decodable {
    let commit: GraphQLCommit
}

private struct GraphQLCommit: Decodable {
    let oid: String?
    let statusCheckRollup: GraphQLRollup?
}

private struct GraphQLRollup: Decodable {
    let state: String  // SUCCESS | FAILURE | ERROR | PENDING | EXPECTED
    /// Only present while per-check data is requested (`CheckContexts.selection`).
    let contexts: GraphQLCheckContexts?
}

private struct GraphQLCheckContexts: Decodable {
    let nodes: [GraphQLCheckContext?]?
}

/// A `CheckRun` (name + conclusion) or a legacy `StatusContext` (context + state); the other
/// subtype's fields are absent.
private struct GraphQLCheckContext: Decodable {
    let typename: String?
    let name: String?
    let conclusion: String?
    let context: String?
    let state: String?

    enum CodingKeys: String, CodingKey {
        case typename = "__typename"
        case name, conclusion, context, state
    }

    var result: CheckResult? {
        if typename == "CheckRun", let name { return CheckResult(name: name, state: CheckContexts.state(checkRunConclusion: conclusion)) }
        if typename == "StatusContext", let context { return CheckResult(name: context, state: CheckContexts.state(statusContext: state)) }
        return nil
    }
}

/// Whether requests carry the per-check selection. Set once per poll by `PRPoller` from the
/// hook templates (whether a check hook exists); read from background request builders, hence the lock.
enum CheckContextsGate {
    private static let lock = NSLock()
    private static var on = false

    static var enabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return on }
        set { lock.lock(); defer { lock.unlock() }; on = newValue }
    }
}

// MARK: - GitHubClient

final class GitHubClient {
    private let session: URLSession
    private let settings: MainlineSettings

    init(settings: MainlineSettings = .shared) {
        self.settings = settings
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest  = 30
        config.timeoutIntervalForResource = 60
        self.session = URLSession(configuration: config)
    }

    // MARK: - Search PRs (GraphQL)

    /// Page size for the open-PR search. GitHub aborts a GraphQL request that
    /// exceeds its server-side time budget with a 5xx, and this document fans out
    /// per node (labels, comments, reviews, reviewRequests, reviewThreads, commits),
    /// so a full 100-node page sits right at that budget on large review queues.
    static let searchPageSize = 100

    /// Reduced page size used for the single retry after a 5xx. Halving the fan-out
    /// roughly halves the server-side work, so the retry usually completes inside
    /// the budget that the full-size request blew.
    static let searchPageSizeDegraded = 50

    /// Delay before the post-5xx retry, in nanoseconds.
    private static let searchRetryDelayNanos: UInt64 = 750_000_000

    /// Search for PRs matching `query` and tag the results with `tab`.
    /// GraphQL returns review decision + CI rollup in a single round trip, so
    /// no per-PR check-runs fan-out is needed.
    /// Throws `.notModified` if the server returned 304 (ETag unchanged).
    ///
    /// A 5xx is retried ONCE at `searchPageSizeDegraded` before being rethrown: the
    /// 5xx on this endpoint is overwhelmingly a server-side timeout on an expensive
    /// query, not an outage, so a smaller page is far more likely to succeed than an
    /// identical retry. Every other error (401, 304, rate limit, cancellation)
    /// propagates unchanged on the first attempt — only `.serverError` retries.
    ///
    /// `degraded` is true when the snapshots come from that reduced-page retry. It is
    /// load-bearing, not diagnostic: a half-size page is a SUBSET of the tab, and
    /// `PRStateStore.update` rebuilds its baseline from exactly the array it is
    /// handed, so a caller that treats a degraded page as the whole tab silently
    /// forgets every PR the smaller page cut off — and re-notifies for all of them as
    /// `.newPR` on the next full-size poll. Callers must carry the missing PRs
    /// forward instead (see `PRPoller.poll`).
    ///
    /// The first-attempt 5xx is COUNTED even when the retry rescues the poll
    /// (`TelemetryService.recordPollServerErrorRecovered`). It used to vanish: the
    /// poller only records an error when the whole poll throws, so a rescued attempt
    /// left `mainline.poll.errors` at zero while a fifth of reviewer polls were
    /// timing out. A failure the caller recovers from is still a failure that
    /// happened, and it is the leading indicator for the degraded-page path.
    func searchPRs(
        query: String,
        token: String,
        tab: ReviewTab,
        telemetryQueryType: String
    ) async throws -> (snapshots: [PRSnapshot], etag: String?, degraded: Bool) {
        do {
            let (snapshots, etag) = try await runSearch(
                query: query,
                token: token,
                tab: tab,
                first: Self.searchPageSize,
                etagPrefix: "graphql.search"
            )
            return (snapshots, etag, false)
        } catch GitHubAPIError.serverError(let code) {
            try await Task.sleep(nanoseconds: Self.searchRetryDelayNanos)
            let (snapshots, etag) = try await runSearch(
                query: query,
                token: token,
                tab: tab,
                first: Self.searchPageSizeDegraded,
                etagPrefix: "graphql.search"
            )
            // Only after the retry SUCCEEDS — if it throws too, the poller records a
            // terminal failure for this cycle and counting here as well would
            // double-count one poll as two errors.
            TelemetryService.shared.recordPollServerErrorRecovered(
                queryType: telemetryQueryType,
                statusCode: code
            )
            return (snapshots, etag, true)
        }
    }

    /// The viewer's open PRs among those `committedPRQuery` returns — PRs a bot
    /// opened that carry the viewer's commits — in TWO requests: a light search for
    /// candidate ids (`committedCandidatesQueryDocument`), then the full selection
    /// for only the viewer's ones (`prNodesQueryDocument`).
    ///
    /// One request with the full selection used to time out: the search returns
    /// every PR the bot opened for ANYONE (well over 100 for a busy org bot), and
    /// the heavy fan-out on all of them sat past GitHub's budget, so nearly every
    /// poll fell back to the half-size retry. That degraded page made the poller
    /// carry the bot's previous PRs forward indefinitely — including ones that had
    /// since merged, which an `is:open` search can never return to clear them.
    ///
    /// `degraded` keeps `searchPRs`' contract: true when the candidate search only
    /// got the reduced-page retry through, stopped at `committedSearchMaxPages`
    /// with results unread, or when some candidate could not be fetched in step 2. Either way the result is a subset and the caller must
    /// carry the missing PRs forward. No ETag: this endpoint is POST-only GraphQL.
    func searchCommittedPRs(
        query: String,
        token: String,
        tab: ReviewTab,
        telemetryQueryType: String
    ) async throws -> (snapshots: [PRSnapshot], degraded: Bool) {
        let myLogin = settings.githubUsername.lowercased()
        var degraded = false
        let candidates: (ids: [String], complete: Bool)
        do {
            candidates = try await committedCandidateIds(query: query, first: Self.searchPageSize, myLogin: myLogin, token: token)
        } catch GitHubAPIError.serverError(let code) {
            try await Task.sleep(nanoseconds: Self.searchRetryDelayNanos)
            candidates = try await committedCandidateIds(query: query, first: Self.searchPageSizeDegraded, myLogin: myLogin, token: token)
            TelemetryService.shared.recordPollServerErrorRecovered(
                queryType: telemetryQueryType,
                statusCode: code
            )
            degraded = true
        }
        // Results left unread past the page cap are a subset, exactly like a
        // degraded page: the caller must carry the rest forward, not drop them.
        if !candidates.complete { degraded = true }
        let ids = candidates.ids
        guard !ids.isEmpty else { return ([], degraded) }

        var snapshots: [PRSnapshot] = []
        for chunk in Self.chunked(ids, size: Self.nodesPerRequest) {
            let data = try await postGraphQL(Self.prNodesQueryDocument, variables: ["ids": chunk], token: token)
            let decoded = try decodeGraphQL(GraphQLNodesResponse.self, from: data)
            if let errors = decoded.errors, !errors.isEmpty {
                if errors.containsForbidden {
                    throw GitHubAPIError.unauthorized
                }
                // A partial answer (e.g. one id NOT_FOUND) is still an answer —
                // but it is not the whole set.
                degraded = true
            }
            guard let nodes = decoded.data?.nodes else { throw GitHubAPIError.unknown(200) }
            snapshots += nodes.compactMap { node in
                node.flatMap { Self.makeSnapshot(from: $0, tab: tab, myLogin: myLogin) }
            }
        }
        return (snapshots, degraded)
    }

    /// Step 1 of `searchCommittedPRs`: node ids of the search results the viewer
    /// committed to, in result order, paging through up to
    /// `committedSearchMaxPages` pages. `complete` is false when results were
    /// left unread at the cap.
    private func committedCandidateIds(
        query: String,
        first: Int,
        myLogin: String,
        token: String
    ) async throws -> (ids: [String], complete: Bool) {
        var ids: [String] = []
        var cursor: String?
        for _ in 0..<Self.committedSearchMaxPages {
            var variables: [String: Any] = ["q": query, "first": first]
            if let cursor { variables["after"] = cursor }
            let data = try await postGraphQL(Self.committedCandidatesQueryDocument, variables: variables, token: token)
            let decoded = try decodeGraphQL(GraphQLCommittedCandidatesResponse.self, from: data)
            if let errors = decoded.errors, !errors.isEmpty {
                if errors.containsForbidden {
                    throw GitHubAPIError.unauthorized
                }
                throw GitHubAPIError.unknown(200)
            }
            guard let search = decoded.data?.search else { return (ids, true) }
            ids += search.nodes.compactMap { node in
                guard let id = node.id,
                      node.commitAuthors?.logins.contains(where: { PRSnapshot.loginsMatch($0, myLogin) }) == true
                else { return nil }
                return id
            }
            guard search.pageInfo?.hasNextPage == true, let next = search.pageInfo?.endCursor else {
                return (ids, true)
            }
            cursor = next
        }
        return (ids, false)
    }

    /// The current lifecycle state (`OPEN` / `CLOSED` / `MERGED`) of each PR,
    /// keyed by node id — the cheapest possible selection, used to vet PRs the
    /// poller is about to carry forward unchanged (`PRPoller.droppingFinished`).
    /// An id GitHub can't resolve is simply ABSENT from the result: "unknown" must
    /// never be read as "finished".
    func fetchPRStates(nodeIds: [String], token: String) async throws -> [String: String] {
        var states: [String: String] = [:]
        for chunk in Self.chunked(nodeIds, size: Self.nodesPerRequest) {
            let data = try await postGraphQL(Self.prStatesQueryDocument, variables: ["ids": chunk], token: token)
            let decoded = try decodeGraphQL(GraphQLNodeStatesResponse.self, from: data)
            // Per-id NOT_FOUND errors arrive alongside the data; only the data matters.
            for case let node? in decoded.data?.nodes ?? [] {
                if let id = node.id, let state = node.state { states[id] = state }
            }
        }
        return states
    }

    /// The current state (`OPEN` / `CLOSED`) of each issue, keyed by node id —
    /// used to vet issues `IssueStore` is about to carry forward after an
    /// incomplete fetch, so a closed issue doesn't linger forever. An id GitHub
    /// can't resolve is ABSENT: unknown is never read as closed.
    func fetchIssueStates(nodeIds: [String], token: String) async throws -> [String: String] {
        var states: [String: String] = [:]
        for chunk in Self.chunked(nodeIds, size: Self.nodesPerRequest) {
            let data = try await postGraphQL(Self.issueStatesQueryDocument, variables: ["ids": chunk], token: token)
            let decoded = try decodeGraphQL(GraphQLNodeStatesResponse.self, from: data)
            for case let node? in decoded.data?.nodes ?? [] {
                if let id = node.id, let state = node.state { states[id] = state }
            }
        }
        return states
    }

    /// The description of each PR, keyed by node id, in one `nodes(ids:)` request per chunk —
    /// what `Agent0ThreadCache` reads the Agent0 thread link from. Not part of `prNodeFields`:
    /// a body can be tens of KB and the 100-PR search must stay light. An id GitHub can't
    /// resolve is ABSENT (unknown, not empty).
    func fetchPRBodies(nodeIds: [String], token: String) async throws -> [String: String] {
        var bodies: [String: String] = [:]
        for chunk in Self.chunked(nodeIds, size: Self.nodesPerRequest) {
            let data = try await postGraphQL(Self.prBodiesQueryDocument, variables: ["ids": chunk], token: token)
            let decoded = try decodeGraphQL(GraphQLNodeBodiesResponse.self, from: data)
            for case let node? in decoded.data?.nodes ?? [] {
                if let id = node.id { bodies[id] = node.body ?? "" }
            }
        }
        return bodies
    }

    /// The `issueCount` of each search, in order — the Analytics tab's only data source.
    /// Searches go out as aliased fields, `countsPerRequest` per request (one request with
    /// ~90 of them timed out with a 502), and the requests run concurrently.
    func searchCounts(_ queries: [String], token: String) async throws -> [Int] {
        let chunks = Self.chunked(queries, size: Self.countsPerRequest)
        let results = try await withThrowingTaskGroup(of: (Int, [Int]).self) { group in
            for (index, chunk) in chunks.enumerated() {
                group.addTask { (index, try await self.searchCountsRequest(chunk, token: token)) }
            }
            var byChunk: [Int: [Int]] = [:]
            for try await (index, counts) in group { byChunk[index] = counts }
            return byChunk
        }
        return chunks.indices.flatMap { results[$0] ?? [] }
    }

    private func searchCountsRequest(_ chunk: [String], token: String) async throws -> [Int] {
        let aliases = chunk.indices.map { "q\($0)" }
        let document = "query(\(aliases.map { "$\($0): String!" }.joined(separator: ", "))) {\n  rateLimit { cost }\n"
            + aliases.map { "  \($0): search(type: ISSUE, query: $\($0), first: 0) { issueCount }\n" }.joined()
            + "}"
        let data = try await postGraphQL(document, variables: Dictionary(uniqueKeysWithValues: zip(aliases, chunk)), token: token)
        let decoded = try decodeGraphQL(GraphQLCountsResponse.self, from: data)
        if decoded.errors?.containsForbidden == true { throw GitHubAPIError.unauthorized }
        return try aliases.map { alias in
            guard let count = decoded.data?[alias]??.issueCount else {
                throw GitHubAPIError.actionFailed(decoded.errors?.first?.message ?? "GitHub returned no count.")
            }
            return count
        }
    }

    private static let countsPerRequest = 20

    private static let prBodiesQueryDocument = """
    query($ids: [ID!]!) {
      rateLimit { cost }
      nodes(ids: $ids) {
        ... on PullRequest { id body }
      }
    }
    """

    private static func chunked(_ ids: [String], size: Int) -> [[String]] {
        stride(from: 0, to: ids.count, by: size).map { Array(ids[$0..<min($0 + size, ids.count)]) }
    }

    /// POSTs a GraphQL query and returns the body of a 200, mapping transport and
    /// HTTP failures onto `GitHubAPIError` the way every query here does. GraphQL
    /// `errors` are left to the caller — whether they are fatal depends on the query.
    private func postGraphQL(_ document: String, variables: [String: Any], token: String) async throws -> Data {
        guard let url = URL(string: "https://api.github.com/graphql"),
              let body = try? JSONSerialization.data(withJSONObject: ["query": document, "variables": variables])
        else {
            throw GitHubAPIError.unknown(0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.unknown(0) }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200:       return data
        case 401:       throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:        throw GitHubAPIError.unknown(http.statusCode)
        }
    }

    private func decodeGraphQL<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }
    }

    /// Shared GraphQL search executor backing both `searchPRs` (open, first: 100)
    /// and `searchDonePRs` (completed, first: 30). `etagPrefix` keeps the two
    /// caches distinct so an open 304 can't suppress a Done fetch (and vice versa).
    private func runSearch(
        query: String,
        token: String,
        tab: ReviewTab,
        first: Int,
        etagPrefix: String,
        sendETag: Bool = true
    ) async throws -> (snapshots: [PRSnapshot], etag: String?) {
        guard let url = URL(string: "https://api.github.com/graphql") else {
            throw GitHubAPIError.unknown(0)
        }

        let gql = Self.searchQueryDocument
        let variables: [String: Any] = ["q": query, "first": first]
        let bodyDict: [String: Any] = ["query": gql, "variables": variables]
        guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else {
            throw GitHubAPIError.unknown(0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // ETag caching — keyed per prefix + tab + query + page size so the two tabs
        // (and the open vs. done fetches) never collide, and so a 304 earned by the
        // degraded retry page can't suppress the next full-size fetch.
        let etagKey = "\(etagPrefix).\(tab.rawValue).\(first).\(query)"
        // On-demand callers keep no copy of the last result, so a 304 would leave them
        // with nothing to show — they pass `sendETag: false` and always get a body.
        if sendETag, let storedEtag = settings.etag(for: etagKey) {
            request.setValue(storedEtag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.unknown(0)
        }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 304:
            throw GitHubAPIError.notModified
        case 401:
            throw GitHubAPIError.unauthorized
        case 200:
            break
        case 500...599:
            throw GitHubAPIError.serverError(http.statusCode)
        default:
            throw GitHubAPIError.unknown(http.statusCode)
        }

        if let newEtag = http.value(forHTTPHeaderField: "ETag") {
            settings.setEtag(newEtag, for: etagKey)
        }
        let newEtag = http.value(forHTTPHeaderField: "ETag")

        let decoded: GraphQLResponse
        do {
            decoded = try JSONDecoder().decode(GraphQLResponse.self, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }

        // A bad/expired token can return 200 with a top-level errors array.
        if let errors = decoded.errors, !errors.isEmpty {
            if errors.containsForbidden {
                throw GitHubAPIError.unauthorized
            }
            throw GitHubAPIError.unknown(200)
        }

        guard let nodes = decoded.data?.search.nodes else {
            return ([], newEtag)
        }

        // The authenticated user's login, used to resolve the viewer's own review
        // state (`viewerHasApproved`). Lowercased for case-insensitive matching.
        let myLogin = settings.githubUsername.lowercased()
        let snapshots: [PRSnapshot] = nodes.compactMap { node in
            Self.makeSnapshot(from: node, tab: tab, myLogin: myLogin)
        }

        return (snapshots, newEtag)
    }

    // MARK: - Fetch a single PR on demand (search by pasted URL)

    /// Fetches one PR by `owner`/`repo`/`number` for on-demand search. Returns nil
    /// when the PR doesn't exist or the node can't be mapped. No ETag caching — this
    /// is a rare, user-initiated lookup, not a poll. `tab` only tags the resulting
    /// snapshot's `tabs`; role/grouping in search mode is flat, so any value is fine.
    func fetchSinglePR(
        owner: String,
        repo: String,
        number: Int,
        tab: ReviewTab,
        token: String
    ) async throws -> PRSnapshot? {
        guard let url = URL(string: "https://api.github.com/graphql") else {
            throw GitHubAPIError.unknown(0)
        }

        let variables: [String: Any] = ["owner": owner, "name": repo, "number": number]
        let bodyDict: [String: Any] = ["query": Self.singlePRQueryDocument, "variables": variables]
        guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else {
            throw GitHubAPIError.unknown(0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.unknown(0)
        }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200:       break
        case 401:       throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:        throw GitHubAPIError.unknown(http.statusCode)
        }

        let decoded: GraphQLSinglePRResponse
        do {
            decoded = try JSONDecoder().decode(GraphQLSinglePRResponse.self, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }

        if let errors = decoded.errors, !errors.isEmpty {
            if errors.containsForbidden {
                throw GitHubAPIError.unauthorized
            }
            // A NOT_FOUND (wrong repo/number, or no access) is not an error worth
            // surfacing — treat it as "no such PR" so search just shows no result.
            return nil
        }

        guard let node = decoded.data?.repository?.pullRequest else { return nil }
        let myLogin = settings.githubUsername.lowercased()
        return Self.makeSnapshot(from: node, tab: tab, myLogin: myLogin)
    }

    /// Fetches a PINNED PR by its node id so it stays visible after dropping out of
    /// the live tab queries. Tab membership is derived from the viewer's role
    /// (author → Created, otherwise For me) so it lands in the right section; the
    /// Inbox shows both. Returns nil when the node isn't a reachable PR. No ETag —
    /// pins are few and this runs only for the missing ones.
    func fetchPRByNodeId(nodeId: String, token: String) async throws -> PRSnapshot? {
        guard let url = URL(string: "https://api.github.com/graphql") else {
            throw GitHubAPIError.unknown(0)
        }

        let variables: [String: Any] = ["id": nodeId]
        let bodyDict: [String: Any] = ["query": Self.prByNodeIdQueryDocument, "variables": variables]
        guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else {
            throw GitHubAPIError.unknown(0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else {
            throw GitHubAPIError.unknown(0)
        }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200:       break
        case 401:       throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:        throw GitHubAPIError.unknown(http.statusCode)
        }

        let decoded: GraphQLNodeByIdResponse
        do {
            decoded = try JSONDecoder().decode(GraphQLNodeByIdResponse.self, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }

        if let errors = decoded.errors, !errors.isEmpty {
            if errors.containsForbidden {
                throw GitHubAPIError.unauthorized
            }
            return nil
        }

        guard let node = decoded.data?.node else { return nil }
        let myLogin = settings.githubUsername.lowercased()
        // Derive tab membership from role so the pin renders in the correct section
        // (makeSnapshot sets `tabs = [tab]`; the Inbox shows Created + For me anyway).
        let tab: ReviewTab = PRSnapshot.loginsMatch(node.author?.login ?? "", myLogin) ? .created : .forMe
        return Self.makeSnapshot(from: node, tab: tab, myLogin: myLogin)
    }

    // MARK: - Search recently DONE PRs (merged/closed) — display-only

    /// Fetches recently completed PRs (merged OR closed-not-merged) for a tab.
    ///
    /// DISPLAY-ONLY: the caller must keep these OUT of `PRStateStore` /
    /// `PRDiffEngine` / notifications — a merged PR must never fire a "new PR"
    /// banner. The query is the tab's own author/reviewer qualifier plus
    /// `is:pr is:closed sort:updated-desc` (GitHub's `is:closed` includes merged +
    /// closed), bounded to `first: 30`. ETag is cached under a distinct per-tab key
    /// so it never collides with the open-fetch cache. Throws `.notModified` on 304
    /// so the caller can keep the prior Done set unchanged.
    func searchDonePRs(tab: ReviewTab, token: String) async throws -> (snapshots: [PRSnapshot], etag: String?) {
        let query = "\(Self.doneQualifier(for: tab)) is:pr is:closed sort:updated-desc"
        return try await runSearch(query: query, token: token, tab: tab, first: 30, etagPrefix: "graphql.done")
    }

    /// On-demand Merged / Closed lists for the deck's state menu. Runs one search per
    /// `FinishedQuery` role qualifier (authored, reviewed, still-requested), dedupes by
    /// nodeId and returns newest-first, capped at `FinishedQuery.limit`. DISPLAY-ONLY like
    /// `searchDonePRs`: callers keep it out of `PRStateStore` / diff / notifications. A failed
    /// query throws, so a partial list is never shown as if complete.
    func searchFinishedPRs(state: PRStateFilter, token: String) async throws -> [PRSnapshot] {
        // The queries are independent, so run them concurrently: each is a heavy search
        // and sequentially they made the list take tens of seconds to appear.
        let results: [[PRSnapshot]] = try await withThrowingTaskGroup(of: [PRSnapshot].self) { group in
            for query in FinishedQuery.queries(for: state) {
                group.addTask {
                    try await self.runSearch(
                        query: query, token: token, tab: .inbox, first: FinishedQuery.perQuery,
                        etagPrefix: "graphql.finished"
                    ).snapshots
                }
            }
            var out: [[PRSnapshot]] = []
            for try await r in group { out.append(r) }
            return out
        }
        var seen = Set<String>()
        var all: [PRSnapshot] = []
        for pr in results.joined() where seen.insert(pr.nodeId).inserted { all.append(pr) }
        all.sort { $0.updatedAt > $1.updatedAt }
        return Array(all.prefix(FinishedQuery.limit))
    }

    /// The user-scoped qualifier for a tab's Done query. Mirrors the open-fetch
    /// queries: `author:@me` for the Created tab, `review-requested:@me` for For me.
    private static func doneQualifier(for tab: ReviewTab) -> String {
        switch tab {
        case .created: return "author:@me"
        case .forMe:   return "review-requested:@me"
        case .inbox:   return "author:@me"   // Inbox derives from both; use author as a fallback
        case .issues, .analytics:  return "author:@me"   // No Done query; never reached
        }
    }

    // MARK: - Snapshot mapping

    private static func makeSnapshot(from node: GraphQLNode, tab: ReviewTab, myLogin: String) -> PRSnapshot? {
        // Non-PR results (issues) lack these fields — skip them.
        guard let nodeId = node.id,
              let number = node.number,
              let title = node.title,
              let url = node.url,
              let repo = node.repository?.nameWithOwner else {
            return nil
        }

        let merged = node.merged ?? false
        let closed = node.closed ?? false
        let stateRaw = (node.state ?? "OPEN").lowercased() == "open" ? "open" : "closed"

        let ciStatus = mapCIStatus(node.commits?.nodes.first?.commit.statusCheckRollup?.state)
        let decision = node.reviewDecision.flatMap { ReviewDecision(rawValue: $0) }
        let reviewCount = node.reviews?.totalCount ?? 0

        // Whether the latest comment / review was authored by a bot. When there
        // are no comments/reviews the flag is false (no bot activity to ignore).
        let lastCommentAuthor = node.comments?.nodes?.last?.author
        let lastReviewAuthor  = node.reviews?.nodes?.last?.author
        let lastCommentIsBot = PRSnapshot.isBot(typename: lastCommentAuthor?.typename,
                                                login: lastCommentAuthor?.login)
        let lastReviewIsBot  = PRSnapshot.isBot(typename: lastReviewAuthor?.typename,
                                                login: lastReviewAuthor?.login)

        let lastCommentIsViewer = PRSnapshot.loginsMatch(lastCommentAuthor?.login ?? "", myLogin)
        let lastReviewIsViewer  = PRSnapshot.loginsMatch(lastReviewAuthor?.login ?? "", myLogin)

        // Derive a coarse reviewState for diff-engine continuity and open/in-review split.
        let reviewState: ReviewState
        switch decision {
        case .approved:         reviewState = .approved
        case .changesRequested: reviewState = .changesRequested
        default:                reviewState = reviewCount > 0 ? .changesRequested : .none
        }

        // Map GraphQL mergeable enum to Bool?
        let mergeableBool: Bool?
        switch node.mergeable?.uppercased() {
        case "MERGEABLE":   mergeableBool = true
        case "CONFLICTING": mergeableBool = false
        default:            mergeableBool = nil   // UNKNOWN or missing
        }

        // Extract requested reviewer logins (User reviewers)
        let requestedReviewers: [String] = node.reviewRequests?.nodes.compactMap {
            $0.requestedReviewer?.login
        } ?? []

        // Extract requested team slugs (Team reviewers), falling back to name.
        let requestedTeams: [String] = node.reviewRequests?.nodes.compactMap {
            let reviewer = $0.requestedReviewer
            guard reviewer?.login == nil else { return nil }   // skip User reviewers
            return reviewer?.slug ?? reviewer?.name
        } ?? []

        // Count unresolved review threads (open conversations). Sampled at first:20;
        // a PR with >20 threads still surfaces as needing attention on any unresolved.
        let unresolvedThreadCount: Int = node.reviewThreads?.nodes.filter {
            $0.isResolved == false
        }.count ?? 0

        // Determine whether the PR author is a bot.
        // `PRSnapshot.isBot` uses the same logic as comment/review author detection.
        let authorTypename = node.author?.typename
        let authorLogin    = node.author?.login ?? ""
        let authorIsBot    = PRSnapshot.isBot(typename: authorTypename, login: authorLogin)
            || InboxMuteEngine.isBotLogin(authorLogin)

        // Collect label names (first 10, decoded from GraphQL).
        let labels: [String] = node.labels?.nodes.compactMap { $0.name } ?? []

        // Whether the viewer's OWN latest review is an approval. `latestReviews`
        // returns the most recent review per author; match the viewer's login
        // (case-insensitive) and check for APPROVED. Empty myLogin → false.
        let viewerHasApproved: Bool = !myLogin.isEmpty && (node.latestReviews?.nodes.contains {
            ($0.author?.login?.lowercased() == myLogin)
                && ($0.state?.uppercased() == "APPROVED")
        } ?? false)

        // Whether a reviewer other than the PR author or you has an APPROVED latest
        // review and nobody (you included) has requested changes. Badge-only fallback
        // for repos that leave `reviewDecision` null (see `PRSnapshot.approvalBadge`);
        // your own approval stays "You approved" via `viewerHasApproved`.
        // `latestOpinionatedReviews` skips comment-only reviews, so a later plain comment
        // can't hide an earlier CHANGES_REQUESTED the way it would in `latestReviews`.
        let nonAuthorReviews = (node.latestOpinionatedReviews?.nodes ?? node.latestReviews?.nodes ?? []).filter {
            !PRSnapshot.loginsMatch($0.author?.login ?? "", authorLogin)
        }
        let hasApproval: Bool = nonAuthorReviews.contains {
                $0.state?.uppercased() == "APPROVED"
                    && !PRSnapshot.loginsMatch($0.author?.login ?? "", myLogin)
            }
            && !nonAuthorReviews.contains { $0.state?.uppercased() == "CHANGES_REQUESTED" }

        // Whether the viewer authored (or co-authored) one of the sampled commits —
        // the signal that a bot-opened PR is really yours. `myLogin` is already
        // lowercased by the caller; `loginsMatch` makes the case rule explicit.
        let viewerIsCommitter: Bool = node.commitAuthors?.logins.contains {
            PRSnapshot.loginsMatch($0, myLogin)
        } ?? false

        let mergeQueueState: String? = node.mergeQueueEntry?.state ?? (node.isInMergeQueue == true ? "QUEUED" : nil)
        let commit = node.commits?.nodes.first?.commit
        let headOid: String = CheckContextsGate.enabled ? (commit?.oid ?? "") : ""
        let checkResults: [CheckResult] = CheckContexts.merged(
            commit?.statusCheckRollup?.contexts?.nodes?.compactMap { $0?.result } ?? [])
        return PRSnapshot(
            nodeId:             nodeId,
            number:             number,
            title:              title,
            htmlUrl:            url,
            repoFullName:       repo,
            isDraft:            node.isDraft ?? false,
            state:              stateRaw,
            merged:             merged,
            closed:             closed,
            reviewDecision:     decision,
            ciStatus:           ciStatus,
            reviewState:        reviewState,
            commentCount:       node.comments?.totalCount ?? 0,
            reviewCount:        reviewCount,
            lastCommentIsBot:   lastCommentIsBot,
            lastReviewIsBot:    lastReviewIsBot,
            lastCommentIsViewer: lastCommentIsViewer,
            lastReviewIsViewer: lastReviewIsViewer,
            updatedAt:          node.updatedAt ?? "",
            author:             authorLogin,
            requestedReviewers: requestedReviewers,
            requestedTeams:     requestedTeams,
            tabs:               [tab],
            mergeable:          mergeableBool,
            headRefName:        node.headRefName ?? "",
            baseRefName:        node.baseRefName ?? "",
            linesAdded:         node.additions ?? 0,
            linesDeleted:       node.deletions ?? 0,
            unresolvedThreadCount: unresolvedThreadCount,
            mergeCommitAllowed: node.repository?.mergeCommitAllowed ?? true,
            squashMergeAllowed: node.repository?.squashMergeAllowed ?? true,
            rebaseMergeAllowed: node.repository?.rebaseMergeAllowed ?? true,
            labels:             labels,
            authorIsBot:        authorIsBot,
            mergeQueueState:    mergeQueueState,
            mergeQueuePosition: node.mergeQueueEntry?.position,
            viewerHasApproved:  viewerHasApproved,
            hasApproval:        hasApproval,
            viewerIsCommitter:  viewerIsCommitter,
            checkResults:       checkResults,
            headOid:            headOid
        )
    }

    /// Maps GraphQL `StatusState` to the app's CIStatus.
    private static func mapCIStatus(_ rollup: String?) -> CIStatus {
        guard let rollup else { return .unknown }
        switch rollup.uppercased() {
        case "SUCCESS":            return .success
        case "FAILURE":            return .failure
        case "ERROR":              return .error
        case "PENDING", "EXPECTED": return .pending
        default:                   return .unknown
        }
    }

    // MARK: - GraphQL document

    /// The PullRequest field selection shared by the list search and the
    /// single-PR fetch, so both decode into the SAME `GraphQLNode` /
    /// `makeSnapshot` path. Keep this the single source of PR fields — a field
    /// added here is available to both queries at once.
    private static var prNodeFields: String { """
        id
        number
        title
        url
        isDraft
        merged
        closed
        state
        reviewDecision
        updatedAt
        mergeable
        headRefName
        baseRefName
        additions
        deletions
        author { __typename login }
        repository { nameWithOwner mergeCommitAllowed squashMergeAllowed rebaseMergeAllowed }
        labels(first: 10) { nodes { name } }
        isInMergeQueue
        mergeQueueEntry { state position }
        comments(last: 1) { totalCount nodes { author { __typename login } } }
        reviews(last: 1) { totalCount nodes { author { __typename login } } }
        reviewRequests(first: 10) {
          nodes {
            requestedReviewer {
              ... on User { login }
              ... on Team { slug name }
            }
          }
        }
        reviewThreads(first: 20) {
          nodes { isResolved }
        }
        latestReviews(first: 20) {
          nodes { state author { __typename login } }
        }
        latestOpinionatedReviews(first: 20) {
          nodes { state author { __typename login } }
        }
        commits(last: 1) {
          nodes {
            commit {
              \(CheckContexts.commitSelection(enabled: CheckContextsGate.enabled))statusCheckRollup { state\(CheckContexts.selection(enabled: CheckContextsGate.enabled)) }
            }
          }
        }
        \(commitAuthorsField)
    """
    }

    /// The sampled commit authors behind `viewerIsCommitter`. Shared by
    /// `prNodeFields` and the light committed-PR candidate search, so the two can
    /// never disagree about which PRs count as the viewer's.
    private static let commitAuthorsField = """
        commitAuthors: commits(first: 10) {
          nodes { commit { authors(first: 3) { nodes { user { login } } } } }
        }
    """

    private static var searchQueryDocument: String { """
    query($q: String!, $first: Int!) {
      rateLimit { cost }
      search(query: $q, type: ISSUE, first: $first) {
        nodes {
          ... on PullRequest {
            \(prNodeFields)
          }
        }
      }
    }
    """
    }

    /// Fetches ONE PR directly by owner/repo/number — used by search when a pasted
    /// PR URL points at a PR that isn't in the current tab's local set, so the
    /// scope-independent base list can't contain it. Reuses `prNodeFields`, so the
    /// result decodes through the exact same `GraphQLNode` → `makeSnapshot` path.
    private static var singlePRQueryDocument: String { """
    query($owner: String!, $name: String!, $number: Int!) {
      repository(owner: $owner, name: $name) {
        pullRequest(number: $number) {
          \(prNodeFields)
        }
      }
    }
    """
    }

    /// Fetches ONE PR by its GraphQL node id — used to keep a PINNED PR visible even
    /// when it has dropped out of the current tab's live query results. Reuses
    /// `prNodeFields`, so the node decodes through the same `GraphQLNode` →
    /// `makeSnapshot` path as everything else.
    private static var prByNodeIdQueryDocument: String { """
    query($id: ID!) {
      rateLimit { cost }
      node(id: $id) {
        ... on PullRequest {
          \(prNodeFields)
        }
      }
    }
    """
    }

    /// Step 1 of `searchCommittedPRs`: the bot-wide search, selecting ONLY what
    /// `viewerIsCommitter` needs. The full `prNodeFields` page over every PR a bot
    /// opened (for everyone, not just the viewer) blew GitHub's time budget at 100
    /// nodes — and at ~3x the cost of this selection, the 50-node retry was the
    /// best it ever did.
    private static let committedCandidatesQueryDocument = """
    query($q: String!, $first: Int!, $after: String) {
      rateLimit { cost }
      search(query: $q, type: ISSUE, first: $first, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          ... on PullRequest {
            id
            \(commitAuthorsField)
          }
        }
      }
    }
    """

    /// Step 2 of `searchCommittedPRs`: the full field selection, for the viewer's
    /// PRs only.
    private static var prNodesQueryDocument: String { """
    query($ids: [ID!]!) {
      rateLimit { cost }
      nodes(ids: $ids) {
        ... on PullRequest {
          \(prNodeFields)
        }
      }
    }
    """
    }

    /// Just the lifecycle state of a set of PRs — see `fetchPRStates`.
    private static let prStatesQueryDocument = """
    query($ids: [ID!]!) {
      rateLimit { cost }
      nodes(ids: $ids) {
        ... on PullRequest { id state }
      }
    }
    """

    /// Just the state of a set of issues — see `fetchIssueStates`.
    private static let issueStatesQueryDocument = """
    query($ids: [ID!]!) {
      rateLimit { cost }
      nodes(ids: $ids) {
        ... on Issue { id state }
      }
    }
    """

    /// Most candidate-search pages `searchCommittedPRs` reads per poll. A busy org
    /// bot has well over one page of open PRs (128 for `dash0-dev` when this was
    /// written) and the viewer's PRs can sit anywhere in it, so one page is not the
    /// whole set; past this cap the result is reported incomplete instead.
    static let committedSearchMaxPages = 5

    /// GitHub's cap on `nodes(ids:)` per request.
    static let nodesPerRequest = 100

    // MARK: - Fetch files (REST)

    /// Fetches the list of files changed in a PR.
    func fetchFiles(repoFullName: String, number: Int, token: String) async throws -> [PRFile] {
        let urlString = "https://api.github.com/repos/\(repoFullName)/pulls/\(number)/files?per_page=100"
        guard let url = URL(string: urlString) else { throw GitHubAPIError.unknown(0) }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.unknown(0) }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200: break
        case 401: throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:  throw GitHubAPIError.unknown(http.statusCode)
        }

        do {
            return try JSONDecoder().decode([PRFile].self, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }
    }

    // MARK: - Preview URL (REST)

    /// Logins of a team's members (`GET /orgs/{org}/teams/{slug}/members`). Needs a
    /// token that can read org membership (`read:org`); a 403/404 means it can't, or
    /// the slug is wrong, and surfaces as `unknown(status)`.
    func fetchTeamMembers(org: String, slug: String, token: String) async throws -> [String] {
        var members: [String] = []
        for page in 1...5 {
            guard let url = URL(string: "https://api.github.com/orgs/\(org)/teams/\(slug)/members?per_page=100&page=\(page)")
            else { throw GitHubAPIError.unknown(0) }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await performRequest(request)
            guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.unknown(0) }
            try checkRateLimit(http, data: data)
            switch http.statusCode {
            case 200: break
            case 401: throw GitHubAPIError.unauthorized
            case 500...599: throw GitHubAPIError.serverError(http.statusCode)
            default: throw GitHubAPIError.unknown(http.statusCode)
            }
            struct Member: Decodable { let login: String }
            let batch = try JSONDecoder().decode([Member].self, from: data).map(\.login)
            members += batch
            if batch.count < 100 { break }
        }
        return members
    }

    /// Fetches the PR's issue comments and extracts the preview URL from the ones
    /// posted by a configured author, then hands the joined bodies to
    /// `extractPreviewURL` for the tiered match. Returns nil when no preview is
    /// present.
    ///
    /// `authors` used to be hard-coded to `vercel[bot]`, which meant a repo that
    /// rolls its own preview deploy in GitHub Actions — posting as
    /// `github-actions[bot]` — had its comment skipped before the URL match ever
    /// ran. It is now the user's list; an EMPTY list means "scan every author".
    ///
    /// Uses the issue-comments endpoint (`/issues/{n}/comments`) because a PR's
    /// conversation comments are issue comments in the REST API — that's where
    /// deployment bots post their sticky comment.
    func fetchPreviewURL(
        repoFullName: String,
        number: Int,
        domains: [String],
        authors: [String],
        linkLabels: [String],
        token: String
    ) async throws -> String? {
        let urlString = "https://api.github.com/repos/\(repoFullName)/issues/\(number)/comments?per_page=100"
        guard let url = URL(string: urlString) else { throw GitHubAPIError.unknown(0) }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.unknown(0) }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200: break
        case 401: throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:  throw GitHubAPIError.unknown(http.statusCode)
        }

        let comments: [IssueComment]
        do {
            comments = try JSONDecoder().decode([IssueComment].self, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }

        let allowed = authors
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let botBody = comments
            .filter { comment in
                // Empty allow-list = scan every author (a bespoke GitHub App).
                guard !allowed.isEmpty else { return true }
                guard let login = comment.user?.login else { return false }
                // Identity comparison goes through the shared helper rather than a
                // second case-folding idiom — a bot login is as case-insensitive as
                // a human one, and one path for all of them is the point of it.
                return allowed.contains { PRSnapshot.loginsMatch($0, login) }
            }
            .compactMap { $0.body }
            .joined(separator: "\n")

        return Self.extractPreviewURL(from: botBody, domains: domains, linkLabels: linkLabels)
    }

    /// Hosts that appear in a preview comment but are never the preview itself —
    /// Vercel's own comment links its dashboard (`vercel.com`) and its feedback
    /// widget (`vercel.live`) alongside the deployment, and a hand-rolled comment
    /// links back to the workflow run on `github.com`. Only the un-domained tier
    /// below consults this; a host the user explicitly listed always wins.
    static let nonPreviewHosts = ["github.com", "vercel.com", "vercel.live"]

    /// Pure preview-URL extractor, matched in three tiers so a custom preview
    /// comment works without Mainline knowing its layout. Within every tier the
    /// LAST match wins (the most recent deployment).
    ///
    /// 1. A markdown link whose label matches `linkLabels` AND whose host is on a
    ///    configured `domains` suffix — the strongest signal, and the one Vercel's
    ///    own `[Visit Preview](…)` cell hits.
    /// 2. A label-matched link on any other host (minus `nonPreviewHosts`). This is
    ///    what makes a bespoke preview domain work with no configuration at all.
    /// 3. A bare host-suffix scan over the whole body — the original behaviour,
    ///    kept so a comment that prints a naked URL still resolves.
    static func extractPreviewURL(
        from text: String,
        domains: [String],
        linkLabels: [String] = []
    ) -> String? {
        guard !text.isEmpty else { return nil }

        let cleanDomains = domains
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanLabels = linkLabels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }

        var labelled: [MarkdownLink] = []
        if !cleanLabels.isEmpty {
            labelled = Self.markdownLinks(in: text).filter { link in
                let label = link.label.lowercased()
                return cleanLabels.contains { label.contains($0) }
            }
        }

        // Tier 1 — label AND domain, domains in priority order.
        for domain in cleanDomains {
            if let match = labelled.last(where: { Self.host($0.url, matchesSuffix: domain) }) {
                return match.url
            }
        }

        // Tier 2 — label alone, on a host that isn't a known non-preview one.
        if let match = labelled.last(where: { link in
            // A link with no parseable host is never a preview — and the guard is
            // load-bearing: without it an unparseable URL would match no entry in
            // `nonPreviewHosts` and the negation below would let it through.
            guard URL(string: link.url)?.host != nil else { return false }
            return !Self.nonPreviewHosts.contains { Self.host(link.url, matchesSuffix: $0) }
        }) {
            return match.url
        }

        // Tier 3 — bare host-suffix scan (original behaviour).
        for domain in cleanDomains {
            let escaped = NSRegularExpression.escapedPattern(for: domain)
            // https://<subdomain>.<suffix><optional path/query>, matching the
            // Alfred workflow's character classes.
            let pattern = "https://[a-zA-Z0-9._-]+\\.\(escaped)[a-zA-Z0-9./_?=&-]*"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            let matches = regex.matches(in: text, range: range)
            if let last = matches.last, let r = Range(last.range, in: text) {
                return String(text[r])
            }
        }
        return nil
    }

    /// A markdown inline link, `[label](url)`.
    struct MarkdownLink {
        let label: String
        let url: String
    }

    /// Extracts every `[label](http…)` inline link, in document order.
    ///
    /// Two shapes are recognised, and the order of the two passes does not matter
    /// because the results are re-sorted by position — callers rely on document
    /// order for their last-match-wins rule.
    ///
    /// 1. A plain inline link. Image links (`![alt](…)`) are skipped by requiring
    ///    the character before `[` not to be `!`, so the `![Ready](…/ready.svg)`
    ///    icon in a Vercel-shaped table is not read as a link.
    /// 2. A **linked badge** — an image used as a link's label,
    ///    `[![Preview](badge.svg)](https://…)`. Pass 1 cannot see it: its label
    ///    group excludes brackets, so it matches only the inner image, which the
    ///    `!` check then drops, and the outer href is never reached. The alt text
    ///    becomes the label. This is a common hand-rolled-comment shape, i.e. the
    ///    population this detection exists for.
    static func markdownLinks(in text: String) -> [MarkdownLink] {
        let full = NSRange(text.startIndex..., in: text)
        // (position, label, url) so both passes can be merged in document order.
        var found: [(Int, String, String)] = []

        func scan(_ pattern: String, skippingImages: Bool) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for m in regex.matches(in: text, range: full) {
                guard let labelRange = Range(m.range(at: 1), in: text),
                      let urlRange   = Range(m.range(at: 2), in: text),
                      let whole      = Range(m.range, in: text) else { continue }
                if skippingImages, whole.lowerBound > text.startIndex {
                    // Look at the character immediately before the `[`.
                    if text[text.index(before: whole.lowerBound)] == "!" { continue }
                }
                found.append((m.range.location,
                              String(text[labelRange]),
                              String(text[urlRange])))
            }
        }

        scan("\\[([^\\[\\]]*)\\]\\((https?://[^\\s)]+)\\)", skippingImages: true)
        scan("\\[!\\[([^\\[\\]]*)\\]\\([^\\s)]*\\)\\]\\((https?://[^\\s)]+)\\)",
             skippingImages: false)

        return found
            .sorted { $0.0 < $1.0 }
            .map { MarkdownLink(label: $0.1, url: $0.2) }
    }

    /// Whether `urlString`'s host is `suffix` or a subdomain of it. Compared on the
    /// parsed host rather than the raw string so a path segment can never satisfy a
    /// domain match.
    static func host(_ urlString: String, matchesSuffix suffix: String) -> Bool {
        guard let h = URL(string: urlString)?.host?.lowercased() else { return false }
        let s = suffix.lowercased()
        return h == s || h.hasSuffix("." + s)
    }

    // MARK: - Perform GraphQL mutation

    /// Executes an arbitrary GraphQL mutation and decodes the response.
    func performMutation<T: Decodable>(
        _ gql: String,
        variables: [String: Any],
        token: String,
        responseType: T.Type
    ) async throws -> T {
        guard let url = URL(string: "https://api.github.com/graphql") else {
            throw GitHubAPIError.unknown(0)
        }

        let bodyDict: [String: Any] = ["query": gql, "variables": variables]
        guard let body = try? JSONSerialization.data(withJSONObject: bodyDict) else {
            throw GitHubAPIError.unknown(0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else { throw GitHubAPIError.unknown(0) }

        try checkRateLimit(http, data: data)

        switch http.statusCode {
        case 200: break
        case 401: throw GitHubAPIError.unauthorized
        case 500...599: throw GitHubAPIError.serverError(http.statusCode)
        default:  throw GitHubAPIError.unknown(http.statusCode)
        }

        // GitHub returns HTTP 200 with `data: null` + a top-level `errors` array
        // when a mutation is rejected (e.g. disallowed merge method, not mergeable,
        // already merged). Without this check a failed mutation is silently treated
        // as success. Surface it as a thrown, descriptive error.
        if let envelope = try? JSONDecoder().decode(GraphQLErrorEnvelope.self, from: data),
           let errors = envelope.errors, !errors.isEmpty {
            let message = errors.map { $0.message }.joined(separator: " ")
            throw GitHubAPIError.actionFailed(message)
        }

        do {
            return try JSONDecoder().decode(responseType, from: data)
        } catch {
            throw GitHubAPIError.decodingError(error)
        }
    }

    /// Minimal envelope for decoding a GraphQL response's top-level `errors` array,
    /// independent of the mutation's `data` shape.
    private struct GraphQLErrorEnvelope: Decodable {
        let errors: [GraphQLError]?
    }

    // MARK: - Mark Ready for Review mutation

    private static let markPullRequestReadyForReviewMutation = """
    mutation($pullRequestId: ID!) {
      markPullRequestReadyForReview(input: { pullRequestId: $pullRequestId }) {
        pullRequest { isDraft }
      }
    }
    """

    struct MarkReadyMutationResponse: Decodable {
        struct MarkReady: Decodable {
            struct PR: Decodable { let isDraft: Bool }
            let pullRequest: PR?
        }
        let data: MarkReady?
    }

    /// Marks a draft pull request as ready for review via GraphQL markPullRequestReadyForReview.
    func markReadyForReview(nodeId: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId]
        _ = try await performMutation(
            Self.markPullRequestReadyForReviewMutation,
            variables: variables,
            token: token,
            responseType: MarkReadyMutationResponse.self
        )
    }

    // MARK: - Convert to Draft mutation

    private static let convertPullRequestToDraftMutation = """
    mutation($pullRequestId: ID!) {
      convertPullRequestToDraft(input: { pullRequestId: $pullRequestId }) {
        pullRequest { isDraft }
      }
    }
    """

    struct ConvertToDraftMutationResponse: Decodable {
        struct ConvertToDraft: Decodable {
            struct PR: Decodable { let isDraft: Bool }
            let pullRequest: PR?
        }
        let data: ConvertToDraft?
    }

    /// Converts an open pull request back to a draft via GraphQL
    /// convertPullRequestToDraft — the inverse of `markReadyForReview`.
    func convertToDraft(nodeId: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId]
        _ = try await performMutation(
            Self.convertPullRequestToDraftMutation,
            variables: variables,
            token: token,
            responseType: ConvertToDraftMutationResponse.self
        )
    }

    // MARK: - Close / Reopen mutations

    private static let closePullRequestMutation = """
    mutation($pullRequestId: ID!) {
      closePullRequest(input: { pullRequestId: $pullRequestId }) {
        pullRequest { closed }
      }
    }
    """

    private static let reopenPullRequestMutation = """
    mutation($pullRequestId: ID!) {
      reopenPullRequest(input: { pullRequestId: $pullRequestId }) {
        pullRequest { closed }
      }
    }
    """

    struct CloseMutationResponse: Decodable {
        struct ClosePR: Decodable {
            struct PR: Decodable { let closed: Bool }
            let pullRequest: PR?
        }
        let data: ClosePR?
    }

    struct ReopenMutationResponse: Decodable {
        struct ReopenPR: Decodable {
            struct PR: Decodable { let closed: Bool }
            let pullRequest: PR?
        }
        let data: ReopenPR?
    }

    /// Closes an open pull request without merging it, via GraphQL closePullRequest.
    /// GitHub rejects the call (top-level `errors`, surfaced by `performMutation`
    /// as `.actionFailed`) when the viewer may not close it.
    func closePR(nodeId: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId]
        _ = try await performMutation(
            Self.closePullRequestMutation,
            variables: variables,
            token: token,
            responseType: CloseMutationResponse.self
        )
    }

    /// Reopens a closed, unmerged pull request via GraphQL reopenPullRequest.
    /// A merged PR can't be reopened; GitHub's error is surfaced as `.actionFailed`.
    func reopenPR(nodeId: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId]
        _ = try await performMutation(
            Self.reopenPullRequestMutation,
            variables: variables,
            token: token,
            responseType: ReopenMutationResponse.self
        )
    }

    // MARK: - Comment mutation

    private static let addCommentMutation = """
    mutation($subjectId: ID!, $body: String!) {
      addComment(input: { subjectId: $subjectId, body: $body }) {
        commentEdge { node { id } }
      }
    }
    """

    struct AddCommentMutationResponse: Decodable {
        struct AddComment: Decodable {
            struct Edge: Decodable {
                struct Node: Decodable { let id: String }
                let node: Node?
            }
            let commentEdge: Edge?
        }
        let data: AddComment?
    }

    /// Posts `body` as a conversation comment on the PR (GraphQL `addComment`).
    func addComment(nodeId: String, body: String, token: String) async throws {
        _ = try await performMutation(
            Self.addCommentMutation,
            variables: ["subjectId": nodeId, "body": body],
            token: token,
            responseType: AddCommentMutationResponse.self
        )
    }

    // MARK: - Review mutations

    private static let addPullRequestReviewMutation = """
    mutation($pullRequestId: ID!, $event: PullRequestReviewEvent!, $body: String) {
      addPullRequestReview(input: {
        pullRequestId: $pullRequestId,
        event: $event,
        body: $body
      }) {
        pullRequestReview { id }
      }
    }
    """

    private static let mergePullRequestMutation = """
    mutation($pullRequestId: ID!, $method: PullRequestMergeMethod!) {
      mergePullRequest(input: { pullRequestId: $pullRequestId, mergeMethod: $method }) {
        pullRequest { merged }
      }
    }
    """

    struct ReviewMutationResponse: Decodable {
        struct AddReview: Decodable {
            struct Review: Decodable { let id: String }
            let pullRequestReview: Review?
        }
        let data: AddReview?
    }

    struct MergeMutationResponse: Decodable {
        struct MergePR: Decodable {
            struct PR: Decodable { let merged: Bool }
            let pullRequest: PR?
        }
        let data: MergePR?
    }

    /// Approves a pull request via GraphQL addPullRequestReview.
    func approvePR(nodeId: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId, "event": "APPROVE"]
        _ = try await performMutation(
            Self.addPullRequestReviewMutation,
            variables: variables,
            token: token,
            responseType: ReviewMutationResponse.self
        )
    }

    /// Requests changes on a pull request.
    func requestChangesPR(nodeId: String, body: String, token: String) async throws {
        let variables: [String: Any] = ["pullRequestId": nodeId, "event": "REQUEST_CHANGES", "body": body]
        _ = try await performMutation(
            Self.addPullRequestReviewMutation,
            variables: variables,
            token: token,
            responseType: ReviewMutationResponse.self
        )
    }

    /// Merges a pull request using the method resolved from the PR's repo
    /// capabilities and the user's preference. GitHub rejects a disallowed merge
    /// method (e.g. MERGE when `allow_merge_commit=false`) with a top-level
    /// `errors` array, which `performMutation` now surfaces as `.actionFailed`.
    func mergePR(pr: PRSnapshot, preference: MergeMethodPreference, token: String) async throws {
        let method = Self.resolveMergeMethod(for: pr, preference: preference)
        let variables: [String: Any] = ["pullRequestId": pr.nodeId, "method": method.graphQLValue]
        _ = try await performMutation(
            Self.mergePullRequestMutation,
            variables: variables,
            token: token,
            responseType: MergeMutationResponse.self
        )
    }

    /// Resolves the GraphQL `PullRequestMergeMethod` to send, given the PR's repo
    /// capabilities and the user's preference. Never returns a method the repo
    /// disallows: an explicit choice that isn't allowed falls back to the auto
    /// order (squash → rebase → merge). If the repo allows none (shouldn't happen),
    /// defaults to `.squash` so we send *something* and let GitHub report the error.
    static func resolveMergeMethod(for pr: PRSnapshot, preference: MergeMethodPreference) -> GitHubMergeMethod {
        let autoResolved: GitHubMergeMethod = {
            if pr.squashMergeAllowed { return .squash }
            if pr.rebaseMergeAllowed { return .rebase }
            if pr.mergeCommitAllowed { return .merge }
            return .squash
        }()

        switch preference {
        case .auto:
            return autoResolved
        case .squash:
            return pr.squashMergeAllowed ? .squash : autoResolved
        case .rebase:
            return pr.rebaseMergeAllowed ? .rebase : autoResolved
        case .merge:
            return pr.mergeCommitAllowed ? .merge : autoResolved
        }
    }

    // MARK: - Helpers

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        // While a limit is active nothing goes out: retrying a limited API only
        // extends a secondary limit. Every request funnels through here.
        // REST and GraphQL have separate budgets: only a limit on this request's own
        // budget (or an app-wide secondary limit) refuses it.
        let resource = request.url?.path == "/graphql" ? RateLimitMonitor.pollResource : "core"
        if let hit = RateLimitMonitor.shared.blockedHit(for: resource) {
            throw GitHubAPIError.rateLimited(retryAfter: max(Int(hit.resetAt.timeIntervalSinceNow.rounded(.up)), 1))
        }
        do {
            return try await session.data(for: request)
        } catch is CancellationError {
            // SwiftUI cancelled the in-flight `.task` (e.g. popover closed). Benign.
            throw GitHubAPIError.cancelled
        } catch let error as URLError {
            // URLError.cancelled fires routinely when the popover closes mid-request.
            if error.code == .cancelled {
                throw GitHubAPIError.cancelled
            }
            throw GitHubAPIError.networkError(error)
        }
    }

    /// Throws `rateLimited` (and tells `RateLimitMonitor`) when the response is any of
    /// GitHub's rate-limit shapes — see `RateLimitClassifier` for the four of them.
    private func checkRateLimit(_ response: HTTPURLResponse, data: Data) throws {
        if response.url?.path == "/graphql" {
            APIBudget.shared.observeResponse(
                status: response.statusCode,
                header: { response.value(forHTTPHeaderField: $0) },
                body: data
            )
        }
        guard let hit = RateLimitClassifier.classify(
            status: response.statusCode,
            header: { response.value(forHTTPHeaderField: $0) },
            body: data,
            resourceFallback: response.url?.path == "/graphql" ? RateLimitMonitor.pollResource : "core"
        ) else { return }
        RateLimitMonitor.shared.report(hit)
        throw GitHubAPIError.rateLimited(retryAfter: max(Int(hit.resetAt.timeIntervalSinceNow.rounded(.up)), 1))
    }
}

#if DEBUG
/// Asserts the preview-URL extractor against the real comment shapes it has to
/// survive. Invoked once at app launch in DEBUG builds from
/// MainlineApp/AppDelegate, alongside `InboxMuteEngine.runSelfChecks()`.
///
/// Compiling these is not the same as running them — they execute only when
/// someone launches a Debug build. They also cover the pure extractor ONLY: the
/// author allow-list lives in `fetchPreviewURL`'s network path and is not
/// exercised here.
enum PreviewDetectionChecks {
    static func run() {
        let domains = MainlineSettings.defaultVercelPreviewDomains
        let labels  = MainlineSettings.defaultPreviewLinkLabels

        // --- Vercel's own sticky comment (the shape that already worked) ---
        let vercel = """
        | Name | Status | Preview | Comments | Updated (UTC) |
        | :--- | :----- | :------ | :------- | :------ |
        | **web** | ✅ Ready ([Inspect](https://vercel.com/acme/web/9xk)) | \
        [Visit Preview](https://web-git-feat-acme.vercel.app) | \
        💬 [**Add feedback**](https://vercel.live/open-feedback/web.vercel.app) | Sep 1, 2026 |
        """
        assert(extract(vercel, domains, labels) == "https://web-git-feat-acme.vercel.app",
               "preview: Vercel's [Visit Preview] cell must win over [Inspect]/[Add feedback]")

        // --- A hand-rolled GitHub Actions comment: Vercel-shaped table ---
        // The `[Ready](…)` cell is the IMMUTABLE per-commit build and appears
        // BEFORE `[Preview](…)`; only the labelled one may be returned.
        let custom = """
        <!-- lorekit-web-preview sha=0123456789abcdef0123456789abcdef01234567 -->
        The dashboard preview for this PR.

        | Project | Deployment | Actions | Updated |
        | :--- | :----- | :------ | :------ |
        | **lorekit** | ![Ready](https://vercel.com/static/status/ready.svg) \
        [Ready](https://lorekit-abc123.vercel.app) | \
        [Preview](https://lorekit-pr-650.vercel.app) | Sep 1, 2026 |
        """
        assert(extract(custom, domains, labels) == "https://lorekit-pr-650.vercel.app",
               "preview: the [Preview] link must win over the [Ready] per-commit build")

        // --- A hand-rolled comment with the URL inside the link label ---
        let inline = "🔗 **[Open preview → https://lorekit-x.vercel.app](https://lorekit-x.vercel.app)**"
        assert(extract(inline, domains, labels) == "https://lorekit-x.vercel.app",
               "preview: [Open preview → url](url) must resolve")

        // --- The failure comment must yield nothing ---
        let failed = """
        <!-- lorekit-web-preview -->
        | Project | Deployment | Actions | Updated |
        | **lorekit** | ![Error](https://vercel.com/static/status/error.svg) Error | — | Sep 1, 2026 |
        > **The preview deploy for `abc1234` failed — no preview is available.**
        [Workflow logs](https://github.com/mthines/lorekit/actions/runs/42)
        """
        assert(extract(failed, domains, labels) == nil,
               "preview: a failed deploy has no preview URL — the status icon and the workflow link are not one")

        // --- Tier 2: a labelled link on a domain the user never listed ---
        let bespoke = "Deployed. [Preview](https://pr-650.previews.acme.internal/dash)"
        assert(extract(bespoke, domains, labels) == "https://pr-650.previews.acme.internal/dash",
               "preview: a labelled link must resolve on an unlisted host (tier 2)")

        // --- Tier 3: a bare URL with no markdown link at all ---
        let bare = "Preview is up: https://web-git-feat.vercel.app"
        assert(extract(bare, domains, labels) == "https://web-git-feat.vercel.app",
               "preview: a naked URL on a configured domain must still resolve (tier 3)")

        // --- An image's alt text is not a link label ---
        let image = "![preview](https://img.example.com/badge.svg) build failed"
        assert(extract(image, domains, labels) == nil,
               "preview: ![preview](…) is an image, not a preview link")

        // --- A LINKED badge is a link; its alt text is the label ---
        // The inner image is still dropped, but the outer href is captured.
        let badge = "[![Preview](https://img.shields.io/b.svg)](https://pr-99.acme.dev)"
        assert(extract(badge, domains, labels) == "https://pr-99.acme.dev",
               "preview: [![Preview](badge)](href) must resolve to the outer href")
        assert(GitHubClient.markdownLinks(in: badge).count == 1,
               "preview: a linked badge yields exactly one link, not the inner image too")

        // --- Document order survives the two-pass merge ---
        let mixed = "[Preview](https://a.acme.dev) then [![Preview](https://i.svg)](https://b.acme.dev)"
        let mixedURLs = GitHubClient.markdownLinks(in: mixed).map { $0.url }
        assert(mixedURLs == ["https://a.acme.dev", "https://b.acme.dev"],
               "preview: plain and badge links must come back in document order")

        // --- Domain priority is honoured within tier 1 ---
        let both = "[Preview](https://a.vercel.app) and [Preview](https://b.dash0-preview.com)"
        assert(extract(both, domains, labels) == "https://b.dash0-preview.com",
               "preview: dash0-preview.com outranks vercel.app")

        // --- A host suffix must match on the host, not on the path ---
        let pathTrap = "[Preview](https://github.com/acme/web/tree/vercel.app)"
        assert(extract(pathTrap, domains, labels) == nil,
               "preview: 'vercel.app' in a github.com path is not a preview host")

        // --- Clearing the labels degrades to the original domain-only behaviour ---
        assert(extract(custom, domains, []) == "https://lorekit-pr-650.vercel.app",
               "preview: with no labels, tier 3 takes the LAST matching URL")
        assert(extract(bespoke, domains, []) == nil,
               "preview: with no labels, an unlisted host cannot be found")
    }

    private static func extract(_ text: String, _ domains: [String], _ labels: [String]) -> String? {
        GitHubClient.extractPreviewURL(from: text, domains: domains, linkLabels: labels)
    }
}
#endif

// MARK: - Issues (GraphQL search)

private struct IssueSearchResponse: Decodable {
    struct Payload: Decodable {
        struct Search: Decodable {
            struct PageInfo: Decodable { let hasNextPage: Bool?; let endCursor: String? }
            let pageInfo: PageInfo?
            let nodes: [IssueSearchNode?]?
        }
        let search: Search?
    }
    let data: Payload?
    let errors: [GraphQLError]?
}

private struct IssueSearchNode: Decodable {
    struct Assignees: Decodable { let nodes: [GraphQLActor?]? }
    struct Comments: Decodable {
        struct Node: Decodable {
            let author: GraphQLActor?
            let createdAt: String?
            let authorAssociation: String?
            let body: String?
        }
        let totalCount: Int?
        let nodes: [Node?]?
    }
    struct Repo: Decodable { let nameWithOwner: String? }

    let id: String?
    let number: Int?
    let title: String?
    let url: String?
    let body: String?
    let createdAt: String?
    let updatedAt: String?
    let author: GraphQLActor?
    let repository: Repo?
    let assignees: Assignees?
    let labels: GraphQLLabels?
    let comments: Comments?
}

extension GitHubClient {
    /// Number of trailing comments fetched per issue (enough for "who spoke last" and
    /// a maintainer-reply check without fanning out).
    static let issueCommentWindow = 5

    private static let issueSearchDocument = """
    query($q: String!, $first: Int!, $after: String) {
      rateLimit { cost }
      search(query: $q, type: ISSUE, first: $first, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes {
          ... on Issue {
            id number title url body createdAt updatedAt
            author { __typename login }
            repository { nameWithOwner }
            assignees(first: 10) { nodes { login } }
            labels(first: 10) { nodes { name } }
            comments(last: \(issueCommentWindow)) {
              totalCount
              nodes { author { __typename login } createdAt authorAssociation body }
            }
          }
        }
      }
    }
    """

    /// Pages read per issue search before giving up (`searchPageSize` each).
    static let issueSearchMaxPages = 5

    /// Outcome of one issue search. `incomplete` means the result may be a subset of the
    /// matching issues, so the caller must carry previous issues forward rather than treat
    /// it as the whole set. `truncated` means the only reason is the page cap: every page
    /// read was whole and error-free, so the result is still good enough to seed from.
    struct IssueSearchResult {
        let issues: [IssueSnapshot]
        let incomplete: Bool
        let truncated: Bool
        let degraded: Bool
    }

    /// Searches open issues, following `pageInfo` up to `issueSearchMaxPages`. A 5xx is
    /// retried once as a single half-size page, like `searchPRs`, and reported incomplete.
    func searchIssues(query: String, token: String, myLogin: String) async throws -> IssueSearchResult {
        do {
            var issues: [IssueSnapshot] = []
            var cursor: String?
            for _ in 0..<Self.issueSearchMaxPages {
                let page = try await searchIssuesPage(query: query, token: token, myLogin: myLogin,
                                                      first: Self.searchPageSize, after: cursor)
                issues.append(contentsOf: page.issues)
                if page.hasErrors {
                    return IssueSearchResult(issues: issues, incomplete: true, truncated: false, degraded: false)
                }
                guard page.hasNextPage, let next = page.endCursor else {
                    return IssueSearchResult(issues: issues, incomplete: false, truncated: false, degraded: false)
                }
                cursor = next
            }
            return IssueSearchResult(issues: issues, incomplete: true, truncated: true, degraded: false)
        } catch GitHubAPIError.serverError(let code) {
            try await Task.sleep(nanoseconds: 750_000_000)
            let page = try await searchIssuesPage(query: query, token: token, myLogin: myLogin,
                                                  first: Self.searchPageSizeDegraded, after: nil)
            // Only after the retry succeeds, as in `searchPRs`.
            TelemetryService.shared.recordPollServerErrorRecovered(queryType: "issues", statusCode: code)
            return IssueSearchResult(issues: page.issues, incomplete: true, truncated: false, degraded: true)
        }
    }

    private struct IssueSearchPage {
        let issues: [IssueSnapshot]
        let hasErrors: Bool
        let hasNextPage: Bool
        let endCursor: String?
    }

    private func searchIssuesPage(query: String, token: String, myLogin: String,
                                  first: Int, after: String?) async throws -> IssueSearchPage {
        var variables: [String: Any] = ["q": query, "first": first]
        if let after { variables["after"] = after }
        let data = try await postGraphQL(Self.issueSearchDocument, variables: variables, token: token)
        let decoded = try decodeGraphQL(IssueSearchResponse.self, from: data)
        let hasErrors = !(decoded.errors ?? []).isEmpty
        if (decoded.errors ?? []).containsForbidden { throw GitHubAPIError.unauthorized }
        guard let search = decoded.data?.search else {
            if hasErrors { throw GitHubAPIError.unknown(200) }
            throw GitHubAPIError.unknown(0)
        }
        let nodes = (search.nodes ?? []).compactMap { $0 }
        let issues = nodes.compactMap { Self.makeIssueSnapshot(from: $0, myLogin: myLogin) }
        return IssueSearchPage(issues: issues, hasErrors: hasErrors,
                               hasNextPage: search.pageInfo?.hasNextPage ?? false,
                               endCursor: search.pageInfo?.endCursor)
    }

    private static func parseIssueDate(_ raw: String?) -> Date {
        guard let raw else { return Date(timeIntervalSince1970: 0) }
        let f = ISO8601DateFormatter()
        return f.date(from: raw) ?? Date(timeIntervalSince1970: 0)
    }

    private static func makeIssueSnapshot(from node: IssueSearchNode, myLogin: String) -> IssueSnapshot? {
        guard let id = node.id, let number = node.number, let title = node.title,
              let url = node.url, let repo = node.repository?.nameWithOwner else { return nil }
        let commentNodes = (node.comments?.nodes ?? []).compactMap { $0 }
        let replies = commentNodes.map {
            IssueReply(author: $0.author?.login ?? "", createdAt: parseIssueDate($0.createdAt),
                       association: $0.authorAssociation ?? "NONE",
                       isBot: PRSnapshot.isBot(typename: $0.author?.typename, login: $0.author?.login))
        }
        let mentioned = IssueSnapshot.mentions(node.body ?? "", login: myLogin)
            || commentNodes.contains { IssueSnapshot.mentions($0.body ?? "", login: myLogin) }
        return IssueSnapshot(
            nodeId: id, number: number, title: title, url: url, repoFullName: repo,
            author: node.author?.login ?? "",
            authorIsBot: node.author?.typename == "Bot",
            assignees: (node.assignees?.nodes ?? []).compactMap { $0?.login },
            labels: (node.labels?.nodes ?? []).compactMap { $0.name },
            createdAt: parseIssueDate(node.createdAt),
            updatedAt: parseIssueDate(node.updatedAt),
            commentCount: node.comments?.totalCount ?? replies.count,
            comments: replies,
            mentionsMe: mentioned)
    }
}
