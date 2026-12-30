import Foundation
import Combine
import AppKit

// MARK: - WriteAction

/// All write-path actions available in the triage deck.
enum WriteAction {
    case approve(PRSnapshot)
    case merge(PRSnapshot)
    case requestChanges(PRSnapshot)
    case markReady(PRSnapshot)
    case convertToDraft(PRSnapshot)
    case close(PRSnapshot)
    case reopen(PRSnapshot)
    case snooze(PRSnapshot, until: Date)
    case unsnooze(PRSnapshot)
    case markSeen(PRSnapshot)
    case dismiss(PRSnapshot)
}

// MARK: - UsernameFetchError

/// Why resolving the authenticated GitHub login failed. Typed so the UI can
/// explain the degradation instead of the old `try?` silently discarding it —
/// an unresolved login disables every CI notification.
///
/// Declared at file scope (not nested in the `@MainActor` `PRManager`) so the
/// `nonisolated` fetch can throw it without any actor-isolation question.
enum UsernameFetchError: LocalizedError {
    case badURL
    case transport(String)
    case httpStatus(Int)
    case undecodable
    case emptyLogin

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "Couldn't build the GitHub user request."
        case .transport(let detail):
            return "Couldn't reach GitHub: \(detail)"
        case .httpStatus(401), .httpStatus(403):
            return "GitHub rejected the token when looking up your username. Re-import or re-paste it."
        case .httpStatus(let code):
            return "GitHub returned HTTP \(code) when looking up your username."
        case .undecodable:
            return "GitHub's user response couldn't be read."
        case .emptyLogin:
            return "GitHub returned an empty username."
        }
    }
}

// MARK: - PRManager

/// @MainActor orchestrator that owns all services and drives the polling lifecycle.
/// Exposed to SwiftUI views via @StateObject.
@MainActor
final class PRManager: ObservableObject {
    // MARK: - Published state (consumed by MenuBarView)

    @Published var prs: [PRSnapshot] = []

    /// DISPLAY-ONLY recently-completed PRs (merged / closed-not-merged), populated
    /// each poll by `PRPoller.fetchDonePRs` via the `onDonePRs` sink. These are
    /// kept ENTIRELY separate from `prs` (which is the open, diff-engine-backed
    /// set): they never pass through `PRStateStore` / `PRDiffEngine` /
    /// notifications, never affect the badge / needs-attention counts, and never
    /// fire a "new PR" banner. No longer rendered as a deck section (Merged / Closed come
    /// from `finishedPRs`); still feeds merged/closed hooks and auto-unpin-on-merge.
    @Published var donePRs: [PRSnapshot] = []

    /// Merged / Closed PRs for the deck's state menu, cached PER STATE and fetched ON DEMAND
    /// by `refreshFinished` — never from the poll loop, so the GraphQL budget is untouched
    /// while the filter stays Open. Display-only like `donePRs`. Switching states shows the
    /// cached list at once and revalidates in the background (stale-while-revalidate).
    @Published private var finishedCache: [PRStateFilter: (prs: [PRSnapshot], at: Date)] = [:]
    @Published private var finishedLoadingStates: Set<PRStateFilter> = []
    @Published var finishedError: String?
    /// True while the CURRENT state's list is being fetched (the deck shows a spinner only
    /// when it has nothing cached to show).
    var finishedLoading: Bool { finishedLoadingStates.contains(settings.prStateFilter) }

    @Published var statusMessage: String = "Starting…"
    /// The GitHub rate limit being waited out (nil = none). Drives the header banner.
    @Published var rateLimit: RateLimitHit?
    /// When data last fully synced — shown beside the banner so stale rows are labelled.
    @Published var lastSyncAt: Date?
    @Published var hasToken: Bool = false
    @Published var tokenInvalid: Bool = false
    @Published var isRefreshing: Bool = false

    /// Why the GitHub login could not be resolved, or `nil` when it is known.
    ///
    /// `settings.githubUsername` is load-bearing far beyond cosmetics: an unknown
    /// login makes `NotificationService.resolveTransition` drop EVERY CI
    /// notification and misfiles your own PRs into the reviewer role. The fetch
    /// used to swallow all errors via `try?`, so that degradation was invisible.
    /// Surfaced in Settings → GitHub.
    @Published var usernameError: String?

    /// Whether macOS will actually deliver notification banners. Refreshed at
    /// launch and whenever the Notifications settings pane appears, so a change
    /// made in System Settings while the app runs is picked up.
    @Published var notificationAuthorization: NotificationAuthorizationState = .unknown
    /// Why the last Settings-driven permission request failed, or `nil`. macOS
    /// can reject a request with no prompt at all (e.g. an invalid bundle
    /// signature), which otherwise looks like a dead button.
    @Published var notificationRequestError: String?

    /// True once the poller has been started. Guards `start()` against being
    /// invoked twice (label `.task` + popover-content `.task`) which would
    /// otherwise spawn a second poll loop or re-request authorization.
    private var didStart: Bool = false

    /// PRs the user has not yet looked at. Persisted across launches.
    @Published var unreadPRIds: Set<String> = []

    /// The PR whose peek overlay is currently shown (Space / "View Details"), or
    /// `nil` when no peek is open. Lifted out of `TriageDeckView` so the overlay
    /// can be presented at the panel level in `MenuBarView` — a modal peek belongs
    /// above the whole popover, not anchored inside the scrolling deck content,
    /// so it can use the full panel height instead of the short deck's bounds.
    @Published var peekPR: PRSnapshot?

    /// Whether the in-app search field is open. Toggled by the `search` shortcut
    /// (from `TriageDeckView`) and the field's own close/Esc. When true,
    /// `MenuBarView` renders the search field and the deck shows a flat results
    /// list filtered by `searchQuery`.
    @Published var searchActive: Bool = false

    /// The live search query. Filters `searchBasePRs` via `PRSearchFilter`.
    @Published var searchQuery: String = ""

    /// Bumped every time the search field should (re)claim keyboard focus. Distinct
    /// from `searchActive` so pressing the search key while the field is already open
    /// (but focus has returned to the deck) still refocuses it — `MenuBarView`
    /// observes this token, not just the on/off flag.
    @Published var searchFocusToken: Int = 0

    /// PRs fetched on demand for search (a pasted PR URL that points outside the
    /// current tab's local set). `MenuBarView` merges these into the results.
    /// Cleared when search closes.
    @Published var searchFetchedPRs: [PRSnapshot] = []

    /// Keys (`owner/repo#number`) of on-demand fetches currently in flight, so a
    /// second keystroke on the same URL doesn't kick off a duplicate request.
    private var searchFetchInFlight: Set<String> = []

    // MARK: - Prompt templates

    /// `~/.config/mainline` prompt templates + harness config (Settings → Prompts).
    let promptStore = PromptTemplateStore()
    private var focusedAmpPR: AmpThreadLookup.Request?
    private var openingAgentSession = false

    /// Open one PR's existing conversation without invoking a prompt harness.
    func openAgentSession(for pr: PRSnapshot) {
        guard FeatureFlagRegistry.sessionReuseEnabled, settings.offerSessionContinuation else {
            showInfoToast("Enable session reuse in Settings → Prompts and Experiments first.",
                          symbol: "bubble.left.and.bubble.right", seconds: 6)
            return
        }
        guard !openingAgentSession else { return }
        openingAgentSession = true
        showInfoToast("Finding agent session…", symbol: "bubble.left.and.bubble.right", seconds: 3)
        Task {
            defer { openingAgentSession = false }
            let config = promptStore.config
            let ampId: String?
            if config.harnesses["amp"]?.canResumeSession == true {
                ampId = await AmpThreadLookupCache.shared.lookup(
                    AmpThreadLookup.Request(repo: pr.repoFullName, number: pr.number))?.id
            } else {
                ampId = nil
            }
            let agent0Id: String?
            if ampId == nil, config.harnesses["agent0"]?.canResumeSession == true {
                agent0Id = await Agent0ThreadCache.shared.lookup(pr)
            } else {
                agent0Id = nil
            }
            let target = PromptTarget(anchor: pr, members: [pr], wholeStack: false)
            guard let session = PromptEngine.continueSession(
                for: target, enabled: FeatureFlagRegistry.sessionReuseEnabled && settings.offerSessionContinuation,
                registry: SessionRegistry.load(), config: promptStore.config,
                ampThreadId: ampId, agent0ThreadId: agent0Id) else {
                TelemetryService.shared.recordAgentSessionOpen(.noSession)
                showInfoToast("No agent session found for this PR.", symbol: "bubble.left.and.bubble.right", seconds: 6)
                return
            }
            guard let url = PromptEngine.sessionURL(agent: session.agent, sessionId: session.sessionId) else {
                TelemetryService.shared.recordAgentSessionOpen(.noWebSurface)
                showInfoToast("This session has no web surface. Use Run Prompt to continue it.",
                              symbol: "bubble.left.and.bubble.right", seconds: 6)
                return
            }
            if NSWorkspace.shared.open(url) {
                TelemetryService.shared.recordAgentSessionOpen(.opened)
            } else {
                TelemetryService.shared.recordAgentSessionOpen(.openFailed)
                showInfoToast("Couldn’t open the agent session.", symbol: "exclamationmark.triangle", seconds: 6)
            }
        }
    }

    // MARK: - PR hooks (templates with `on:`)

    var hookThrottle = PRHookEngine.Throttle()
    /// Starts per hook and PR/issue, for `max-runs:`; persisted in `~/.config/mainline/hook-runs.json`.
    var hookRuns = HookRunLedger.load()
    /// Hooks waiting out their countdown, by hook-run id (the notification's identifier).
    var pendingHooks: [String: Task<Void, Never>] = [:]
    /// Every PR id the live store has held (open PRs), so a Done-set PR is only news if we saw it open.
    var seenOpenIds: Set<String> = []
    /// Done-set PRs already handled; the first Done set of a launch only fills it (nothing fires).
    var firedDoneIds: Set<String> = []
    var doneHooksArmed = false

    /// What the prompt-template picker is open for (a PR, or its whole stack), or `nil`.
    /// Presented at the panel level in `MenuBarView`, like `peekPR`; the deck only sets it.
    @Published var promptPickerTarget: PromptTarget?

    /// Renders `template` for `target` and starts its harness. Failures — including a
    /// harness whose command/url lacks `{{prompt}}` — surface as a toast, never silently.
    /// `resumeSessionId` continues a recorded session (the picker's "Continue session"
    /// choice) instead of starting fresh; nil for every other caller.
    func runPromptTemplate(_ template: PromptTemplate, on target: PromptTarget, resumeSessionId: String? = nil) {
        let config = promptStore.config
        // A picker has already chosen a harness (`resolved(for:)`); otherwise use the default,
        // falling back to the first harness that can run.
        let template = PromptEngine.effective(template, config: config)
        do {
            if let error = PromptEngine.blockingErrors(template, config: config).first { throw error }
            let context = target.context
            let prompt = try PromptEngine.renderBody(template, context: context)
            // An issue prompt never checks out: `gh pr checkout` has no meaning for an issue.
            let summary = try PromptLauncher.run(
                prompt: prompt, harnessKey: template.harness, checkout: target.runsCheckout(template.checkout),
                repo: target.repoFullName, context: context, config: config, terminal: settings.promptTerminal,
                resumeSessionId: resumeSessionId, model: template.model)
            TelemetryService.shared.recordTriageInteraction(
                target.isIssue ? "run_prompt_template_issue"
                    : target.isStack ? "run_prompt_template_stack" : "run_prompt_template")
            TelemetryService.shared.recordAgentRun(origin: "prompt_template", subject: target.isIssue ? "issue" : "pr",
                                                   scope: target.telemetryScope, result: "success")
            showInfoToast(summary + (target.isStack ? " · \(target.count) \(target.isIssue ? "issues" : "PRs")" : ""),
                          symbol: "terminal", seconds: 4)
        } catch {
            TelemetryService.shared.recordAgentRun(origin: "prompt_template", subject: target.isIssue ? "issue" : "pr",
                                                   scope: target.telemetryScope, result: "failure",
                                                   errorType: PromptError.telemetryType(of: error))
            showInfoToast(error.localizedDescription, symbol: "exclamationmark.triangle", seconds: 8)
        }
    }

    /// Starts `harnessKey` with a free-typed prompt about `target` (no template, no checkout).
    /// `resumeSessionId` continues a recorded session instead of starting fresh; nil for
    /// every caller except the picker's "Continue session" choice.
    func runCustomPrompt(_ typed: String, harnessKey: String, on target: PromptTarget, resumeSessionId: String? = nil) {
        let config = promptStore.config
        do {
            if let error = PromptEngine.validate(harnessKey: harnessKey, config: config).first { throw error }
            let context = target.context
            // Only the PR prefix is a template; the typed text is literal, so a question
            // about a Helm / Jinja `{{ … }}` template launches instead of failing.
            let prefix = PromptEngine.customBody("", issue: target.isIssue)
            let rendered = try PromptEngine.substitute(prefix, context: context) + typed
            let prompt = PromptEngine.withStackContext(rendered, source: prefix, context: context)
            let summary = try PromptLauncher.run(
                prompt: prompt, harnessKey: harnessKey, checkout: false,
                repo: target.repoFullName, context: context, config: config, terminal: settings.promptTerminal,
                resumeSessionId: resumeSessionId)
            TelemetryService.shared.recordTriageInteraction(
                target.isIssue ? "run_custom_prompt_issue"
                    : target.isStack ? "run_custom_prompt_stack" : "run_custom_prompt")
            TelemetryService.shared.recordAgentRun(origin: "prompt_custom", subject: target.isIssue ? "issue" : "pr",
                                                   scope: target.telemetryScope, result: "success")
            showInfoToast(summary + (target.isStack ? " · \(target.count) \(target.isIssue ? "issues" : "PRs")" : ""),
                          symbol: "terminal", seconds: 4)
        } catch {
            TelemetryService.shared.recordAgentRun(origin: "prompt_custom", subject: target.isIssue ? "issue" : "pr",
                                                   scope: target.telemetryScope, result: "failure",
                                                   errorType: PromptError.telemetryType(of: error))
            showInfoToast(error.localizedDescription, symbol: "exclamationmark.triangle", seconds: 8)
        }
    }

    // MARK: - Comment templates

    /// `~/.config/mainline/comments` canned PR comments (Settings → Comments).
    let commentStore = CommentTemplateStore()

    /// The PR the comment picker is open for, or `nil`. Presented at the panel level in
    /// `MenuBarView`, like `promptPickerTarget`; the deck only sets it.
    @Published var commentPickerTarget: PRSnapshot?

    /// Posts `body` as a comment on `pr`. `label` names the template for the toast (nil for
    /// free-typed text). Gated by `settings.writeActionsEnabled`; failures surface as a toast.
    func postComment(_ body: String, label: String?, on pr: PRSnapshot) {
        let source = label == nil ? "typed" : "template"
        guard settings.writeActionsEnabled else {
            TelemetryService.shared.recordCommentPost(source: source, result: "writes_off")
            showInfoToast(CommentError.writeActionsOff.localizedDescription, symbol: "exclamationmark.triangle", seconds: 6)
            return
        }
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            TelemetryService.shared.recordCommentPost(source: source, result: "empty")
            showInfoToast(CommentError.empty.localizedDescription, symbol: "exclamationmark.triangle", seconds: 6)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }
            let start = Date()
            do {
                try await client.addComment(nodeId: pr.nodeId, body: text, token: token)
                TelemetryService.shared.recordWriteAction(
                    "comment", mergeMethod: nil, result: "success",
                    duration: Date().timeIntervalSince(start), failureCategory: nil)
                TelemetryService.shared.recordCommentPost(source: source, result: "success")
                showInfoToast("Commented on #\(pr.number)" + (label.map { " · \($0)" } ?? ""),
                              symbol: "text.bubble", seconds: 4)
                await triggerSingleRefresh()
            } catch {
                TelemetryService.shared.recordWriteAction(
                    "comment", mergeMethod: nil, result: "failure",
                    duration: Date().timeIntervalSince(start), failureCategory: "api_error")
                TelemetryService.shared.recordCommentPost(source: source, result: "failure")
                showInfoToast("Comment failed: \(error.localizedDescription)", symbol: "exclamationmark.triangle", seconds: 8)
            }
        }
    }

    /// Opens the search field (idempotent) and requests keyboard focus on it.
    /// Called by the `search` shortcut.
    func openSearch() {
        searchActive = true
        searchFocusToken &+= 1
    }

    /// Closes the search field and clears the query (Esc / close button).
    func closeSearch() {
        searchActive = false
        searchQuery = ""
        searchFetchedPRs = []
    }

    /// When the query is a pasted PR URL that no local PR matches, fetch that one PR
    /// directly from GitHub and add it to the search results. A BARE number can't be
    /// resolved this way — it carries no repo — so only `.url` queries fetch; bare
    /// numbers stay a fuzzy filter over the already-loaded set. Failures are silent
    /// (search simply shows no result). Idempotent per URL and safe to call on every
    /// keystroke.
    func resolveSearchTarget(for rawQuery: String) async {
        switch PRSearchFilter.parse(rawQuery) {
        case let .url(repoFullName, number):
            await resolveURLTarget(repoFullName: repoFullName, number: number, rawQuery: rawQuery)
        case let .number(digits):
            await resolveNumberTarget(digits: digits, rawQuery: rawQuery)
        case .text, .empty:
            return   // free text can't be fetched — it has no repo+number to resolve
        }
    }

    /// Fetches the single PR a pasted URL names, when no loaded/prior PR matches.
    private func resolveURLTarget(repoFullName: String, number: Int, rawQuery: String) async {
        // Already resolvable from the local set or a prior fetch? Nothing to do.
        if searchBasePRs.contains(where: { PRSearchFilter.matches($0, query: rawQuery) }) { return }
        if searchFetchedPRs.contains(where: { PRSearchFilter.matches($0, query: rawQuery) }) { return }

        let parts = repoFullName.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return }
        let key = "\(repoFullName.lowercased())#\(number)"
        guard !searchFetchInFlight.contains(key) else { return }

        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }

        searchFetchInFlight.insert(key)
        defer { searchFetchInFlight.remove(key) }

        do {
            guard let pr = try await client.fetchSinglePR(
                owner: parts[0], repo: parts[1], number: number,
                tab: settings.selectedTab, token: token
            ) else { return }
            // Search may have closed while the request was in flight.
            guard searchActive else { return }
            if !searchFetchedPRs.contains(where: { $0.nodeId == pr.nodeId }) {
                searchFetchedPRs.append(pr)
            }
        } catch {
            // Silent — an on-demand miss just shows no result.
        }
    }

    /// Resolves a BARE number (`19210`) that no loaded PR matches by trying that
    /// number against the repos you actually track — most-common first, capped — so
    /// "jump to a PR by number" works even when the PR isn't in your feeds. A bare
    /// number carries no repo, so this is a best-effort fan-out, not a single lookup;
    /// a number in a repo you track nowhere still needs the full URL. Debounced so a
    /// number typed digit-by-digit only fans out once the user pauses.
    private func resolveNumberTarget(digits: String, rawQuery: String) async {
        guard let number = Int(digits) else { return }   // out of Int range → can't fetch

        // Debounce: let the query settle. If more was typed, a later call handles it.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard searchActive, searchQuery == rawQuery else { return }

        // Only fan out when nothing local (or already-fetched) matches — i.e. the
        // "No matching PRs" state. The fuzzy filter already surfaces loaded PRs whose
        // number contains these digits.
        if searchBasePRs.contains(where: { PRSearchFilter.matches($0, query: rawQuery) }) { return }
        if searchFetchedPRs.contains(where: { PRSearchFilter.matches($0, query: rawQuery) }) { return }

        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }

        for repo in candidateReposForNumberSearch() {
            // Bail as soon as the query moves on — don't keep fanning out a stale number.
            guard searchActive, searchQuery == rawQuery else { return }

            let key = "\(repo.fullName.lowercased())#\(number)"
            if searchFetchInFlight.contains(key) { continue }
            if searchFetchedPRs.contains(where: {
                $0.number == number && $0.repoFullName.caseInsensitiveCompare(repo.fullName) == .orderedSame
            }) { continue }

            searchFetchInFlight.insert(key)
            do {
                if let pr = try await client.fetchSinglePR(
                    owner: repo.owner, repo: repo.name, number: number,
                    tab: settings.selectedTab, token: token
                ), searchActive, !searchFetchedPRs.contains(where: { $0.nodeId == pr.nodeId }) {
                    searchFetchedPRs.append(pr)
                }
            } catch {
                // Silent — a repo that doesn't have this number just contributes nothing.
            }
            searchFetchInFlight.remove(key)
        }
    }

    /// Distinct repos across every loaded PR (all tabs), most-frequent first and
    /// capped, as `(owner, name, fullName)` — the candidate set a bare-number search
    /// fans out over. Frequency-ordered so your busiest repo (where a number you half-
    /// remember most likely lives) is tried first.
    private func candidateReposForNumberSearch(limit: Int = 6) -> [(owner: String, name: String, fullName: String)] {
        var counts: [String: Int] = [:]
        for pr in prs where !pr.repoFullName.isEmpty {
            counts[pr.repoFullName, default: 0] += 1
        }
        return counts.sorted { $0.value > $1.value }
            .prefix(limit)
            .compactMap { entry in
                let parts = entry.key.split(separator: "/").map(String.init)
                guard parts.count == 2 else { return nil }
                return (owner: parts[0], name: parts[1], fullName: entry.key)
            }
    }

    /// The undo toast stack. Owned here (not in `TriageDeckView`) so the toast can
    /// be presented at the PANEL level — laid out against the full popover, not the
    /// deck — rather than inside the scrolling deck, where it floated up to the
    /// content's bottom whenever the list was shorter than the panel.
    /// `TriageDeckView` still pushes/undoes entries; `MenuBarView` renders them and
    /// owns the anchor.
    @Published var undoEntries: [UndoEntry] = []

    /// A single transient informational toast (e.g. "Can't merge: has conflicts").
    /// Presented at the PANEL level in `MenuBarView`, like the undo stack. Set via
    /// `showInfoToast`, which auto-clears it after a short delay.
    @Published var infoToast: InfoToast?

    /// Shows a transient info toast and auto-dismisses it after `seconds`. A newer
    /// toast supersedes any in-flight one (the stale auto-dismiss is a no-op because
    /// it only clears when the id still matches).
    func showInfoToast(_ message: String, symbol: String = "exclamationmark.triangle", seconds: Double = 4) {
        let toast = InfoToast(message: message, symbol: symbol)
        infoToast = toast
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, self.infoToast?.id == toast.id else { return }
            self.infoToast = nil
        }
    }

    // MARK: - Services (internal for Settings access)

    let store:          PRStateStore
    let notifications:  NotificationService
    let client:         GitHubClient
    private let poller: PRPoller
    let settings:       MainlineSettings
    let snoozeStore:    SnoozeStore
    let scopeStore:     ScopeStore
    /// Which kind of row the keyboard is on (drives the footer legend). Its own object so
    /// moving the highlight re-renders only the legend.
    let keyFocus = KeyFocusStore()
    /// GitHub issues: fetch, baseline, unread. One instance serves the Issues tab and the Inbox group.
    let issueStore:     IssueStore
    let analyticsStore = AnalyticsStore()

    private var cancellables = Set<AnyCancellable>()

    // MARK: - Triage Cockpit computed properties

    // MARK: - Inbox derived populations

    /// The mute configuration built from current settings. Rebuilt on each access
    /// (cheap — it just reads @Published values); no caching needed.
    var inboxMuteConfig: InboxMuteConfig {
        InboxMuteConfig(
            mutePatterns:   settings.mutePatterns,
            muteBotAuthors: settings.muteBotAuthors,
            botAllowList:   settings.botAllowList,
            // With discovery on, team members count as focus authors — otherwise the
            // PRs discovery just fetched would be muted by the very focus rule that
            // found them (author not in the raw authors list, no team requested).
            focusByOrg:     settings.discoverFocusAuthorPRs
                ? PRPoller.effectiveFocus(settings.reviewFocusByOrg, rosters: settings.teamRosters)
                : settings.reviewFocusByOrg,
            muteLabels:     settings.muteLabels,
            myLogin:        settings.githubUsername
        )
    }

    /// Distinct repo owners across all tracked PRs (both tabs), sorted. Drives the
    /// per-org sections in the Inbox → Review Focus settings so the orgs you review
    /// appear without having to type them.
    var knownOrgs: [String] {
        var set = Set<String>()
        for pr in prs where !pr.org.isEmpty {
            set.insert(pr.org)
        }
        return set.sorted()
    }

    /// Union of all PRs from the two polling tabs (.forMe + .created), filtered
    /// through the standard scope + drafts guards (snooze excluded). This is the
    /// Inbox population BEFORE mute rules are applied.
    ///
    /// The drafts guard is applied HERE — not only in `tabFiltered` — so the
    /// `showDrafts` toggle (⌘D) works identically on the Inbox tab as on the
    /// For-me / Created tabs, hiding EVERY draft (colleagues' and your own) rather
    /// than being silently ignored on the Inbox pipeline.
    private var inboxUnionPRs: [PRSnapshot] {
        let snoozed = snoozeStore.snoozedNodeIds
        // A PR can appear in both tabs (union by nodeId, keeping the last-merged copy).
        // Source includes on-demand-fetched pins so a pinned PR that fell out of the
        // live queries still appears. The drafts guard is bypassed for pinned PRs
        // (always visible); snooze is NOT overridden — an explicit "later" wins.
        var seen = Set<String>()
        return prsIncludingPinned.filter {
            ($0.tabs.contains(.forMe) || $0.tabs.contains(.created))
                && !snoozed.contains($0.nodeId)
                && (settings.showDrafts || $0.classifiedState != .draft || isPinned($0))
        }.filter { pr in
            guard seen.insert(pr.nodeId).inserted else { return false }
            return true
        }
    }

    /// Non-muted union for the Inbox, WITHOUT the scope filter. This is the base
    /// the scope chips derive from (so each org chip can show its own count and the
    /// chip row is always populated on the Inbox tab — mirrors how the other tabs
    /// use `tabFiltered(applyScope: false)`).
    private var inboxActiveUnscopedPRs: [PRSnapshot] {
        let config = inboxMuteConfig
        return inboxUnionPRs.filter { !effectiveMuted($0, config: config) }
    }

    /// Non-muted PRs for the Inbox (active), with the selected scope applied —
    /// grouped ready for role-section rendering. Muted PRs surface in
    /// `inboxMutedPRs` instead.
    var inboxActivePRs: [PRSnapshot] {
        applyingSelectedScope(inboxActiveUnscopedPRs)
    }

    /// Muted PRs for the Inbox (demoted by a rule OR a manual override), with the
    /// selected scope applied — rendered in the collapsed "Muted / low-priority" group.
    var inboxMutedPRs: [PRSnapshot] {
        let config = inboxMuteConfig
        return applyingSelectedScope(inboxUnionPRs.filter { effectiveMuted($0, config: config) })
    }

    // MARK: - Inbox mute: rules + manual override

    /// Pure rule-based mute verdict (ignores manual overrides).
    private func ruleMuted(_ pr: PRSnapshot, config: InboxMuteConfig) -> Bool {
        let placement = settings.committedPRPlacement
        // A PR you committed to is your work — no mute rule demotes it (unless the
        // placement is `.standard`). A manual override still wins upstream.
        if pr.exemptFromMuteRules(committedPlacement: placement) { return false }
        let role = pr.inboxRole(myLogin: config.myLogin, committedPlacement: placement)
        return InboxMuteEngine.muteVerdict(
            title:          pr.title,
            headRef:        pr.headRefName,
            authorLogin:    pr.author,
            authorIsBot:    pr.authorIsBot,
            requestedTeams: pr.requestedTeams,
            requestedDirectly: pr.reviewRequestSource(myLogin: config.myLogin) == .direct,
            labels:         pr.labels,
            org:            pr.org,
            role:           role,
            config:         config
        ) != nil
    }

    /// Effective muted state: a manual override (`settings.inboxMuteOverrides`)
    /// wins over the rules — `true` forces Muted, `false` pins the PR active even
    /// when a rule matches. Absent → follow the rules.
    private func effectiveMuted(_ pr: PRSnapshot, config: InboxMuteConfig) -> Bool {
        // A pin means "always visible": it overrides every mute rule AND a manual
        // mute override, so a pinned PR is never demoted to the Muted group.
        if isPinned(pr) { return false }
        if let override = settings.inboxMuteOverrides[pr.nodeId] { return override }
        return ruleMuted(pr, config: config)
    }

    /// Public accessor for the current effective muted state (used by the deck's
    /// toggle-mute verb to decide the direction of the toggle).
    func isInboxMuted(_ pr: PRSnapshot) -> Bool {
        effectiveMuted(pr, config: inboxMuteConfig)
    }

    /// The stored manual override for a PR (nil = following the rules). Exposed so
    /// the toggle verb can capture the prior value for undo.
    func inboxMuteOverride(for pr: PRSnapshot) -> Bool? {
        settings.inboxMuteOverrides[pr.nodeId]
    }

    /// Sets (or, with `nil`, clears) the manual override for a PR.
    func setInboxMuteOverride(_ value: Bool?, for pr: PRSnapshot) {
        if let value {
            settings.inboxMuteOverrides[pr.nodeId] = value
        } else {
            settings.inboxMuteOverrides.removeValue(forKey: pr.nodeId)
        }
    }

    /// Toggles a PR between the active list and the Muted group by writing a manual
    /// override opposite to its current effective state. Returns the new muted state.
    @discardableResult
    func toggleInboxMute(_ pr: PRSnapshot) -> Bool {
        let newMuted = !isInboxMuted(pr)
        settings.inboxMuteOverrides[pr.nodeId] = newMuted
        return newMuted
    }

    // MARK: - Pinning

    /// Whether a PR is pinned (floats to the top of its group).
    func isPinned(_ pr: PRSnapshot) -> Bool {
        settings.isPinned(pr.nodeId)
    }

    /// Toggles a PR's pinned state; returns the NEW state (true = now pinned).
    @discardableResult
    func togglePin(_ pr: PRSnapshot) -> Bool {
        let nowPinned = settings.togglePin(pr.nodeId)
        // Unpinning may leave a stale fetched entry; pinning a not-live PR needs a
        // fetch. Both are handled by a refresh.
        Task { await refreshPinnedFetches() }
        return nowPinned
    }

    /// Explicitly sets a PR's pinned state (used by undo).
    func setPinned(_ pinned: Bool, for pr: PRSnapshot) {
        settings.setPinned(pinned, for: pr.nodeId)
        Task { await refreshPinnedFetches() }
    }

    /// Auto-unpins any PR in `list` that has MERGED, when `settings.unpinOnMerge` is
    /// on (default). Keeps the Pinned section a list of still-relevant work rather
    /// than a graveyard of finished PRs. A closed-unmerged PR is left pinned on
    /// purpose. No-op when the setting is off. Unpins directly via `settings` (not
    /// `PRManager.setPinned`) to avoid re-entrant fetch scheduling; a subsequent
    /// `refreshPinnedFetches` — scheduled on the same poll by the `store.$snapshots`
    /// sink — prunes any now-stale fetched entry, at every call site.
    private func applyUnpinOnMerge(_ list: [PRSnapshot]) {
        guard settings.unpinOnMerge else { return }
        for pr in list where pr.merged && settings.isPinned(pr.nodeId) {
            settings.setPinned(false, for: pr.nodeId)
        }
    }

    /// PINNED PRs fetched on demand because they are no longer in the live `prs`
    /// set (dropped out of the For me / Created queries). Merged into every tab
    /// population via `prsIncludingPinned` so a pin is always visible. Rebuilt AND
    /// re-fetched by `refreshPinnedFetches` on every poll, so their state (CI,
    /// reviews, mergeability) stays as fresh as a live PR's.
    ///
    /// Fetched for EVERY pin, including ones the selected org chip currently hides
    /// (`settings.pinsIgnoreOrgFilter` off). The chip is a view-level filter that can
    /// change between polls, and the chip COUNTS derive from the scope-independent
    /// base — so gating the fetch on it would both empty the deck for a poll after
    /// switching chips and under-count the org whose pins are hidden.
    @Published private(set) var pinnedFetchedPRs: [PRSnapshot] = []

    /// Node ids with an in-flight pin fetch, so overlapping refreshes don't double-fetch.
    private var pinnedFetchInFlight: Set<String> = []

    /// Pinned node ids that definitively resolved to "no such PR" (deleted or
    /// inaccessible). Skipped on subsequent refreshes so a dead pin isn't refetched
    /// every poll; an id is cleared from here once it's unpinned.
    private var pinnedUnfetchable: Set<String> = []

    /// Keeps `pinnedFetchedPRs` in sync with the pin set and the live `prs`:
    /// prunes entries that are no longer pinned or have reappeared live, then
    /// (re-)fetches EVERY pinned id that isn't live — including ones already cached —
    /// so a pin that lives only in the fetched cache has its state refreshed on each
    /// poll rather than freezing at first fetch. Safe to call on every poll and on
    /// pin toggles; idempotent and silent on failure (a pin that can't be fetched
    /// just won't show; a transient failure keeps the last-known snapshot).
    func refreshPinnedFetches() async {
        let pinned = Set(settings.pinnedNodeIds)
        let liveIds = Set(prs.map { $0.nodeId })

        // Drop cached fetches that are no longer pinned or are now live, and forget
        // negative-cache entries for ids that were unpinned (so re-pinning retries).
        pinnedFetchedPRs.removeAll { !pinned.contains($0.nodeId) || liveIds.contains($0.nodeId) }
        pinnedUnfetchable.formIntersection(pinned)

        // Every pinned id that isn't live — whether or not it is already cached — is
        // (re-)fetched so its state stays current, skipping ids in flight or
        // known-unreachable. A live pin refreshes for free via the normal poll.
        let toFetch = pinned.subtracting(liveIds).subtracting(pinnedFetchInFlight).subtracting(pinnedUnfetchable)
        guard !toFetch.isEmpty else { return }

        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }

        for id in toFetch {
            pinnedFetchInFlight.insert(id)
            defer { pinnedFetchInFlight.remove(id) }
            do {
                guard let pr = try await client.fetchPRByNodeId(nodeId: id, token: token) else {
                    // `fetchPRByNodeId` returns nil for BOTH a genuinely deleted node
                    // AND a transient non-FORBIDDEN GraphQL error at HTTP 200 — the two
                    // are indistinguishable here. Only negative-cache when the pin was
                    // never successfully fetched (a first fetch that failed, the sole
                    // case that reached nil before this method re-fetched cached pins).
                    // For an ALREADY-cached pin, treat nil like a transient error: keep
                    // the last-known snapshot and retry next poll, so a GraphQL blip
                    // can't permanently hide a still-valid pinned PR.
                    if !pinnedFetchedPRs.contains(where: { $0.nodeId == id }) {
                        pinnedUnfetchable.insert(id)
                    }
                    continue
                }
                // A pin that has since merged auto-unpins (when enabled) instead of
                // being cached — the guard below then drops it (no longer pinned).
                applyUnpinOnMerge([pr])
                // Re-check under current state: still pinned, still not live. Upsert the
                // fresh snapshot so an already-cached pin refreshes in place — but only
                // when it actually changed, so an unchanged pin doesn't fire
                // objectWillChange (and a needless re-render) every poll.
                guard settings.isPinned(pr.nodeId),
                      !prs.contains(where: { $0.nodeId == pr.nodeId }) else { continue }
                // Enrich with the Vercel preview URL — a live pin gets this from the
                // poller, but an on-demand-fetched one never flows through
                // `PRPoller.enrichVercelPreviews`, so without this it shows no preview
                // badge and `E` does nothing.
                let enriched = await pinnedPreviewEnriched(pr, token: token)
                // Re-check under CURRENT state after the enrichment suspension: the user
                // may have unpinned, or the PR reappeared live, while the preview was
                // fetching. Without this a concurrent `removeAll` (from a re-entrant
                // refresh or a `togglePin`) could drop the entry and this in-flight body
                // would re-append a now-unpinned snapshot until the next poll's prune.
                guard settings.isPinned(enriched.nodeId),
                      !prs.contains(where: { $0.nodeId == enriched.nodeId }) else { continue }
                if let idx = pinnedFetchedPRs.firstIndex(where: { $0.nodeId == enriched.nodeId }) {
                    if pinnedFetchedPRs[idx] != enriched { pinnedFetchedPRs[idx] = enriched }
                } else {
                    pinnedFetchedPRs.append(enriched)
                }
            } catch {
                // Transient error (network / auth / rate limit) — NOT negative-cached,
                // and the last-known snapshot is kept, so the next poll retries and the
                // pin stays visible meanwhile.
            }
        }
    }

    /// Enriches a freshly-fetched pinned snapshot with its Vercel preview URL so an
    /// on-demand-fetched pin shows the same preview badge / `E` action as a live one.
    /// Mirrors `PRPoller.enrichVercelPreviews`: the same feature gate + match-rule
    /// guards, and the same `vercelPreviewCheckedAt`-keyed carry-forward — a preview
    /// only changes when a new commit bumps `updatedAt`, so an unchanged pin reuses
    /// the cached value and makes no comment fetch. Returns `pr` unchanged when the
    /// feature is off, both match rules are cleared, or the fetch fails (retried next
    /// poll), so preview enrichment never blocks or drops a pin.
    private func pinnedPreviewEnriched(_ pr: PRSnapshot, token: String) async -> PRSnapshot {
        guard settings.vercelPreviewEnabled else { return pr }
        let domains = settings.vercelPreviewDomains
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let linkLabels = settings.previewLinkLabels
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !domains.isEmpty || !linkLabels.isEmpty else { return pr }

        // Carry forward: reuse the cached preview while `updatedAt` is unchanged, so
        // a steady poll makes zero extra REST calls (same key the poller uses).
        if let cached = pinnedFetchedPRs.first(where: { $0.nodeId == pr.nodeId }),
           cached.vercelPreviewCheckedAt == pr.updatedAt {
            var out = pr
            out.vercelPreviewUrl = cached.vercelPreviewUrl
            out.vercelPreviewCheckedAt = cached.vercelPreviewCheckedAt
            return out
        }

        do {
            let url = try await client.fetchPreviewURL(
                repoFullName: pr.repoFullName,
                number: pr.number,
                domains: domains,
                authors: settings.previewCommentAuthors,
                linkLabels: linkLabels,
                token: token
            )
            var out = pr
            out.vercelPreviewUrl = url
            out.vercelPreviewCheckedAt = pr.updatedAt
            return out
        } catch {
            // Non-critical (auth / rate-limit / 5xx / decoding) — leave unchecked so
            // the next poll retries; the pin still shows, just without a preview badge.
            return pr
        }
    }

    // MARK: - Search

    /// The population the in-app search box filters over: every PR belonging to the
    /// currently selected tab, IGNORING the scope chips and the Drafts toggle — so a
    /// pasted number / URL always finds its PR even when it's a draft or in a
    /// filtered-out org. Deduplicated by nodeId. The Inbox tab searches the whole
    /// forMe+created union (muted PRs included), since search is about *locating* a
    /// PR, not triaging it.
    var searchBasePRs: [PRSnapshot] {
        if settings.selectedTab == .inbox {
            var seen = Set<String>()
            return prsIncludingPinned.filter { $0.tabs.contains(.forMe) || $0.tabs.contains(.created) }
                .filter { seen.insert($0.nodeId).inserted }
        }
        return prsIncludingPinned.filter { $0.tabs.contains(settings.selectedTab) }
    }

    // MARK: - Pin-augmented source

    /// `prs` plus any PINNED PRs fetched on demand (deduped by nodeId, and only
    /// those not already live in `prs`). Every tab / inbox / search population draws
    /// from this so a pinned PR that dropped out of the live queries still appears.
    /// When nothing was fetched this is just `prs` (no allocation).
    private var prsIncludingPinned: [PRSnapshot] {
        guard !pinnedFetchedPRs.isEmpty else { return prs }
        var seen = Set(prs.map { $0.nodeId })
        return prs + pinnedFetchedPRs.filter { seen.insert($0.nodeId).inserted }
    }

    /// Applies the currently-selected scope (nil = All) to an Inbox PR list.
    private func applyingSelectedScope(_ list: [PRSnapshot]) -> [PRSnapshot] {
        guard let scope = scopeStore.selectedScope else { return list }
        return list.filter { survivesScope($0, scope: scope) }
    }

    /// Whether a PR survives the selected scope chip. The SINGLE place the
    /// pin-versus-scope rule is decided, shared by the Inbox pipeline
    /// (`applyingSelectedScope`) and the For-me / Created pipeline (`tabFiltered`)
    /// so the two can never disagree.
    ///
    /// A pinned PR bypasses the chip ONLY when `settings.pinsIgnoreOrgFilter` is on.
    /// That setting is OFF by default, so pins are org-scoped: with `mthines`
    /// selected, a pinned `dash0hq` PR is hidden like any other out-of-org PR, and
    /// the chip's count matches what the deck renders. A pin still overrides mute
    /// and the Drafts toggle either way (see `effectiveMuted` / `inboxUnionPRs`).
    private func survivesScope(_ pr: PRSnapshot, scope: PRScope) -> Bool {
        if settings.pinsIgnoreOrgFilter, isPinned(pr) { return true }
        return Self.pr(pr, matches: scope)
    }

    // MARK: - Current view (drives badge + visible list)

    /// The SINGLE population that drives the visible browse list AND the
    /// menu-bar badge, so the two can never disagree. Applies, in order:
    ///   1. the selected tab (`tabs.contains(settings.selectedTab)`),
    ///   2. the selected scope (`scopeStore.selectedScope`, nil = All),
    ///   3. the draft filter (excludes `.draft` when `!settings.showDrafts`),
    ///   4. the For-me Direct/Team sub-filter (only on the For-me tab).
    ///
    /// On the Inbox tab, returns `inboxActivePRs` (non-muted union), so the badge
    /// counts only non-muted PRs. Muted PRs are excluded upstream.
    ///
    /// `MenuBarView.visiblePRs` delegates to this exact computation.
    ///
    /// This is the "follow current view" set. Every badge metric reads from it
    /// when `menuBarScopeFollowsSelection` is ON. Not sorted here — callers that
    /// render sort via `PRSnapshot.triageOrder`; counting doesn't need order.
    ///
    /// Snoozed (postponed) PRs are EXCLUDED here — a PR with a future
    /// `snoozeMap[nodeId]` leaves every actionability group AND drops from the
    /// badge / needs-attention count. The "Postponed" list section renders them
    /// separately via `postponedPRs`, which deliberately ignores this exclusion.
    var currentViewPRs: [PRSnapshot] {
        // Inbox tab routes to the mute-filtered active set (snooze already excluded
        // in inboxUnionPRs → inboxActivePRs). For the other tabs, keep the existing
        // snooze-excluded tab/scope/drafts/for-me pipeline.
        if settings.selectedTab == .inbox {
            return inboxActivePRs
        }
        return tabScopeFilteredPRs.filter { !snoozeStore.snoozedNodeIds.contains($0.nodeId) }
    }

    /// The current tab + scope + drafts + For-me sub-filter population, BEFORE the
    /// snooze exclusion. Shared by `currentViewPRs` (which then drops snoozed) and
    /// `postponedPRs` (which keeps only the snoozed ones). Not sorted.
    private var tabScopeFilteredPRs: [PRSnapshot] {
        tabFiltered(applyScope: true)
    }

    /// Tab + drafts + For-me sub-filter applied to `prs`. The scope filter is
    /// applied only when `applyScope` is true; the scope-chip base
    /// (`scopeSelectorBasePRs`) omits it so each chip can show its own count.
    /// Snooze is NOT applied here.
    ///
    /// The Inbox tab is handled in `currentViewPRs` (which routes to
    /// `inboxActivePRs`). This private helper is only called for `.forMe` /
    /// `.created`, but we guard on it to be safe.
    private func tabFiltered(applyScope: Bool) -> [PRSnapshot] {
        // Inbox tab uses a separate pipeline — callers should not reach here on .inbox,
        // but guard defensively to avoid an accidental empty result.
        guard settings.selectedTab != .inbox else { return [] }

        // 1. Tab. Source includes on-demand-fetched pins so a pinned PR that fell
        //    out of the live queries still shows on its tab.
        var result = prsIncludingPinned.filter { $0.tabs.contains(settings.selectedTab) }

        // 2. Scope (optional). A pinned PR bypasses it only when
        //    `settings.pinsIgnoreOrgFilter` is on — see `survivesScope`.
        if applyScope, let scope = scopeStore.selectedScope {
            result = result.filter { survivesScope($0, scope: scope) }
        }

        // 3. Drafts. A pinned draft is always kept.
        if !settings.showDrafts {
            result = result.filter { $0.classifiedState != .draft || isPinned($0) }
        }

        // 4. For-me Direct/Team sub-filter (only on the For-me tab; `.all` no-op).
        guard settings.selectedTab == .forMe, settings.forMeReviewFilter != .all else {
            return result
        }
        let myLogin = settings.githubUsername
        return result.filter { pr in
            switch settings.forMeReviewFilter {
            case .all:    return true
            case .direct: return pr.reviewRequestSource(myLogin: myLogin) == .direct
            case .team:   return pr.reviewRequestSource(myLogin: myLogin) == .team
            }
        }
    }

    /// Whether a PR falls under a given scope. Shared by the list filter and the
    /// scope-chip counts so both agree on membership.
    private static func pr(_ pr: PRSnapshot, matches scope: PRScope) -> Bool {
        switch scope {
        case .org(let o):  return pr.repoFullName.hasPrefix(o + "/")
        case .repo(let r): return pr.repoFullName == r
        }
    }

    // MARK: - Scope chips (tab-aware)

    /// The population the scope chips derive from: everything `currentViewPRs`
    /// applies EXCEPT the scope filter itself (tab + drafts + For-me + snooze
    /// exclusion). So a chip's number equals what you'd see in the deck if you
    /// selected that scope on the current tab.
    private var scopeSelectorBasePRs: [PRSnapshot] {
        // Inbox uses its own union pipeline (tabFiltered short-circuits to [] on
        // .inbox), so derive the chip base from the non-muted, scope-independent
        // Inbox set — otherwise the chips vanish whenever no scope is selected.
        if settings.selectedTab == .inbox {
            return inboxActiveUnscopedPRs
        }
        return tabFiltered(applyScope: false)
            .filter { !snoozeStore.snoozedNodeIds.contains($0.nodeId) }
    }

    /// Per-org counts for the scope chips, matching the visible list. Previously
    /// the chips counted the full `prs` across BOTH tabs, so a chip could read
    /// "dash0hq 115" while the current tab's list was empty ("Queue clear"). These
    /// counts follow the selected tab, drafts, For-me, and snooze filters.
    var scopeCounts: [PRScope: Int] {
        var counts: [PRScope: Int] = [:]
        // The Issues tab chips count its own population: followed, un-archived, un-muted issues.
        if settings.selectedTab == .issues {
            let muted = Set(settings.mutedIssueIds)
            for issue in issueStore.active where !issue.displayOrg.isEmpty && !muted.contains(issue.nodeId) {
                counts[.org(issue.displayOrg), default: 0] += 1
            }
            return counts
        }
        // Analytics has no PR list of its own: offer every org you track.
        if settings.selectedTab == .analytics {
            for pr in prs where !pr.org.isEmpty { counts[.org(pr.org), default: 0] += 1 }
            return counts
        }
        for pr in scopeSelectorBasePRs where !pr.org.isEmpty {
            counts[.org(pr.org), default: 0] += 1
        }
        return counts
    }

    /// Scope chips to show: every org present on the current tab (count > 0),
    /// ordered by count descending then name — plus the selected scope even when
    /// it has 0 on this tab, so its chip stays visible and highlighted. Cross-poll
    /// selection invalidation still lives in `ScopeStore.rebuild`.
    var availableScopes: [PRScope] {
        let counts = scopeCounts
        var scopes = Array(counts.keys)
        if let sel = scopeStore.selectedScope, !scopes.contains(sel) {
            scopes.append(sel)
        }
        return scopes.sorted {
            let c1 = counts[$0] ?? 0
            let c2 = counts[$1] ?? 0
            if c1 != c2 { return c1 > c2 }
            return $0.displayName < $1.displayName
        }
    }

    /// Currently-snoozed PRs for the current tab + scope (+ drafts + For-me
    /// sub-filter) — the membership of the "Postponed" list section. This is the
    /// complement of `currentViewPRs` within `tabScopeFilteredPRs`: it KEEPS only
    /// the PRs excluded by the snooze filter, which is the section's whole purpose.
    var postponedPRs: [PRSnapshot] {
        let snoozed = snoozeStore.snoozedNodeIds
        return tabScopeFilteredPRs.filter { snoozed.contains($0.nodeId) }
    }

    /// The Merged / Closed list for the current scope — what the deck shows while
    /// `settings.prStateFilter` is not Open. Same on every tab (the state menu behaves
    /// identically on Inbox, For me and Created), so only the scope chip filters it; the
    /// drafts toggle and the For-me sub-filter do not apply to finished PRs.
    var finishedViewPRs: [PRSnapshot] {
        guard settings.prStateFilter != .open,
              let cached = finishedCache[settings.prStateFilter]?.prs else { return [] }
        guard let scope = scopeStore.selectedScope else { return cached }
        return cached.filter { pr in
            switch scope {
            case .org(let o):  return pr.repoFullName.hasPrefix(o + "/")
            case .repo(let r): return pr.repoFullName == r
            }
        }
    }

    /// Fetches the Merged / Closed list for `state` (default: the current filter) in the
    /// background. A cached list younger than `PollPacing.secondaryInterval` is left alone
    /// unless `force`; an older one stays visible while the refresh runs. A failed or
    /// rate-limited fetch keeps the previous list and sets `finishedError`.
    func refreshFinished(_ state: PRStateFilter? = nil, force: Bool = false) async {
        let state = state ?? settings.prStateFilter
        guard state != .open, !finishedLoadingStates.contains(state) else { return }
        if !force, let at = finishedCache[state]?.at,
           Date().timeIntervalSince(at) < PollPacing.secondaryInterval { return }
        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }
        finishedLoadingStates.insert(state)
        defer { finishedLoadingStates.remove(state) }
        do {
            let list = try await client.searchFinishedPRs(state: state, token: token)
            finishedCache[state] = (list, Date())
            finishedError = nil
            TelemetryService.shared.recordTriageInteraction("pr_state_\(state.rawValue)")
        } catch {
            if settings.prStateFilter == state { finishedError = "Couldn't load \(state.label.lowercased()) PRs" }
        }
    }

    /// Warms both finished lists (called when the pointer reaches the state menu, a strong
    /// sign the user is about to open Merged or Closed). Throttled by the cache age.
    func prefetchFinished() {
        for state in [PRStateFilter.merged, .closed] {
            Task { await refreshFinished(state) }
        }
    }

    /// The population every badge metric counts over. When "Follow current view"
    /// is ON (default), this is `currentViewPRs` (tab + scope + drafts + For-me
    /// sub-filter) so the badge equals what the panel shows. When OFF, it is the
    /// full `prs` list (global, ignoring tab/scope/drafts).
    private var badgeBasePRs: [PRSnapshot] {
        badgeFollowsView ? currentViewPRs : prs
    }

    /// "Follow current view", except on Analytics: it lists no PRs, so following it would
    /// zero the badge while the charts are open.
    private var badgeFollowsView: Bool {
        settings.menuBarScopeFollowsSelection && settings.selectedTab != .analytics
    }

    /// PRs that need YOUR time — the role-aware "needs attention" concept. Uses the
    /// shared predicate `PRSnapshot.needsMyTime(myLogin:reviewReady:)`, which counts
    /// a PR you AUTHORED when it is blocked on you (`authorNeedsAttention`, including
    /// merge conflicts) and a PR you were asked to REVIEW when it is ready for your
    /// review (`readyForMyReview`). This matches the browse list's top sections
    /// (`.needsAttention` for your PRs, `.readyForReview` for reviews). Computed over
    /// `badgeBasePRs` so the badge follows the current view (tab + scope + drafts +
    /// For-me sub-filter) when follow-view is on, or all PRs when off.
    var needsAttentionPRs: [PRSnapshot] {
        let myLogin = settings.githubUsername
        let cfg = settings.reviewReadyConfig
        let placement = settings.committedPRPlacement
        return badgeBasePRs
            .filter { $0.needsMyTime(myLogin: myLogin, reviewReady: cfg, committedPlacement: placement) }
            .sorted(by: PRSnapshot.triageOrder)
    }

    /// PRs that need my time plus issues that need my time (the latter only when the
    /// badge is global or the Inbox/Issues tab is selected). Single source of truth
    /// for the badge's `.needsAHuman` metric.
    var needsAttentionCount: Int { needsAttentionPRs.count + issueNeedsMyTimeCount }

    /// Whether the badge covers issues: always when global, else only on the tabs that show them.
    private var issueViewsIncluded: Bool {
        let tab = settings.selectedTab
        return !badgeFollowsView || tab == .inbox || tab == .issues
    }

    /// Issues that need the viewer's time: assigned, mentioned, replied-on, plus new
    /// issues when "Show new issues in Inbox" is on. Counted through
    /// `IssueClassifier.needsMyTimeCount`, i.e. the SAME deduplicated list the Inbox
    /// group draws, so an issue is counted exactly once. Only part of the badge while
    /// the current view includes issues (Inbox / Issues tab) or the badge is global.
    var issueNeedsMyTimeCount: Int {
        guard issueViewsIncluded else { return 0 }
        return IssueClassifier.needsMyTimeCount(
            badgeIssues, myLogin: settings.githubUsername,
            muted: Set(settings.mutedIssueIds), showNew: settings.showNewIssuesInInbox,
            newIssueAllowed: { [settings] in settings.issueWatchLevel(forRepo: $0) == .allIssues },
            now: Date())
    }

    /// The issues the badge counts: the scope-chip selection when the badge follows the
    /// current view (like the PR counts), otherwise every active issue.
    private var badgeIssues: [IssueSnapshot] {
        badgeFollowsView ? visibleIssues : issueStore.active
    }

    // MARK: - Issues in view (archive + scope chip)

    /// Whether an issue falls under a scope chip. Case-insensitive, like GitHub logins.
    private static func issue(_ issue: IssueSnapshot, matches scope: PRScope) -> Bool {
        switch scope {
        case .org(let o):  return issue.org == o.lowercased()
        case .repo(let r): return issue.repoFullName.lowercased() == r.lowercased()
        }
    }

    private func inSelectedScope(_ list: [IssueSnapshot]) -> [IssueSnapshot] {
        guard let scope = scopeStore.selectedScope else { return list }
        return list.filter { Self.issue($0, matches: scope) }
    }

    /// Issues the Issues tab and the Inbox group draw: not archived, inside the scope chip.
    var visibleIssues: [IssueSnapshot] { inSelectedScope(issueStore.active) }

    /// Archived issues inside the scope chip (the restorable "Archived" group).
    var archivedIssues: [IssueSnapshot] { inSelectedScope(issueStore.archived) }

    /// The Inbox's issue group: the one selection both the view and the empty check read.
    var inboxIssueSelection: IssueClassifier.InboxSelection {
        IssueClassifier.inboxItems(
            visibleIssues, myLogin: settings.githubUsername,
            muted: Set(settings.mutedIssueIds), showNew: settings.showNewIssuesInInbox,
            newIssueAllowed: { [settings] in settings.issueWatchLevel(forRepo: $0) == .allIssues },
            now: Date())
    }

    /// Count of PRs the user personally needs to act on (Layer A badge logic).
    /// - Authored PR with failing CI  → merge blocker
    /// - Review requested + CI success/pending → needs review
    var needsYouCount: Int {
        let myLogin = settings.githubUsername
        guard !myLogin.isEmpty else { return 0 }
        return prs.filter { pr in
            let isMyPR = pr.isViewersWork(myLogin: myLogin, committedPlacement: settings.committedPRPlacement)
            let reviewRequested = pr.tabs.contains(.forMe)
                && pr.requestedReviewers.contains(where: { PRSnapshot.loginsMatch($0, myLogin) })
            // Merge blocker: my PR with failing CI
            if isMyPR && (pr.ciStatus == .failure || pr.ciStatus == .error) { return true }
            // Review needed: I'm requested + CI is ready
            if reviewRequested && (pr.ciStatus == .success || pr.ciStatus == .unknown) { return true }
            return false
        }.count
    }

    // MARK: - Menu-bar badge (scope-aware + configurable — Bug 2 / 5)

    /// Whether the PR sits in a section the panel currently shows EXPANDED. Mirrors
    /// the deck's grouping: Inbox keys by role + group (`inbox:<role>:<group>`),
    /// the other tabs by group alone, and a pinned PR by the Pinned subsection.
    private func inExpandedSection(_ pr: PRSnapshot, _ stacks: StackEngine.Index) -> Bool {
        guard settings.menuBarSkipsCollapsed, badgeFollowsView else { return true }
        let myLogin = settings.githubUsername
        let placement = settings.committedPRPlacement
        // The deck files a stack under its BOTTOM PR's group and pins it as a unit,
        // so the badge must group by the stack, not by each member.
        let stack = stacks.stack(containing: pr.nodeId)
        let anchor = stack?.bottom ?? pr
        let pinned = isPinned(pr) || (stack?.members.contains { isPinned($0) } ?? false)
        let group: ActionGroup = pinned ? .pinned : anchor.actionGroup(
            splitDrafts: settings.splitDrafts,
            myLogin: myLogin,
            reviewReady: settings.reviewReadyConfig,
            committedPlacement: placement
        )
        if settings.selectedTab == .inbox {
            let role = anchor.inboxRole(myLogin: myLogin, committedPlacement: placement)
            return !settings.collapsedSectionsRaw.contains("inbox:\(role.rawValue):\(group.rawValue)")
        }
        return !settings.collapsedSectionsRaw.contains(group.rawValue)
    }

    /// The badge for the menu-bar icon, computed from the configured metric.
    /// Reads from `badgeBasePRs` — i.e. the current view (tab + scope + drafts +
    /// For-me sub-filter) when "Follow current view" is on, else all PRs — so the
    /// badge matches the visible list. With the `.totalOpen` metric the badge
    /// equals the visible open count. Colorblind-safe: encodes shape + tint.
    var menuBarBadge: MenuBarBadge {
        let stacks = StackEngine.index(badgeBasePRs)
        let scoped = badgeBasePRs.filter { inExpandedSection($0, stacks) }
        let myLogin = settings.githubUsername

        switch settings.menuBarMetric {
        case .needsAHuman:
            // Reuses the exact same "needs attention" predicate the browse list's
            // "Needs attention" group uses (over the same base population).
            return .attention(needsAttentionPRs.filter { inExpandedSection($0, stacks) }.count + issueNeedsMyTimeCount)

        case .failingCI:
            let count = scoped.filter { pr in
                pr.classifiedState != .merged && pr.classifiedState != .closed &&
                (pr.ciStatus == .failure || pr.ciStatus == .error)
            }.count
            return .blocker(count)

        case .reviewRequests:
            guard !myLogin.isEmpty else { return .attention(0) }
            let count = scoped.filter { pr in
                pr.tabs.contains(.forMe)
                    && pr.requestedReviewers.contains(where: { PRSnapshot.loginsMatch($0, myLogin) })
            }.count
            return .attention(count)

        case .unread:
            // Issues share the badge: the same unread set the Issues tab and Inbox use.
            let count = scoped.filter { unreadPRIds.contains($0.nodeId) }.count
                + (issueViewsIncluded ? badgeIssues.filter { issueStore.unreadIds.contains($0.nodeId) }.count : 0)
            return .attention(count)

        case .totalOpen:
            let count = scoped.filter {
                $0.classifiedState != .merged && $0.classifiedState != .closed
            }.count
            return .neutral(count)
        }
    }

    /// A human-readable one-line description of the current menu-bar badge. The
    /// count is read verbatim from `menuBarBadge.rawCount` (which reads the SAME
    /// `badgeBasePRs`), so this string ALWAYS agrees with the icon.
    ///
    /// When "Follow current view" is on, it reflects the tab (and scope) context:
    ///   "5 open PRs · Created · dash0hq", "93 review requests · For me · dash0hq".
    /// When off, it describes the global metric: "115 open PRs across all repos".
    var badgeExplanation: String {
        let count = menuBarBadge.rawCount

        let noun: String
        switch settings.menuBarMetric {
        case .needsAHuman:    noun = "need attention"
        case .failingCI:      noun = "with failing CI"
        case .reviewRequests: noun = "review requests"
        case .unread:         noun = "unread"
        case .totalOpen:      noun = "open PRs"
        }

        var parts = ["\(count) \(noun)"]

        if badgeFollowsView {
            // Follow current view: annotate with the tab and (if any) the scope.
            parts.append(settings.selectedTab.title)
            if let scope = scopeStore.selectedScope {
                parts.append(scope.displayName)
            }
        } else if settings.menuBarMetric == .totalOpen {
            parts[0] += " across all repos"
        }

        return parts.joined(separator: " · ")
    }

    // MARK: - Init

    init(settings: MainlineSettings = .shared) {
        self.settings      = settings
        self.store         = PRStateStore()
        self.notifications = NotificationService()
        self.client        = GitHubClient(settings: settings)
        Agent0ThreadCache.shared.configure(client: self.client)
        self.snoozeStore   = SnoozeStore(settings: settings)
        self.scopeStore    = ScopeStore()
        self.issueStore    = IssueStore(settings: settings, notifications: notifications)
        self.poller        = PRPoller(
            client:        GitHubClient(settings: settings),
            store:         store,
            notifications: notifications,
            settings:      settings
        )

        poller.issueStore = issueStore
        poller.checkContextsWanted = { [weak self] in
            guard let self else { return false }
            return CheckContexts.wanted(templates: self.promptStore.templates)
        }
        issueStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Receive the display-only Done set from the poller. Assigned on the main
        // actor (poller is @MainActor); stored separately from `prs` so it never
        // reaches the diff engine, notifications, or any badge/attention count.
        poller.onDonePRs = { [weak self] done, complete in
            self?.donePRs = done
            // The Done set is where a just-merged PR surfaces — auto-unpin merged pins.
            self?.applyUnpinOnMerge(done)
            guard let self else { return }
            let result = PRHookEngine.doneEvents(seenOpen: self.seenOpenIds, fired: self.firedDoneIds, done: done)
            self.firedDoneIds = result.fired
            // First Done set of the launch: PRs finished while the app was closed are not news.
            if self.doneHooksArmed { Task { await self.handleHookEvents(result.events) } }
            // Arm only from a COMPLETE first set: a skipped tab hides PRs that finished while closed.
            if complete { self.doneHooksArmed = true }
        }

        // Mirror store updates to prs
        store.$snapshots
            .map { dict in dict.values.sorted { $0.updatedAt > $1.updatedAt } }
            .assign(to: &$prs)

        // Surface the poller's real status (poll results, auth/rate-limit errors)
        // in the header. Without this the header is stuck on the last start() value.
        poller.$statusMessage
            .assign(to: &$statusMessage)
        poller.$lastSyncAt
            .assign(to: &$lastSyncAt)
        Publishers.Merge(
            poller.$lastSyncAt.map { _ in () },
            Publishers.Merge4(
                settings.$offerSessionContinuation.map { _ in () },
                settings.$githubUsername.map { _ in () },
                settings.$committedPRPlacement.map { _ in () },
                promptStore.$config.map { _ in () }
            )
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.prefetchAmpThreads(); self?.prefetchAgent0Threads() }
        .store(in: &cancellables)
        RateLimitMonitor.shared.$active
            .receive(on: DispatchQueue.main)
            .assign(to: &$rateLimit)

        // Load persisted unread IDs
        unreadPRIds = Set(settings.unreadPRIdsList)

        // Observe quiet transitions from the poller (all transition nodeIds)
        NotificationCenter.default.addObserver(
            forName: .mainlineQuietTransitions,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let nodeIds = notification.userInfo?["nodeIds"] as? [String] else { return }
            self.unreadPRIds.formUnion(nodeIds)
            self.settings.unreadPRIdsList = Array(self.unreadPRIds)
        }

        NotificationCenter.default.addObserver(forName: .mainlineHookEvents, object: nil, queue: .main) { [weak self] n in
            guard let self, let events = n.userInfo?["events"] as? [HookEvent] else { return }
            let checkEvents = n.userInfo?["checkEvents"] as? [CheckHookEvent] ?? []
            Task { @MainActor in
                await self.handleHookEvents(events)
                await self.handleCheckHookEvents(checkEvents)
            }
        }
        NotificationCenter.default.addObserver(forName: .mainlineIssueHookEvents, object: nil, queue: .main) { [weak self] n in
            guard let self, let events = n.userInfo?["events"] as? [IssueHookEvent] else { return }
            Task { @MainActor in await self.handleIssueHookEvents(events) }
        }
        NotificationCenter.default.addObserver(forName: .mainlineHookCancel, object: nil, queue: .main) { [weak self] n in
            guard let self, let id = n.userInfo?["hookId"] as? String else { return }
            Task { @MainActor in self.cancelHook(id: id) }
        }

        // Rebuild scope counts after every PR update, and reconcile the on-demand
        // pinned-PR cache against the fresh live set (prune reappeared/unpinned,
        // fetch newly-missing pins).
        store.$snapshots
            .handleEvents(receiveOutput: { [weak self] dict in self?.seenOpenIds.formUnion(dict.keys) })
            .map { dict in Array(dict.values) }
            .sink { [weak self] prs in
                self?.scopeStore.rebuild(from: prs,
                                         extraOrgs: self?.issueStore.issues.map(\.displayOrg) ?? [])
                // Catch a merged PR still lingering in the live set, then reconcile pins.
                self?.applyUnpinOnMerge(prs)
                Task { await self?.refreshPinnedFetches() }
            }
            .store(in: &cancellables)
    }

    // MARK: - Token lifecycle

    func start() async {
        // Idempotent: the always-rendered menu-bar label and the popover
        // content both attach a `.task { await manager.start() }`. Only the
        // first call should spin up the poller.
        guard !didStart else { return }
        didStart = true
        promptStore.start()
        commentStore.start()
        commentStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // The store is a `let`, so forward its changes: the deck re-renders (and its
        // row key picks up `promptStore.revision`) when a template is edited on disk.
        promptStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // Notification authorization runs OFF the critical path, in its own task.
        // The system prompt does not return until the user answers it, and nothing
        // below depends on the answer — awaiting it here parked `store.load()`,
        // the Keychain read, `hasToken` and `poller.start()` behind the modal
        // prompt, so a first launch showed "Not configured — open Settings" and
        // never polled (`didStart` is already latched, so nothing retried).
        Task { [weak self] in
            guard let self else { return }
            await self.notifications.requestAuthorization()
            // Read back what macOS will actually do. A denied prompt (or an alert
            // style of "None") silently breaks every banner; Settings →
            // Notifications now says so instead of leaving the user to guess.
            await self.refreshNotificationAuthorization()
        }

        // Load the persisted snapshot baseline BEFORE the first poll so the diff
        // engine compares against last-known state instead of an empty set (which
        // would fire a "New PR" banner for every open PR on launch).
        // Issues first: loading PRs fires the `$snapshots` sink, whose scope rebuild reads
        // `issueStore.issues`. An empty store there would clear a scope chip for an
        // org that only has issues.
        await issueStore.load()
        await store.load()

        let token = await KeychainHelper.loadToken()
        if let token, !token.isEmpty {
            hasToken = true
            tokenInvalid = false

            // Self-heal the stored GitHub login. Its only other writer is the
            // post-token-save path in Settings, so a failure there (or a token
            // imported before that code existed) leaves it empty forever — which
            // silences ALL CI notifications and misfiles your own PRs.
            //
            // When it is empty we AWAIT the repair, so the very first poll already
            // has a viewer identity; that is exactly the broken case and there is
            // no good value to lose. When it is already populated we only
            // re-verify opportunistically in the background — a rename or a case
            // correction is worth picking up, but an unreachable GitHub must never
            // delay polling.
            if settings.githubUsername.isEmpty {
                await refreshUsername(token: token)
            } else {
                Task { [weak self] in await self?.refreshUsername(token: token) }
            }

            poller.start(token: token)
        } else {
            hasToken = false
            statusMessage = "Not configured — open Settings"
        }
    }

    func restart() async {
        poller.stop()
        // Allow start() to run again after an explicit restart (e.g. token change).
        didStart = false
        await start()
    }

    /// The popover opened or closed. Closed polls slower (see `PollPacing`); opening with
    /// data older than the poll interval refreshes at once, so the panel never opens on
    /// stale rows just because it was polling at the idle pace.
    func setPanelVisible(_ visible: Bool) {
        poller.isPanelVisible = visible
        if !visible { focusedAmpPR = nil }
        prefetchAmpThreads()
        prefetchAgent0Threads()
        guard visible, let last = poller.lastSyncAt,
              Date().timeIntervalSince(last) > Double(settings.pollIntervalSeconds) else { return }
        Task { await triggerSingleRefresh(forceDone: false) }
    }

    func prioritizeAmpThread(for pr: PRSnapshot?) {
        focusedAmpPR = pr.map(AmpThreadLookup.Request.init)
        if let focusedAmpPR { AmpThreadLookupCache.shared.prioritize(focusedAmpPR) }
    }

    /// Warms the Agent0 thread link of Your PRs while the panel is open — the Agent0 counterpart of
    /// `prefetchAmpThreads`, but one batched description read, skipping PRs already current.
    private func prefetchAgent0Threads() {
        let cache = Agent0ThreadCache.shared
        guard poller.isPanelVisible, FeatureFlagRegistry.sessionReuseEnabled, settings.offerSessionContinuation,
              promptStore.config.harnesses["agent0"]?.canResumeSession == true else { return }
        cache.load(Agent0ThreadLookup.prefetchTargets(
            for: prs, myLogin: settings.githubUsername, committedPlacement: settings.committedPRPlacement,
            cached: cache.cachedVersions))
    }

    private func prefetchAmpThreads() {
        let amp = AmpThreadLookupCache.shared
        guard poller.isPanelVisible, FeatureFlagRegistry.sessionReuseEnabled,
              settings.offerSessionContinuation, promptStore.config.harnesses["amp"]?.canResumeSession == true
        else {
            amp.prefetch([])
            return
        }
        var requests = AmpThreadLookup.prefetchRequests(for: prs, myLogin: settings.githubUsername,
                                                        committedPlacement: settings.committedPRPlacement)
        if let focusedAmpPR, let index = requests.firstIndex(of: focusedAmpPR) {
            requests.remove(at: index)
            requests.insert(focusedAmpPR, at: 0)
        }
        amp.prefetch(requests)
    }

    /// Settings → Inbox "Refresh team members": re-fetch every Review Focus team's
    /// roster now, then poll so the new authors' PRs show up.
    func refreshTeamRosters(org: String? = nil) async {
        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }
        await poller.refreshTeamRosters(token: token, force: true, org: org)
        await triggerSingleRefresh()
    }

    /// Triggers a single poll without restarting the timer loop.
    /// Used by the Refresh button — does NOT restart the poller.
    func triggerSingleRefresh(forceDone: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let token = await KeychainHelper.loadToken()
        guard let token, !token.isEmpty else {
            statusMessage = "Not configured — open Settings"
            return
        }
        await poller.pollOnce(token: token, forceDone: forceDone)
        if forceDone, settings.prStateFilter != .open { await refreshFinished(force: true) }
    }

    func stop() {
        poller.stop()
    }

    // MARK: - Write actions

    /// Dispatches a write action. Write actions are gated by `settings.writeActionsEnabled`.
    func performAction(_ action: WriteAction) async {
        // Local, no-network actions run without a token so postpone / resume /
        // mark-seen / dismiss always work even before the PAT is loaded.
        switch action {
        case .snooze(let pr, let until):
            snoozeStore.snooze(pr, until: until)
            TelemetryService.shared.recordTriageInteraction("snooze")
            return
        case .unsnooze(let pr):
            snoozeStore.unsnooze(nodeId: pr.nodeId)
            TelemetryService.shared.recordTriageInteraction("unsnooze")
            return
        case .markSeen:
            TelemetryService.shared.recordTriageInteraction("mark_seen")
            return
        case .dismiss:
            TelemetryService.shared.recordTriageInteraction("dismiss")
            return
        default:
            break
        }

        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }

        switch action {
        case .approve(let pr):
            let actionStart = Date()
            do {
                try await client.approvePR(nodeId: pr.nodeId, token: token)
                TelemetryService.shared.recordWriteAction(
                    "approve",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Approve failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "approve",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Approve failed", error: error)
            }

        case .merge(let pr):
            let actionStart = Date()
            let resolvedMergeMethod = resolvedMergeMethodString(for: pr)
            do {
                try await client.mergePR(pr: pr, preference: settings.mergeMethodPreference, token: token)
                TelemetryService.shared.recordWriteAction(
                    "merge",
                    mergeMethod: resolvedMergeMethod,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Merge failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "merge",
                    mergeMethod: resolvedMergeMethod,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Merge failed", error: error)
            }

        case .requestChanges(let pr):
            let actionStart = Date()
            do {
                try await client.requestChangesPR(nodeId: pr.nodeId, body: "", token: token)
                TelemetryService.shared.recordWriteAction(
                    "request_changes",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Request changes failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "request_changes",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Request changes failed", error: error)
            }

        case .markReady(let pr):
            let actionStart = Date()
            do {
                try await client.markReadyForReview(nodeId: pr.nodeId, token: token)
                TelemetryService.shared.recordWriteAction(
                    "mark_ready",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Mark ready failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "mark_ready",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Mark ready failed", error: error)
            }

        case .convertToDraft(let pr):
            let actionStart = Date()
            do {
                try await client.convertToDraft(nodeId: pr.nodeId, token: token)
                TelemetryService.shared.recordWriteAction(
                    "convert_to_draft",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Convert to draft failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "convert_to_draft",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Convert to draft failed", error: error)
            }

        case .close(let pr):
            let actionStart = Date()
            do {
                try await client.closePR(nodeId: pr.nodeId, token: token)
                TelemetryService.shared.recordWriteAction(
                    "close",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Close failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "close",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Close failed", error: error)
            }

        case .reopen(let pr):
            let actionStart = Date()
            do {
                try await client.reopenPR(nodeId: pr.nodeId, token: token)
                TelemetryService.shared.recordWriteAction(
                    "reopen",
                    mergeMethod: nil,
                    result: "success",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: nil
                )
            } catch {
                statusMessage = "Reopen failed: \(error.localizedDescription)"
                TelemetryService.shared.recordWriteAction(
                    "reopen",
                    mergeMethod: nil,
                    result: "failure",
                    duration: Date().timeIntervalSince(actionStart),
                    failureCategory: "api_error"
                )
                Self.presentActionFailure("Reopen failed", error: error)
            }

        case .snooze, .unsnooze, .markSeen, .dismiss:
            // Handled above as local, no-network actions before the token guard.
            break
        }

        // Reflect the change immediately: after a successful write action a merged
        // PR should leave the open groups (and surface under "Done") without waiting
        // for the next scheduled poll — otherwise the action looks like it did
        // nothing even though GitHub performed it.
        await triggerSingleRefresh()
    }

    // MARK: - Opening PRs

    /// Opens a PR honoring `settings.prOpenTarget`. GitHub is the default and the
    /// universal fallback. Linear is used only when the PR's repo passes the
    /// `linearRepoFilter` allowlist (empty = all repos) — so e.g. work repos open
    /// in Linear while personal repos stay on GitHub. For Linear the PR's review
    /// view is derived from the PR URL alone (no API key, no workspace slug):
    ///   1. `linear://linear.app/review/…` — opens the review in the Linear desktop
    ///      app (custom scheme; the only form that hands off to the app).
    ///   2. If the desktop app isn't installed (`open` returns false), the
    ///      `linear.review` web URL, which Linear redirects to the review page.
    ///   3. Anything unresolved falls back to the GitHub PR page, so open never
    ///      no-ops. Records the `open_in_browser` interaction once, centrally.
    func openPR(_ pr: PRSnapshot) {
        TelemetryService.shared.recordTriageInteraction("open_in_browser")

        if settings.prOpenTarget == .linear,
           PROpenTarget.repoUsesLinear(repoFullName: pr.repoFullName, filter: settings.linearRepoFilter),
           let desktop = PROpenTarget.linearDesktopURL(fromPRURL: pr.htmlUrl) {
            if NSWorkspace.shared.open(desktop) {
                print("[Mainline][Open] linear desktop app")
                return
            }
            if let web = PROpenTarget.linearWebURL(fromPRURL: pr.htmlUrl) {
                print("[Mainline][Open] linear web fallback (desktop app not installed)")
                NSWorkspace.shared.open(web)
                return
            }
        }

        if let github = URL(string: pr.htmlUrl) {
            NSWorkspace.shared.open(github)
        }
    }

    /// Returns the resolved merge method string for telemetry — uses the same logic
    /// as `GitHubClient.resolveMergeMethod` but returns a lowercase string.
    /// Never includes PR titles, repo names, or author logins.
    private func resolvedMergeMethodString(for pr: PRSnapshot) -> String {
        let method = GitHubClient.resolveMergeMethod(for: pr, preference: settings.mergeMethodPreference)
        switch method {
        case .squash: return "squash"
        case .rebase: return "rebase"
        case .merge:  return "merge"
        }
    }

    /// Presents an app-modal NSAlert describing a failed write action. The popover
    /// closes on action, so `statusMessage` is never seen — an alert is the only
    /// way the real GitHub error reaches the user. Benign cancellations (popover
    /// closed mid-request) are suppressed. Runs on the main actor.
    private static func presentActionFailure(_ title: String, error: Error) {
        if case GitHubAPIError.cancelled = error { return }
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Unread management

    /// Marks a single PR as seen (removes from unread).
    func markSeen(_ pr: PRSnapshot) {
        unreadPRIds.remove(pr.nodeId)
        settings.unreadPRIdsList = Array(unreadPRIds)
    }

    /// Marks an issue as seen (opened). The one read-state set for both issue views.
    func markIssueSeen(_ issue: IssueSnapshot) {
        issueStore.markSeen(issue.nodeId)
    }

    /// Opens an issue in the browser and marks it seen.
    func openIssue(_ issue: IssueSnapshot) {
        markIssueSeen(issue)
        if let url = URL(string: issue.url) { NSWorkspace.shared.open(url) }
    }

    /// Marks all currently visible PRs as seen.
    func markAllSeen() {
        unreadPRIds.removeAll()
        settings.unreadPRIdsList = []
    }

    // MARK: - GitHub login resolution

    /// Resolves the authenticated user's login and publishes the outcome.
    ///
    /// On success clears `usernameError` and stores the login (only when it
    /// actually changed, so the `didSet` write is not churned). On failure the
    /// EXISTING value is left untouched — a network blip must never downgrade a
    /// known-good login to empty, because empty is the state that breaks
    /// notifications.
    func refreshUsername(token: String) async {
        do {
            let login = try await Self.fetchLogin(token: token)
            if settings.githubUsername != login {
                settings.githubUsername = login
            }
            usernameError = nil
        } catch {
            // Only complain when we have nothing usable. An opportunistic
            // re-verify that fails while a good login is already stored is not
            // worth alarming the user about.
            if settings.githubUsername.isEmpty {
                usernameError = error.localizedDescription
                print("[Mainline] Could not resolve GitHub username: \(error.localizedDescription)")
            }
        }
    }

    /// Backwards-compatible entry point used by the Settings token-save paths.
    func fetchUsername(token: String) async {
        await refreshUsername(token: token)
    }

    /// The actual network call. `nonisolated` so it runs OFF the main actor per
    /// the repo's thread model; the `@MainActor` wrapper above owns all published
    /// state. Bounded by an explicit timeout so an unreachable GitHub cannot hang
    /// the awaited launch-time repair in `start()`.
    private nonisolated static func fetchLogin(token: String) async throws -> String {
        guard let url = URL(string: "https://api.github.com/user") else {
            throw UsernameFetchError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        struct UserResponse: Decodable { let login: String }

        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: request)
        } catch {
            throw UsernameFetchError.transport(error.localizedDescription)
        }
        let data = result.0
        let response = result.1

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw UsernameFetchError.httpStatus(http.statusCode)
        }

        guard let user = try? JSONDecoder().decode(UserResponse.self, from: data) else {
            throw UsernameFetchError.undecodable
        }
        let login = user.login.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !login.isEmpty else { throw UsernameFetchError.emptyLogin }
        return login
    }

    // MARK: - Notification authorization

    /// Re-reads whether macOS will deliver banners. Cheap; safe to call from a
    /// view's `.task` so the warning reflects changes made in System Settings
    /// while the app is running.
    func refreshNotificationAuthorization() async {
        notificationAuthorization = await notifications.authorizationState()
    }

    /// Asks macOS for notification permission, then re-reads the resulting state.
    ///
    /// This is the correct action for a `.notDetermined` app — the only state
    /// System Settings cannot resolve, because there is nothing to toggle until
    /// the app has actually asked. The launch-time `requestAuthorization` in
    /// `start()` fires while this menu-bar accessory is inactive, so the system
    /// prompt is often not presented and the app is left `.notDetermined`. Driven
    /// from a button in Settings → Notifications, the app IS active (its window is
    /// key), so the prompt reliably appears; and if a grant already exists that
    /// this process simply hadn't observed, the request resolves to `.authorized`
    /// without a prompt. Either way the warning clears once the state refreshes.
    func requestNotificationAuthorization() async {
        let (_, error) = await notifications.requestAuthorization()
        await refreshNotificationAuthorization()
        // Only a request that left us still undetermined is a failure worth
        // showing — a denial is already explained by the `.denied` warning.
        if let error, notificationAuthorization == .notDetermined {
            notificationRequestError = "macOS rejected the request: \(error.localizedDescription)"
        } else {
            notificationRequestError = nil
        }
    }
}
