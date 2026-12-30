import Foundation

// MARK: - Supporting Enums

enum CIStatus: String, Codable, Equatable {
    case unknown
    case pending
    case success
    case failure
    case error
}

/// One named CI check on a PR's head commit (a GitHub Actions job or a legacy commit status),
/// reduced to what a check hook needs. `other` covers pending, cancelled, skipped and neutral.
enum CheckState: String, Codable, Equatable {
    case passed, failed, other
}

struct CheckResult: Codable, Equatable {
    var name: String
    var state: CheckState
}

enum ReviewState: String, Codable, Equatable {
    case none
    case requested
    case approved
    case changesRequested
}

/// Why a PR appears in the "For me" set, given the authenticated user's login.
/// `review-requested:@me` matches when the user is requested directly OR when a
/// team they belong to is requested — this distinguishes the two.
enum ReviewRequestSource: String, Codable, Equatable {
    case direct   // the user's own login is a requested reviewer
    case team     // only a team the user belongs to is requested
    case none     // not review-requested (e.g. authored / assigned another way)
}

/// GitHub's aggregate review decision for a PR.
/// Mirrors GraphQL `PullRequest.reviewDecision`.
enum ReviewDecision: String, Codable, Equatable {
    case approved          = "APPROVED"
    case changesRequested  = "CHANGES_REQUESTED"
    case reviewRequired    = "REVIEW_REQUIRED"
}

/// Which Linear-style tab a PR belongs to.
/// A PR can appear in both (e.g. authored a PR you were also asked to review).
enum ReviewTab: String, Codable, Equatable, CaseIterable, Identifiable {
    case inbox    // derived union of forMe + created with mute filtering (first/primary tab)
    case forMe    // review-requested / assigned to me
    case created  // authored by me
    case issues   // GitHub issues (not PRs); shown only when there is something to follow
    case analytics // merge and open-PR charts from search counts (`AnalyticsStore`); no PR list

    var id: String { rawValue }

    var title: String {
        switch self {
        case .forMe:   return "For me"
        case .created: return "Created"
        case .inbox:   return "Inbox"
        case .issues:  return "Issues"
        case .analytics: return "Analytics"
        }
    }

    /// The bounded `poll.query_type` telemetry label for this tab.
    ///
    /// Single source of truth: `PRPoller` tags the poll span with it and
    /// `GitHubClient` tags a recovered 5xx with it, and the two MUST agree or the
    /// same poll shows up under two different label values. `.inbox` is a derived
    /// view with no query of its own, so it reports as `author` alongside `.created`
    /// — mirroring `GitHubClient.doneQualifier(for:)`, which resolves it the same way.
    var telemetryQueryType: String {
        switch self {
        case .forMe:            return "reviewer"
        case .created, .inbox:  return "author"
        case .issues:           return "issues"
        case .analytics:        return "analytics"
        }
    }
}

// MARK: - InboxRole

/// The role a PR plays in the Inbox view: either the user needs to review it
/// (they are a requested reviewer and not the author) or it is their own PR.
/// Derived from `PRSnapshot.author` vs the authenticated user's login.
enum InboxRole: String {
    case needsYourReview  // author != myLogin
    case yourPRs          // author == myLogin (or, by default, you committed to it)
}

// MARK: - CommittedPRPlacement

/// Where a PR you did NOT open but DID commit to is placed (`viewerIsCommitter`).
/// The common case is a bot/agent opening a PR on your behalf — GitHub lists the
/// bot as the author, so an author-only role check files your own work under
/// "Needs your review" (and the bot-author mute rule then hides it).
/// Stored in `MainlineSettings.committedPRPlacement`; edited in Settings → Inbox.
enum CommittedPRPlacement: String, CaseIterable, Identifiable {
    /// Treated exactly like a PR you authored: "Your PRs" role + author buckets.
    case yourPRs
    /// Stays in the reviewer role, floated to the top of its section.
    case prioritizedReview
    /// No special treatment — grouped by author alone, subject to every mute rule.
    case standard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .yourPRs:           return "Your PRs"
        case .prioritizedReview: return "Needs your review, prioritized"
        case .standard:          return "By author only"
        }
    }
}

/// The six mutually-exclusive buckets a PR is grouped under, in display order.
enum PRState: String, Codable, Equatable, CaseIterable {
    case open       // open, non-draft, no review yet (REVIEW_REQUIRED / null)
    case inReview   // open, non-draft, changes requested / reviews exist but not approved
    case approved   // open, non-draft, APPROVED
    case draft      // open && isDraft
    case merged     // merged
    case closed     // closed && !merged

    /// Section header label.
    var title: String {
        switch self {
        case .open:     return "Open"
        case .inReview: return "In Review"
        case .approved: return "Approved"
        case .draft:    return "Draft"
        case .merged:   return "Merged"
        case .closed:   return "Closed"
        }
    }

    /// Deterministic display order used to sort sections.
    var sortIndex: Int {
        switch self {
        case .open:     return 0
        case .inReview: return 1
        case .approved: return 2
        case .draft:    return 3
        case .merged:   return 4
        case .closed:   return 5
        }
    }
}

// MARK: - ActionGroup

/// Actionability grouping for the browse list — answers "does this PR still need
/// me?" rather than raw review state. This is the primary section grouping for the
/// deck; `PRState` is retained only for the trailing Merged/Closed sections and
/// for ordering/legacy helpers.
///
/// Grouping is ROLE-AWARE: the top bucket means opposite things depending on
/// whether the PR is one you AUTHORED or one you were asked to REVIEW. The role
/// is derived from `author == myLogin` (see `inboxRole(myLogin:)`).
///
/// Author role (your PRs) — three buckets, first-match-wins:
///   - `.needsAttention` — blocked on YOU: CI failing OR changes requested OR
///     unresolved threads OR merge conflict. Unlike the role-agnostic
///     `needsAttention`, this DOES include merge conflicts — resolving a conflict
///     on your own PR is a manual action you must take.
///   - `.readyToMerge` — approved && mergeable && CI green && not already in the merge queue (one-click merge).
///   - `.waiting` — blocked on others: awaiting review, CI pending, etc.
///
/// Reviewer role (PRs assigned to you) — two buckets:
///   - `.readyForReview` — genuinely ready for your eyes: none of the enabled
///     "author still owns it" signals fire (see `readyForMyReview`).
///   - `.waiting` — the author still owns it (conflict, red CI, unresolved
///     threads, changes requested, draft, or already approved by you).
///
/// `.needsAttention` and `.readyForReview` never coexist in one role's section
/// list, so they share the top sort slot.
///
/// Plus the terminal buckets: `.draft` (only used when `splitDrafts` is on),
/// `.merged`, `.closed`.
enum ActionGroup: String, Codable, Equatable, CaseIterable {
    /// DISPLAY-ONLY leading section: PRs the user pinned, surfaced as their own
    /// subsection at the TOP of each role/actionability group so a pin stays
    /// visible even when the group it would otherwise sit in (e.g. Waiting) is
    /// collapsed. NEVER returned by `actionGroup(...)` — it is assembled by the
    /// deck's section builders from the pinned set, orthogonal to actionability.
    case pinned
    case needsAttention
    case readyForReview
    case readyToMerge
    case waiting
    case draft
    case merged
    case closed
    /// PRs the user postponed (snoozed) and that have not yet woken. Membership is
    /// "snoozed & not expired", INDEPENDENT of actionability — a PR is placed here
    /// by `TriageDeckView` regardless of what `actionGroup(splitDrafts:)` would
    /// otherwise return, because the snooze exclusion has already removed it from
    /// the active view. Always rendered last and collapsed by default.
    case postponed
    /// Recently completed PRs (merged OR closed-not-merged). DISPLAY-ONLY and
    /// LOWEST priority: populated from a separate, bounded fetch that never routes
    /// through the diff engine / notifications, so a merged PR can never fire a
    /// "new PR" banner. Always rendered LAST (below Postponed) and collapsed by
    /// default. `.merged` / `.closed` above are legacy buckets retained for the
    /// `PRState`-based ordering helpers; the browse deck folds both into `.done`.
    case done
    /// Inbox-only muted group: PRs demoted by any of the four mute rules
    /// (title/branch pattern, bot author, outside focus allow-list, label match).
    /// Rendered LAST in the Inbox view, collapsed by default. Not used on the
    /// For me / Created tabs.
    case muted

    /// Section header label.
    var title: String {
        switch self {
        case .pinned:         return "Pinned"
        case .needsAttention: return "Needs attention"
        case .readyForReview: return "Ready for review"
        case .readyToMerge:   return "Ready to merge"
        case .waiting:        return "Waiting"
        case .draft:          return "Draft"
        case .merged:         return "Merged"
        case .closed:         return "Closed"
        case .postponed:      return "Postponed"
        case .done:           return "Done"
        case .muted:          return "Muted / low-priority"
        }
    }

    /// Deterministic display order used to sort sections.
    var sortIndex: Int {
        switch self {
        // Pinned always leads its group; the deck prepends it explicitly, so this
        // negative index only keeps any incidental sort consistent.
        case .pinned:         return -1
        // `.needsAttention` (author role) and `.readyForReview` (reviewer role)
        // both occupy the top slot; they never coexist in one role's list, so the
        // shared index 0 is harmless.
        case .needsAttention: return 0
        case .readyForReview: return 0
        case .readyToMerge:   return 1
        case .waiting:        return 2
        case .draft:          return 3
        case .merged:         return 4
        case .closed:         return 5
        case .postponed:      return 6
        case .done:           return 7
        case .muted:          return 8
        }
    }
}

// MARK: - ReviewReadyConfig

/// User-configurable gate for the reviewer-role "Ready for review" bucket. Each
/// flag, when ON, means the corresponding signal marks a review PR as NOT ready
/// (the author still owns it) so it drops to `.waiting`. All default ON.
///
/// Built from `MainlineSettings` and threaded into `PRSnapshot.actionGroup` so the
/// classification stays a pure function with no settings dependency of its own.
struct ReviewReadyConfig: Equatable {
    /// Merge conflicts (`mergeable == false`) → author must rebase first.
    var notReadyOnConflict: Bool
    /// Failing or erroring CI → the author's change is broken.
    var notReadyOnFailingCI: Bool
    /// Any unresolved review thread → the author hasn't addressed feedback.
    var notReadyOnUnresolvedThreads: Bool
    /// You already approved it → your review is done.
    var notReadyOnMyApproval: Bool

    static let defaults = ReviewReadyConfig(
        notReadyOnConflict: true,
        notReadyOnFailingCI: true,
        notReadyOnUnresolvedThreads: true,
        notReadyOnMyApproval: true
    )
}

// MARK: - PRSnapshot

/// Canonical diff unit — one instance per PR, stored in PRStateStore.
/// All fields are observable so PRDiffEngine can detect any transition.
struct PRSnapshot: Codable, Equatable {
    let nodeId: String              // PR node_id (stable key)
    let number: Int
    let title: String
    let htmlUrl: String
    let repoFullName: String        // "owner/repo"
    var isDraft: Bool
    var state: String               // raw REST state: "open" | "closed"
    var merged: Bool                // GraphQL PullRequest.merged
    var closed: Bool                // GraphQL PullRequest.closed
    var reviewDecision: ReviewDecision?
    var ciStatus: CIStatus
    var reviewState: ReviewState
    var commentCount: Int           // total comment count for new-comment detection
    var reviewCount: Int            // total review count for new-review detection
    /// Whether the most recent comment was authored by a bot/app. Used to filter
    /// out bot-only comment activity from the "new review or comment" notification.
    /// false when there are no comments.
    var lastCommentIsBot: Bool
    /// Whether the most recent review was authored by a bot/app. false when none.
    var lastReviewIsBot: Bool
    /// The latest comment / review was written by the viewer (a hook must not fire on your own words).
    var lastCommentIsViewer: Bool = false
    var lastReviewIsViewer: Bool = false
    var updatedAt: String           // ISO 8601
    let author: String              // PR author login
    var requestedReviewers: [String] // logins requested for review (User reviewers)
    /// Team slugs (or names) requested for review. A team request is how a PR can
    /// enter the "For me" set without the user's own login being requested.
    var requestedTeams: [String]
    /// Which tab(s) surfaced this PR. Unioned when the same PR appears in both queries.
    var tabs: Set<ReviewTab>

    // MARK: - Triage Cockpit fields (Layer A/C/B)

    /// Whether the PR has merge conflicts. nil = GitHub hasn't computed yet (treat as no conflict).
    var mergeable: Bool?

    /// The head branch name (e.g. "feat/my-feature"). Used for sensitive-branch heuristics.
    var headRefName: String

    /// The base branch this PR targets (e.g. "main", or another PR's head branch
    /// when this PR is stacked). Empty when not fetched. Load-bearing for stack
    /// detection: a PR is a child in a stack when its `baseRefName` equals another
    /// open PR's `headRefName` in the same repo (see `StackEngine`). NOT compared in
    /// `PRDiffEngine` — a rebase that changes the base is not a notifiable transition.
    var baseRefName: String

    /// Lines added in this PR (from GraphQL additions field).
    var linesAdded: Int

    /// Lines deleted in this PR (from GraphQL deletions field).
    var linesDeleted: Int

    /// Sensitive file paths populated lazily by REST `/files` fetch.
    /// nil = not yet fetched; [] = fetched but none sensitive.
    var sensitivePathFlags: [String]?

    /// Number of unresolved review threads (open conversations) on this PR,
    /// sampled from GraphQL `reviewThreads(first: 20)`. > 0 means someone left a
    /// comment/conversation that hasn't been resolved yet — a signal the PR still
    /// needs the author. Distinct from `commentCount` (which counts issue-level
    /// comments and never resolves).
    var unresolvedThreadCount: Int

    // MARK: - Repository merge capabilities

    /// Whether the PR's repository allows merge-commit merges (`allow_merge_commit`).
    /// Default true (optimistic) when the repo capability wasn't fetched.
    var mergeCommitAllowed: Bool

    /// Whether the PR's repository allows squash merges (`allow_squash_merge`).
    var squashMergeAllowed: Bool

    /// Whether the PR's repository allows rebase merges (`allow_rebase_merge`).
    var rebaseMergeAllowed: Bool

    // MARK: - Preview deployment

    /// The preview deployment URL for this PR, extracted lazily from a PR comment
    /// posted by one of `MainlineSettings.previewCommentAuthors` (Vercel's own bot
    /// or a self-hosted preview workflow). nil = no preview detected (or not yet
    /// checked). Drives the row "Preview" indicator and the `E` open-preview verb.
    /// The `vercel` prefix on these two fields is historical — it is the persisted
    /// `Codable` key, so renaming it would drop every cached URL on upgrade.
    var vercelPreviewUrl: String?

    /// The `updatedAt` value at which the preview was last checked. Used as
    /// a cache key by the poller: while a PR's `updatedAt` is unchanged the cached
    /// `vercelPreviewUrl` is carried forward (no extra comment fetch); a new commit
    /// bumps `updatedAt`, which re-triggers the check. nil = never checked.
    var vercelPreviewCheckedAt: String?

    // MARK: - Inbox mute fields (not diffed — excluded from PRDiffEngine comparisons)

    /// Labels attached to this PR (first 10, from `labels(first:10)` GraphQL field).
    /// Decoded with `decodeIfPresent` + default `[]` for backward compatibility with
    /// old persisted snapshots. NOT compared in PRDiffEngine (label changes are never
    /// a notifiable transition).
    var labels: [String]

    /// Whether this PR's author is a bot (typename == "Bot", login has `[bot]` suffix,
    /// or login matches a known bot set). Decoded with `decodeIfPresent` + default
    /// `false` for backward compat. NOT compared in PRDiffEngine.
    var authorIsBot: Bool

    /// GitHub merge-queue entry state (`QUEUED` / `AWAITING_CHECKS` / `MERGEABLE` /
    /// `UNMERGEABLE` / `LOCKED`), nil when the PR is not in a queue. Decodes with
    /// `decodeIfPresent`; NOT compared in PRDiffEngine (queueing is not notifiable).
    var mergeQueueState: String?
    /// 1-based position in the merge queue when queued and known.
    var mergeQueuePosition: Int?

    /// The PR is already in GitHub's merge queue. It is no longer waiting on you, so it is never `readyToMerge`.
    var isQueuedForMerge: Bool {
        !merged && !closed && mergeQueueState != nil
    }

    /// Whether the authenticated viewer's own latest review on this PR is an
    /// approval. Sourced from GraphQL `latestReviews`, matched against the viewer's
    /// login at map time. Drives the reviewer-role "already approved by you → not
    /// ready" gate. Decoded with `decodeIfPresent` + default `false` for backward
    /// compat. NOT compared in PRDiffEngine (a review by you is never a notifiable
    /// transition for your own attention state).
    var viewerHasApproved: Bool

    /// Whether a reviewer other than the PR author or the viewer has an APPROVED
    /// latest review and nobody has requested changes (from GraphQL
    /// `latestReviews`). Badge-only fallback for repos that don't
    /// require reviews, where GitHub leaves `reviewDecision` null so an approval
    /// would otherwise never show the Approved pill (see `approvalBadge`). Decoded
    /// with `decodeIfPresent` + default `false`. NOT compared in PRDiffEngine and
    /// deliberately NOT read by `readyToMerge` / `actionGroup`.
    var hasApproval: Bool

    /// Whether the authenticated viewer authored (or co-authored) at least one of
    /// this PR's commits. Sourced from GraphQL `commits.authors`, matched against
    /// the viewer's login at map time. Lets a PR a bot opened ON YOUR BEHALF (e.g.
    /// an agent pushing your commits under `dash0-dev[bot]`) be treated as yours —
    /// see `CommittedPRPlacement`. Decoded with `decodeIfPresent` + default `false`
    /// for backward compat. NOT compared in PRDiffEngine.
    var viewerIsCommitter: Bool

    /// Per-check results of the head commit, fetched only while a check hook exists (else empty).
    /// Feeds `PRHookEngine.checkEvents` and nothing else: NOT compared in PRDiffEngine.
    /// Decoded with `decodeIfPresent` + default `[]`.
    var checkResults: [CheckResult]
    /// Head commit the `checkResults` belong to (empty unless fetched with them). Lets a check that
    /// fails again after a push count as a new failure. `decodeIfPresent`, not in PRDiffEngine.
    var headOid: String

    /// Total lines changed in this PR.
    var totalLines: Int { linesAdded + linesDeleted }

    init(
        nodeId: String,
        number: Int,
        title: String,
        htmlUrl: String,
        repoFullName: String,
        isDraft: Bool,
        state: String,
        merged: Bool = false,
        closed: Bool = false,
        reviewDecision: ReviewDecision? = nil,
        ciStatus: CIStatus,
        reviewState: ReviewState,
        commentCount: Int,
        reviewCount: Int = 0,
        lastCommentIsBot: Bool = false,
        lastReviewIsBot: Bool = false,
        lastCommentIsViewer: Bool = false,
        lastReviewIsViewer: Bool = false,
        updatedAt: String,
        author: String,
        requestedReviewers: [String],
        requestedTeams: [String] = [],
        tabs: Set<ReviewTab> = [],
        mergeable: Bool? = nil,
        headRefName: String = "",
        baseRefName: String = "",
        linesAdded: Int = 0,
        linesDeleted: Int = 0,
        sensitivePathFlags: [String]? = nil,
        unresolvedThreadCount: Int = 0,
        mergeCommitAllowed: Bool = true,
        squashMergeAllowed: Bool = true,
        rebaseMergeAllowed: Bool = true,
        vercelPreviewUrl: String? = nil,
        vercelPreviewCheckedAt: String? = nil,
        labels: [String] = [],
        authorIsBot: Bool = false,
        mergeQueueState: String? = nil,
        mergeQueuePosition: Int? = nil,
        viewerHasApproved: Bool = false,
        hasApproval: Bool = false,
        viewerIsCommitter: Bool = false,
        checkResults: [CheckResult] = [],
        headOid: String = ""
    ) {
        self.nodeId = nodeId
        self.number = number
        self.title = title
        self.htmlUrl = htmlUrl
        self.repoFullName = repoFullName
        self.isDraft = isDraft
        self.state = state
        self.merged = merged
        self.closed = closed
        self.reviewDecision = reviewDecision
        self.ciStatus = ciStatus
        self.reviewState = reviewState
        self.commentCount = commentCount
        self.reviewCount = reviewCount
        self.lastCommentIsBot = lastCommentIsBot
        self.lastReviewIsBot = lastReviewIsBot
        self.lastCommentIsViewer = lastCommentIsViewer
        self.lastReviewIsViewer = lastReviewIsViewer
        self.updatedAt = updatedAt
        self.author = author
        self.requestedReviewers = requestedReviewers
        self.requestedTeams = requestedTeams
        self.tabs = tabs
        self.mergeable = mergeable
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.linesAdded = linesAdded
        self.linesDeleted = linesDeleted
        self.sensitivePathFlags = sensitivePathFlags
        self.unresolvedThreadCount = unresolvedThreadCount
        self.mergeCommitAllowed = mergeCommitAllowed
        self.squashMergeAllowed = squashMergeAllowed
        self.rebaseMergeAllowed = rebaseMergeAllowed
        self.vercelPreviewUrl = vercelPreviewUrl
        self.vercelPreviewCheckedAt = vercelPreviewCheckedAt
        self.labels = labels
        self.authorIsBot = authorIsBot
        self.mergeQueueState = mergeQueueState
        self.mergeQueuePosition = mergeQueuePosition
        self.viewerHasApproved = viewerHasApproved
        self.hasApproval = hasApproval
        self.viewerIsCommitter = viewerIsCommitter
        self.checkResults = checkResults
        self.headOid = headOid
    }

    // MARK: - Codable (explicit to support decodeIfPresent defaults for new fields)

    enum CodingKeys: String, CodingKey {
        case nodeId, number, title, htmlUrl, repoFullName, isDraft, state
        case merged, closed, reviewDecision, ciStatus, reviewState
        case commentCount, reviewCount, lastCommentIsBot, lastReviewIsBot, lastCommentIsViewer, lastReviewIsViewer
        case updatedAt, author, requestedReviewers, requestedTeams, tabs
        case mergeable, headRefName, baseRefName, linesAdded, linesDeleted
        case sensitivePathFlags, unresolvedThreadCount
        case mergeCommitAllowed, squashMergeAllowed, rebaseMergeAllowed
        case vercelPreviewUrl, vercelPreviewCheckedAt
        case labels, authorIsBot, mergeQueueState, mergeQueuePosition, viewerHasApproved, hasApproval, viewerIsCommitter, checkResults, headOid
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nodeId                = try c.decode(String.self,              forKey: .nodeId)
        number                = try c.decode(Int.self,                 forKey: .number)
        title                 = try c.decode(String.self,              forKey: .title)
        htmlUrl               = try c.decode(String.self,              forKey: .htmlUrl)
        repoFullName          = try c.decode(String.self,              forKey: .repoFullName)
        isDraft               = try c.decode(Bool.self,                forKey: .isDraft)
        state                 = try c.decode(String.self,              forKey: .state)
        merged                = try c.decode(Bool.self,                forKey: .merged)
        closed                = try c.decode(Bool.self,                forKey: .closed)
        reviewDecision        = try c.decodeIfPresent(ReviewDecision.self, forKey: .reviewDecision)
        ciStatus              = try c.decode(CIStatus.self,            forKey: .ciStatus)
        reviewState           = try c.decode(ReviewState.self,         forKey: .reviewState)
        commentCount          = try c.decode(Int.self,                 forKey: .commentCount)
        reviewCount           = try c.decodeIfPresent(Int.self,        forKey: .reviewCount) ?? 0
        lastCommentIsBot      = try c.decodeIfPresent(Bool.self,       forKey: .lastCommentIsBot) ?? false
        lastReviewIsBot       = try c.decodeIfPresent(Bool.self,       forKey: .lastReviewIsBot) ?? false
        lastCommentIsViewer   = try c.decodeIfPresent(Bool.self,       forKey: .lastCommentIsViewer) ?? false
        lastReviewIsViewer    = try c.decodeIfPresent(Bool.self,       forKey: .lastReviewIsViewer) ?? false
        updatedAt             = try c.decode(String.self,              forKey: .updatedAt)
        author                = try c.decode(String.self,              forKey: .author)
        requestedReviewers    = try c.decode([String].self,            forKey: .requestedReviewers)
        requestedTeams        = try c.decodeIfPresent([String].self,   forKey: .requestedTeams) ?? []
        tabs                  = try c.decodeIfPresent(Set<ReviewTab>.self, forKey: .tabs) ?? []
        mergeable             = try c.decodeIfPresent(Bool.self,       forKey: .mergeable)
        headRefName           = try c.decodeIfPresent(String.self,     forKey: .headRefName) ?? ""
        baseRefName           = try c.decodeIfPresent(String.self,     forKey: .baseRefName) ?? ""
        linesAdded            = try c.decodeIfPresent(Int.self,        forKey: .linesAdded) ?? 0
        linesDeleted          = try c.decodeIfPresent(Int.self,        forKey: .linesDeleted) ?? 0
        sensitivePathFlags    = try c.decodeIfPresent([String].self,   forKey: .sensitivePathFlags)
        unresolvedThreadCount = try c.decodeIfPresent(Int.self,        forKey: .unresolvedThreadCount) ?? 0
        mergeCommitAllowed    = try c.decodeIfPresent(Bool.self,       forKey: .mergeCommitAllowed) ?? true
        squashMergeAllowed    = try c.decodeIfPresent(Bool.self,       forKey: .squashMergeAllowed) ?? true
        rebaseMergeAllowed    = try c.decodeIfPresent(Bool.self,       forKey: .rebaseMergeAllowed) ?? true
        vercelPreviewUrl      = try c.decodeIfPresent(String.self,     forKey: .vercelPreviewUrl)
        vercelPreviewCheckedAt = try c.decodeIfPresent(String.self,    forKey: .vercelPreviewCheckedAt)
        // New inbox mute fields — backward-compat: default when absent in old snapshots
        labels                = try c.decodeIfPresent([String].self,   forKey: .labels) ?? []
        authorIsBot           = try c.decodeIfPresent(Bool.self,       forKey: .authorIsBot) ?? false
        mergeQueueState       = try c.decodeIfPresent(String.self,     forKey: .mergeQueueState)
        mergeQueuePosition    = try c.decodeIfPresent(Int.self,        forKey: .mergeQueuePosition)
        viewerHasApproved     = try c.decodeIfPresent(Bool.self,       forKey: .viewerHasApproved) ?? false
        hasApproval           = try c.decodeIfPresent(Bool.self,       forKey: .hasApproval) ?? false
        viewerIsCommitter     = try c.decodeIfPresent(Bool.self,       forKey: .viewerIsCommitter) ?? false
        checkResults          = try c.decodeIfPresent([CheckResult].self, forKey: .checkResults) ?? []
        headOid               = try c.decodeIfPresent(String.self,     forKey: .headOid) ?? ""
    }

    // MARK: - Bot detection

    /// Whether a comment/review author is a bot or GitHub App. GitHub returns
    /// `__typename == "Bot"` for app/bot authors; app committers also carry a
    /// login ending in `[bot]` (e.g. "dependabot[bot]", "coderabbitai[bot]").
    /// Pure — safe to call from the diff engine and snapshot mapping.
    static func isBot(typename: String?, login: String?) -> Bool {
        if typename == "Bot" { return true }
        if let login, login.lowercased().hasSuffix("[bot]") { return true }
        return false
    }

    // MARK: - Viewer identity

    /// Whether two GitHub logins refer to the same account.
    ///
    /// GitHub logins are case-insensitive, so `MThines` and `mthines` are one
    /// user. An empty login on EITHER side never matches: an unknown viewer must
    /// not match anybody, which preserves the intent of the `!myLogin.isEmpty`
    /// guards this helper replaced.
    ///
    /// Single source of truth for viewer-identity comparison. `inboxRole`,
    /// `reviewRequestSource`, and both `NotificationService.resolveTransition`
    /// identity checks route through it, because a non-canonical stored
    /// `githubUsername` was silently suppressing notifications: a case-sensitive
    /// `pr.author == myLogin` made `MThines` vs the API's `mthines` behave
    /// exactly like an empty login — no CI notifications at all, and your own new
    /// PRs demoted to the reviewer path.
    ///
    /// Pure — no I/O, safe to call from any thread.
    static func loginsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        return lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }

    // MARK: - Canonical ordering

    /// The single shared comparator used everywhere PRs are listed.
    ///
    /// Primary key: `classifiedState.sortIndex` ascending — Open(0) / InReview(1) /
    /// Approved(2) rank above Draft(3), which ranks above Merged(4) / Closed(5).
    /// This guarantees drafts never appear above non-draft open PRs.
    /// Secondary key: `updatedAt` descending (most recently updated first).
    static func triageOrder(_ lhs: PRSnapshot, _ rhs: PRSnapshot) -> Bool {
        let li = lhs.classifiedState.sortIndex
        let ri = rhs.classifiedState.sortIndex
        if li != ri { return li < ri }
        return lhs.updatedAt > rhs.updatedAt
    }

    // MARK: - Classification

    /// Classify the PR into one of the six display buckets.
    var classifiedState: PRState {
        if merged { return .merged }
        if closed { return .closed }        // closed && !merged (merged handled above)
        if isDraft { return .draft }        // open && draft
        switch reviewDecision {
        case .approved:         return .approved
        case .changesRequested: return .inReview
        case .reviewRequired, .none:
            // No decision yet. If reviews exist but no formal decision, treat as In Review.
            return reviewState == .changesRequested ? .inReview : .open
        }
    }

    /// Classify the PR into a display bucket while IGNORING `isDraft` — same
    /// branch logic as `classifiedState`, minus the draft short-circuit. Used for
    /// mixed grouping so a shown draft lands in its real state group (Open,
    /// Approved, etc.) rather than a separate Draft section. Does NOT replace
    /// `classifiedState`, which other code (needs-human, triageOrder) still uses.
    var underlyingState: PRState {
        if merged { return .merged }
        if closed { return .closed }        // closed && !merged (merged handled above)
        switch reviewDecision {
        case .approved:         return .approved
        case .changesRequested: return .inReview
        case .reviewRequired, .none:
            // No decision yet. If reviews exist but no formal decision, treat as In Review.
            return reviewState == .changesRequested ? .inReview : .open
        }
    }

    /// Which approval pill (if any) a row shows. `.approved` = GitHub's aggregate
    /// `reviewDecision` is APPROVED (the PR is cleared to merge as far as reviews go),
    /// or — only when `reviewDecision` is null, i.e. the repo doesn't require reviews —
    /// another reviewer's latest review is an approval (`hasApproval`); a
    /// `REVIEW_REQUIRED` decision never takes that fallback;
    /// `.approvedByYou` = you approved but the aggregate isn't APPROVED yet (still
    /// waiting on other required reviewers). Merged/closed PRs show neither.
    /// Deliberately independent of CI / conflicts / threads: those render as their
    /// own signals next to it, so "approved but blocked" reads as pill + blocker.
    enum ApprovalBadgeKind: Equatable { case approved, approvedByYou }

    var approvalBadge: ApprovalBadgeKind? {
        guard !merged, !closed else { return nil }
        if reviewDecision == .approved { return .approved }
        if reviewDecision == nil && hasApproval { return .approved }
        if viewerHasApproved { return .approvedByYou }
        return nil
    }

    /// Open PR with a known merge conflict (`mergeable == false`). `nil` mergeability
    /// ("GitHub still computing") is NOT a conflict.
    var hasMergeConflict: Bool {
        mergeable == false && !merged && !closed
    }

    /// Whether the PR is eligible for a one-click inline Merge: approved, cleanly
    /// mergeable, green CI, and open (non-draft, not merged/closed). Gates the
    /// inline Merge button on PR rows. The button still routes through the same
    /// write-action confirm path (`performAction(.merge)`); this only decides
    /// visibility.
    var readyToMerge: Bool {
        reviewDecision == .approved
            && mergeable == true
            && ciStatus == .success
            && !isDraft
            && !merged
            && !closed
            && !isQueuedForMerge
    }

    /// Human-readable reason this PR is NOT ready to merge, or `nil` when
    /// `readyToMerge` is true. Mirrors the `readyToMerge` gate and surfaces the
    /// FIRST failing condition in priority order, so the deck can explain (via a
    /// toast) why the Merge verb is unavailable instead of silently no-op'ing.
    /// The `nil` case is exactly `readyToMerge == true`.
    var mergeBlockReason: String? {
        if merged { return "already merged" }
        if closed { return "closed" }
        if isDraft { return "still a draft" }
        if mergeable == false { return "has merge conflicts" }
        if mergeQueueState != nil { return "already in the merge queue" }
        if mergeable == nil { return "GitHub is still checking mergeability" }
        if ciStatus != .success { return "CI hasn't passed" }
        if reviewDecision != .approved {
            // The row shows the Approved pill off `hasApproval`; say why Merge is still off.
            return reviewDecision == nil && (hasApproval || viewerHasApproved)
                ? "GitHub reports no review decision for this repo"
                : "not approved yet"
        }
        return nil
    }

    /// Whether an OPEN, non-draft PR still needs the user's attention:
    /// failing/erroring CI, changes formally requested, OR at least one unresolved
    /// review thread (a pending/open conversation). Deliberately does NOT consider
    /// `mergeable == false` — merge conflicts happen constantly and aren't an
    /// attention driver. This is the single source of truth shared by the list's
    /// "Needs attention" group and the "Needs a Human" bucket.
    var needsAttention: Bool {
        guard !merged, !closed, !isDraft else { return false }
        if ciStatus == .failure || ciStatus == .error { return true }
        if reviewDecision == .changesRequested { return true }
        if unresolvedThreadCount > 0 { return true }
        return false
    }

    /// Author-role attention: whether an OPEN PR YOU authored is blocked on YOU.
    /// Same signals as the role-agnostic `needsAttention` PLUS merge conflicts —
    /// resolving a conflict on your own PR is a manual action you must take.
    /// Evaluated ignoring `isDraft` so a shown draft lands in its real group.
    var authorNeedsAttention: Bool {
        guard !merged, !closed else { return false }
        if ciStatus == .failure || ciStatus == .error { return true }
        if reviewDecision == .changesRequested { return true }
        if unresolvedThreadCount > 0 { return true }
        if mergeable == false { return true }
        return false
    }

    /// Reviewer-role readiness: whether this PR is genuinely ready for YOUR review,
    /// i.e. none of the enabled "author still owns it" signals fire. Drafts are
    /// never ready. `reviewDecision == .changesRequested` always marks it not ready
    /// (the author owes a follow-up) regardless of `config`; the other four signals
    /// are individually gated by `config` (all default ON).
    func readyForMyReview(_ config: ReviewReadyConfig) -> Bool {
        guard !merged, !closed, !isDraft else { return false }
        if reviewDecision == .changesRequested { return false }
        if config.notReadyOnConflict && mergeable == false { return false }
        if config.notReadyOnFailingCI && (ciStatus == .failure || ciStatus == .error) { return false }
        if config.notReadyOnUnresolvedThreads && unresolvedThreadCount > 0 { return false }
        if config.notReadyOnMyApproval && viewerHasApproved { return false }
        return true
    }

    /// The ROLE-AWARE actionability section this PR belongs to (first match wins).
    ///
    /// The role is derived from `inboxRole(myLogin:)`: a PR you authored uses the
    /// author buckets (`.needsAttention` / `.readyToMerge` / `.waiting`); a PR you
    /// were asked to review uses the reviewer buckets (`.readyForReview` /
    /// `.waiting`). See the `ActionGroup` doc comment for the full contract.
    ///
    /// - Parameters:
    ///   - splitDrafts: when true, an open draft is routed to its own `.draft`
    ///     group; when false, an open draft is placed in the actionability group
    ///     implied by its non-draft signal (distinguished by the Draft badge).
    ///   - myLogin: the authenticated user's login, used to pick the role.
    ///   - reviewReady: which signals gate the reviewer-role "Ready for review"
    ///     bucket (all default ON).
    func actionGroup(
        splitDrafts: Bool,
        myLogin: String,
        reviewReady: ReviewReadyConfig,
        committedPlacement: CommittedPRPlacement
    ) -> ActionGroup {
        if merged { return .merged }
        if closed { return .closed }
        if splitDrafts && isDraft { return .draft }

        switch inboxRole(myLogin: myLogin, committedPlacement: committedPlacement) {
        case .yourPRs:
            if authorNeedsAttention { return .needsAttention }
            if reviewDecision == .approved && mergeable == true && ciStatus == .success && !isQueuedForMerge {
                return .readyToMerge
            }
            return .waiting
        case .needsYourReview:
            return readyForMyReview(reviewReady) ? .readyForReview : .waiting
        }
    }

    /// Whether this PR needs YOUR time right now, role-aware — the single predicate
    /// behind the menu-bar "needs attention" badge. Author role → blocked on you
    /// (`authorNeedsAttention`); reviewer role → ready for your review
    /// (`readyForMyReview`). Merged/closed PRs never count.
    func needsMyTime(
        myLogin: String,
        reviewReady: ReviewReadyConfig,
        committedPlacement: CommittedPRPlacement
    ) -> Bool {
        guard !merged, !closed else { return false }
        switch inboxRole(myLogin: myLogin, committedPlacement: committedPlacement) {
        case .yourPRs:         return authorNeedsAttention
        case .needsYourReview: return readyForMyReview(reviewReady)
        }
    }

    /// Why this PR is in the "For me" set, from the point of view of `myLogin`.
    /// `.direct` when the user is personally a requested reviewer; `.team` when
    /// only a team the user belongs to is requested (the PR was pulled in by a
    /// team request); `.none` otherwise.
    ///
    /// The reviewer match is case-insensitive via `loginsMatch` — GitHub logins
    /// are, and a case mismatch here silently demoted a DIRECT request to the
    /// quieter `.team` branch (or to `.none`).
    func reviewRequestSource(myLogin: String) -> ReviewRequestSource {
        if requestedReviewers.contains(where: { PRSnapshot.loginsMatch($0, myLogin) }) {
            return .direct
        }
        if !requestedTeams.isEmpty {
            return .team
        }
        return .none
    }

    // MARK: - Repo owner

    /// The repo owner — the `owner` of `owner/repo`. Empty when `repoFullName`
    /// carries no `/` (a malformed name has no owner segment). Single source of
    /// truth for org derivation (scope chips, per-org review focus) so call sites
    /// don't each re-split `repoFullName`.
    var org: String {
        guard let slash = repoFullName.firstIndex(of: "/") else { return "" }
        return String(repoFullName[..<slash])
    }

    // MARK: - Inbox role

    /// The role this PR plays in the Inbox view, from the point of view of `myLogin`.
    /// A PR where the user is a requested reviewer but NOT the author belongs to
    /// "Needs your review"; a PR the user authored belongs to "Your PRs".
    /// Pure — no I/O, safe to call from any thread.
    ///
    /// The author match is case-insensitive (GitHub logins are), matching the
    /// sibling `viewerHasApproved` normalization in `GitHubClient.makeSnapshot`.
    /// Since `actionGroup` / `needsMyTime` now route grouping AND the menu-bar badge
    /// off this role, a non-canonical `githubUsername` case must not misfile your
    /// own PRs into the reviewer role. Shares `loginsMatch` with
    /// `reviewRequestSource` and `NotificationService.resolveTransition`.
    ///
    /// With `committedPlacement == .yourPRs`, a PR you committed to but did not
    /// open (`viewerIsCommitter`) is ALSO "Your PRs" — a bot opening your PR must
    /// not demote it to the reviewer role.
    func inboxRole(myLogin: String, committedPlacement: CommittedPRPlacement) -> InboxRole {
        if PRSnapshot.loginsMatch(author, myLogin) { return .yourPRs }
        if committedPlacement == .yourPRs && viewerIsCommitter { return .yourPRs }
        return .needsYourReview
    }

    /// Whether the Inbox mute RULES are skipped for this PR: a PR you committed to
    /// is your work, so it never lands in Muted — unless placement is `.standard`
    /// (explicitly "no special treatment"). A manual mute override still applies;
    /// that is enforced by the caller (`PRManager.effectiveMuted`).
    func exemptFromMuteRules(committedPlacement: CommittedPRPlacement) -> Bool {
        viewerIsCommitter && committedPlacement != .standard
    }

    /// Whether this PR is YOUR work for notification purposes: you opened it, or
    /// you committed to it and placement isn't `.standard`. Drives the "New PR
    /// opened by me" routing and CI banners in `NotificationService`.
    func isViewersWork(myLogin: String, committedPlacement: CommittedPRPlacement) -> Bool {
        PRSnapshot.loginsMatch(author, myLogin)
            || exemptFromMuteRules(committedPlacement: committedPlacement)
    }

    /// Whether this PR floats to the top of its section: a PR you committed to,
    /// kept in the reviewer role by `.prioritizedReview`.
    func isPrioritizedCommit(myLogin: String, committedPlacement: CommittedPRPlacement) -> Bool {
        committedPlacement == .prioritizedReview
            && viewerIsCommitter
            && inboxRole(myLogin: myLogin, committedPlacement: committedPlacement) == .needsYourReview
    }
}

// MARK: - Classification self-checks (DEBUG)

#if DEBUG
/// Lightweight, dependency-free assertions for the role-aware `actionGroup`
/// classification. Mirrors `InboxMuteEngine.runSelfChecks()` — invoked once at
/// launch so a logic regression trips an assertion in a debug build without a
/// full XCTest target.
enum PRClassificationChecks {
    private static func make(
        author: String,
        reviewDecision: ReviewDecision? = nil,
        ciStatus: CIStatus = .success,
        mergeable: Bool? = true,
        unresolvedThreadCount: Int = 0,
        isDraft: Bool = false,
        mergeQueueState: String? = nil,
        viewerHasApproved: Bool = false,
        hasApproval: Bool = false,
        requestedReviewers: [String] = [],
        requestedTeams: [String] = [],
        viewerIsCommitter: Bool = false
    ) -> PRSnapshot {
        PRSnapshot(
            nodeId: "n", number: 1, title: "t", htmlUrl: "u", repoFullName: "o/r",
            isDraft: isDraft, state: "open", reviewDecision: reviewDecision,
            ciStatus: ciStatus, reviewState: .none, commentCount: 0,
            updatedAt: "", author: author, requestedReviewers: requestedReviewers,
            requestedTeams: requestedTeams,
            mergeable: mergeable, unresolvedThreadCount: unresolvedThreadCount,
            mergeQueueState: mergeQueueState,
            viewerHasApproved: viewerHasApproved,
            hasApproval: hasApproval,
            viewerIsCommitter: viewerIsCommitter
        )
    }

    static func run() {
        let me = "me"
        let cfg = ReviewReadyConfig.defaults

        func group(_ pr: PRSnapshot) -> ActionGroup {
            pr.actionGroup(splitDrafts: false, myLogin: me, reviewReady: cfg, committedPlacement: .yourPRs)
        }

        // Author role — merge conflict now routes to Needs attention.
        assert(group(make(author: me, mergeable: false)) == .needsAttention,
               "author + conflict → needsAttention")
        // Author role — clean, awaiting review → Waiting.
        assert(group(make(author: me, reviewDecision: .reviewRequired)) == .waiting,
               "author + awaiting review → waiting")
        // Author role — approved + clean + green but already queued → Waiting.
        assert(group(make(author: me, reviewDecision: .approved, mergeQueueState: "QUEUED")) == .waiting,
               "author + approved + in merge queue → waiting")
        assert(!make(author: me, reviewDecision: .approved, mergeQueueState: "QUEUED").readyToMerge,
               "queued PR is never readyToMerge")
        assert(make(author: me, reviewDecision: .approved, mergeQueueState: "QUEUED").mergeBlockReason
               == "already in the merge queue",
               "queued PR explains why Merge is off")
        assert(make(author: me, reviewDecision: .approved, mergeable: false, mergeQueueState: "QUEUED").mergeBlockReason
               == "has merge conflicts",
               "a conflict is reported before the queue state")
        // Author role — approved + clean + green → Ready to merge.
        assert(group(make(author: me, reviewDecision: .approved)) == .readyToMerge,
               "author + approved + clean → readyToMerge")

        // Approval pill + conflict pill are independent of CI / threads.
        assert(make(author: me, reviewDecision: .approved, ciStatus: .failure).approvalBadge == .approved,
               "approved + failing CI still shows Approved")
        assert(make(author: me, reviewDecision: .approved, mergeable: false).approvalBadge == .approved
               && make(author: me, reviewDecision: .approved, mergeable: false).hasMergeConflict,
               "approved + conflict → Approved pill AND Conflicts pill")
        assert(make(author: me, reviewDecision: .reviewRequired).approvalBadge == nil,
               "awaiting review → no approval pill")
        assert(make(author: "someone", reviewDecision: .reviewRequired, viewerHasApproved: true).approvalBadge == .approvedByYou,
               "only you approved → You approved")
        // Badge-only fallback: another reviewer's approval counts only when the repo
        // reports no decision (reviews not required); never on REVIEW_REQUIRED, and it
        // must not make the PR merge-ready.
        assert(make(author: "someone", reviewDecision: nil, hasApproval: true).approvalBadge == .approved,
               "no decision + teammate approval → Approved pill")
        assert(make(author: "someone", reviewDecision: .reviewRequired, hasApproval: true).approvalBadge == nil,
               "REVIEW_REQUIRED + partial approval → no Approved pill")
        assert(make(author: me, reviewDecision: nil, hasApproval: true).mergeBlockReason
               == "GitHub reports no review decision for this repo",
               "pill says Approved while Merge is off → the toast explains why")
        assert(make(author: "someone", reviewDecision: nil, viewerHasApproved: true).mergeBlockReason
               == "GitHub reports no review decision for this repo",
               "only you approved on a no-decision repo → the toast explains why Merge is off")
        assert(!make(author: me, reviewDecision: nil, hasApproval: true).readyToMerge,
               "fallback approval never makes a PR ready to merge")
        assert(!make(author: me, mergeable: nil).hasMergeConflict,
               "unknown mergeability is not a conflict")

        // Reviewer role — clean, no signals → Ready for review.
        assert(group(make(author: "someone")) == .readyForReview,
               "reviewer + clean → readyForReview")
        // Reviewer role — each not-ready signal drops it to Waiting.
        assert(group(make(author: "someone", mergeable: false)) == .waiting,
               "reviewer + conflict → waiting")
        assert(group(make(author: "someone", ciStatus: .failure)) == .waiting,
               "reviewer + failing CI → waiting")
        assert(group(make(author: "someone", unresolvedThreadCount: 2)) == .waiting,
               "reviewer + unresolved threads → waiting")
        assert(group(make(author: "someone", viewerHasApproved: true)) == .waiting,
               "reviewer + approved by me → waiting")
        assert(group(make(author: "someone", reviewDecision: .changesRequested)) == .waiting,
               "reviewer + changes requested → waiting")

        // Reviewer role — a disabled gate keeps the signal from demoting.
        var relaxed = ReviewReadyConfig.defaults
        relaxed.notReadyOnMyApproval = false
        assert(make(author: "someone", viewerHasApproved: true)
            .actionGroup(splitDrafts: false, myLogin: me, reviewReady: relaxed, committedPlacement: .yourPRs) == .readyForReview,
               "reviewer + approved-by-me gate OFF → readyForReview")

        // MARK: Viewer identity — GitHub logins are case-insensitive.
        assert(PRSnapshot.loginsMatch("MThines", "mthines"),
               "logins differing only in case are the same account")
        assert(PRSnapshot.loginsMatch("mthines", "mthines"), "identical logins match")
        assert(!PRSnapshot.loginsMatch("", "mthines"), "empty lhs never matches")
        assert(!PRSnapshot.loginsMatch("mthines", ""), "empty rhs never matches")
        assert(!PRSnapshot.loginsMatch("", ""), "two empty logins never match")
        assert(!PRSnapshot.loginsMatch("mthines", "someone"), "different logins never match")

        // A differently-cased stored login must still file your own PR under
        // "Your PRs" — this is the visible side-symptom of the notification bug.
        assert(make(author: "mthines").inboxRole(myLogin: "MThines", committedPlacement: .yourPRs) == .yourPRs,
               "case-mismatched author still resolves to the author role")
        assert(make(author: "someone").inboxRole(myLogin: "MThines", committedPlacement: .yourPRs) == .needsYourReview,
               "someone else's PR resolves to the reviewer role")
        assert(make(author: "mthines").inboxRole(myLogin: "", committedPlacement: .yourPRs) == .needsYourReview,
               "an unknown viewer never claims authorship")

        // MARK: Committed-to PRs — a bot opening YOUR PR (viewerIsCommitter).
        let botPR = make(author: "dash0-dev", reviewDecision: .reviewRequired, viewerIsCommitter: true)
        assert(botPR.inboxRole(myLogin: me, committedPlacement: .yourPRs) == .yourPRs,
               "committed-to PR is yours under .yourPRs")
        assert(group(botPR) == .waiting,
               "committed-to PR under .yourPRs uses the author buckets")
        assert(botPR.inboxRole(myLogin: me, committedPlacement: .prioritizedReview) == .needsYourReview,
               "committed-to PR stays a review under .prioritizedReview")
        assert(botPR.inboxRole(myLogin: me, committedPlacement: .standard) == .needsYourReview,
               "committed-to PR is grouped by author under .standard")
        assert(botPR.exemptFromMuteRules(committedPlacement: .yourPRs)
            && botPR.exemptFromMuteRules(committedPlacement: .prioritizedReview),
               "committed-to PR is never rule-muted unless placement is .standard")
        assert(!botPR.exemptFromMuteRules(committedPlacement: .standard),
               ".standard gives a committed-to PR no mute exemption")
        assert(!make(author: "someone").exemptFromMuteRules(committedPlacement: .yourPRs),
               "a PR you did not commit to gets no mute exemption")
        assert(botPR.isPrioritizedCommit(myLogin: me, committedPlacement: .prioritizedReview),
               "committed-to review floats under .prioritizedReview")
        assert(!botPR.isPrioritizedCommit(myLogin: me, committedPlacement: .yourPRs)
            && !botPR.isPrioritizedCommit(myLogin: me, committedPlacement: .standard),
               "only .prioritizedReview floats a committed-to PR")
        assert(!make(author: me, viewerIsCommitter: true)
            .isPrioritizedCommit(myLogin: me, committedPlacement: .prioritizedReview),
               "your own authored PR is never a 'prioritized review'")

        // MARK: Review-request source — a DIRECT request must not be demoted to
        // .team (which is quiet by default) just because the case differs.
        assert(make(author: "someone", requestedReviewers: ["mthines"])
            .reviewRequestSource(myLogin: "MThines") == .direct,
               "case-mismatched direct reviewer is still .direct")
        assert(make(author: "someone", requestedReviewers: ["mthines"], requestedTeams: ["ai"])
            .reviewRequestSource(myLogin: "MThines") == .direct,
               "a direct request outranks a coincident team request")
        assert(make(author: "someone", requestedTeams: ["ai"])
            .reviewRequestSource(myLogin: "MThines") == .team,
               "team-only request is .team")
        // Spelled out to avoid any `Optional.none` ambiguity at the call site.
        assert(make(author: "someone")
            .reviewRequestSource(myLogin: "MThines") == ReviewRequestSource.none,
               "no reviewer and no team is .none")
        assert(make(author: "someone", requestedReviewers: ["mthines"])
            .reviewRequestSource(myLogin: "") == ReviewRequestSource.none,
               "an unknown viewer is never a direct reviewer")
    }
}
#endif
