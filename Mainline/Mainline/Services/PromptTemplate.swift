import Foundation

// MARK: - Models

/// What a template runs on (`for:` in the frontmatter). Absent = PRs, so templates that
/// predate issue prompts never show up on an issue.
enum PromptSubject: String, Equatable {
    case prs, issues, both

    /// Parses a `for:` value; anything unrecognised is the safe default, PRs.
    static func parse(_ raw: String?) -> PromptSubject {
        PromptSubject(rawValue: (raw ?? "").trimmingCharacters(in: .whitespaces).lowercased()) ?? .prs
    }

    /// Whether a template with this subject is offered for a target of `kind` (`.prs` or `.issues`).
    func covers(_ kind: PromptSubject) -> Bool { self == .both || self == kind }
}

/// One prompt template: a Markdown file in `~/.config/mainline/prompts/`.
///
///     ---
///     name: Review PR
///     harness: claude
///     checkout: true
///     ---
///     Review {{pr.url}} …
struct PromptTemplate: Identifiable, Equatable {
    /// File name inside the prompts folder (`review-pr.md`) — the stable identity.
    var fileName: String
    var name: String
    /// Key into `PromptConfig.harnesses`.
    var harness: String
    /// Run `PromptConfig.checkout` in the repo's local path before the harness starts.
    var checkout: Bool
    var body: String
    /// When the template is SUGGESTED for a PR — see `PromptState`. Empty = never
    /// suggested (always available, but never floated to the top).
    var when: String = ""
    /// Orders suggested templates; higher first. Default 0.
    var priority: Int = 0
    /// More harnesses this template can run on, after `harness` (the default). The picker
    /// lets ←/→ choose between them. Empty = just `harness`.
    var extraHarnesses: [String] = []
    /// Prompt text for a harness that needs its own wording (Claude Code has slash
    /// commands, Agent0 does not). A harness without an entry uses `body`.
    var harnessBodies: [String: String] = [:]
    /// Hook triggers (`on: ci-failed, approved`, see `PRHookEngine`). Empty = a plain template.
    var on: String = ""
    /// Hook repo scope (`owner/repo`, `owner/*`, `*`; comma-separated, empty = everywhere).
    var hookScope: String = ""
    /// Hook role: `authored` (default), `reviewing` or `any`.
    var hookRole: String = ""
    /// The CI check a `check-failed` / `check-passed` hook watches (`check:`): one name, matched
    /// case-insensitively, `*` = any run of characters. It is its own field because check names
    /// contain commas (`build (ubuntu, 20)`), which the comma-separated `on:` line cannot hold.
    var hookCheck: String = ""
    /// Whether it runs on PRs, issues or both (`for:`). Default PRs.
    var subject: PromptSubject = .prs
    /// `enabled: false` switches a hook off without removing its triggers: it stays in Settings, never
    /// fires. Absent = on, so every existing hook keeps working.
    var hookEnabled: Bool = true
    /// `self: true` lets the viewer's OWN comments and reviews start this hook. Off by default: an agent
    /// that comments back as you would otherwise start itself again. Pair it with `max-runs`.
    var hookSelf: Bool = false
    /// `max-runs: N` caps how many times this hook starts for one PR or issue, counted across launches.
    /// 0 = no cap (the 30-minute cooldown and the hourly cap still apply).
    var hookMaxRuns: Int = 0
    /// `model: haiku` — the AI model this template runs on (whatever the harness's `modelCommand`
    /// accepts: Claude takes an alias such as `haiku` / `sonnet` / `opus` or a full model ID, Amp a
    /// `provider/name` such as `openai/gpt-6-astra`). Empty = the harness's own default. Ignored by a
    /// harness that has no `modelCommand`. Harnesses name models differently, so the value can be per
    /// harness: `claude=haiku, amp=openai/gpt-6-astra` (see `model(for:)`).
    var model: String = ""

    var id: String { fileName }

    /// `harness` first, then `extraHarnesses` (no repeats).
    var harnessKeys: [String] {
        var seen = Set<String>()
        return ([harness] + extraHarnesses).filter { seen.insert($0).inserted }
    }

    /// The model for harness `key` out of `model`, which is a comma-separated list: `name=value` entries
    /// belong to harness `name`, a bare value is the fallback for every harness without its own entry.
    /// `name=` only counts as a harness entry when `name` is `key` or one of this template's
    /// `harnessKeys`; any other entry containing `=` is a bare value (split on the FIRST `=` only), so a
    /// custom model ID with an `=` still resolves. A model ID cannot contain `,` (it separates entries).
    /// Empty when nothing applies. Idempotent: a resolved single value resolves to itself.
    func model(for key: String) -> String {
        let known = harnessKeys + [key]
        var fallback = ""
        for entry in model.split(separator: ",") {
            let entry = entry.trimmingCharacters(in: .whitespaces)
            if let eq = entry.firstIndex(of: "=") {
                let name = entry[..<eq].trimmingCharacters(in: .whitespaces)
                if known.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                    if name.caseInsensitiveCompare(key) == .orderedSame {
                        return entry[entry.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    }
                    continue
                }
            }
            if fallback.isEmpty { fallback = entry }
        }
        return fallback
    }

    /// `spec` with harness `key`'s entry set to `value` (removed when `value` is empty); every other
    /// entry, including a bare fallback, is kept. How the editor's presets add to a per-harness list.
    static func modelSpec(_ spec: String, setting value: String, for key: String) -> String {
        var entries = spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { entry in
            guard let eq = entry.firstIndex(of: "=") else { return true }
            return entry[..<eq].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(key) != .orderedSame
        }
        let value = value.trimmingCharacters(in: .whitespaces)
        if !value.isEmpty { entries.append("\(key)=\(value)") }
        return entries.joined(separator: ", ")
    }

    /// The template as it runs on `key`: that harness, its own prompt text if it has one,
    /// and no other harnesses.
    func resolved(for key: String) -> PromptTemplate {
        var copy = self
        copy.harness = key
        copy.model = model(for: key)
        copy.body = harnessBodies[key] ?? body
        copy.extraHarnesses = []
        copy.harnessBodies = [:]
        return copy
    }
}

/// A harness is either a CLI command run in a terminal (`command`) or a web page
/// opened in the browser (`url`). Both MUST contain `{{prompt}}` — that is where the
/// rendered template text is inserted, so the user controls exactly how it is passed.
struct HarnessConfig: Codable, Equatable {
    var label: String
    var command: String?
    var url: String?
    /// `false` hides the harness everywhere and refuses to run it. Absent = enabled.
    var enabled: Bool?
    /// Continues a previously recorded session instead of starting fresh — same shape as
    /// `command`/`url` (must contain `{{prompt}}`), plus `{{session}}` for the recorded
    /// session/thread ID. Used only when the user picks "Continue session" in the Run
    /// Prompt picker (feature flag `session-reuse`); absent means this harness can't resume,
    /// so the picker never offers it for a PR whose recorded agent is this harness.
    var resumeCommand: String?
    /// Runs the harness on a specific model instead of its default — same shape as `command`/`url`
    /// (must contain `{{prompt}}`), plus `{{model}}` for the template's `model:`. Used only for a
    /// template that sets a model; every other launch uses `command`/`url`. Absent means this
    /// harness can't pick a model, so a template's `model:` is ignored on it.
    var modelCommand: String?

    var isEnabled: Bool { enabled != false }
    var isWeb: Bool { url != nil }
    var canResumeSession: Bool { isEnabled && validResumeCommand != nil }
    /// `modelCommand`, when it is set, non-blank, and carries both `{{prompt}}` and `{{model}}`.
    var validModelCommand: String? {
        guard let raw = modelCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              raw.contains(PromptEngine.promptToken), raw.contains(PromptEngine.modelToken) else { return nil }
        return raw
    }
    /// The string the `{{prompt}}` placeholder lives in.
    var target: String { url ?? command ?? "" }
    /// `resumeCommand`, when it is set, non-blank, and carries both `{{prompt}}` and
    /// `{{session}}` — the two placeholders a resume launch fills.
    var validResumeCommand: String? {
        guard let raw = resumeCommand?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              raw.contains(PromptEngine.promptToken), raw.contains(PromptEngine.sessionToken) else { return nil }
        return raw
    }
}

/// `~/.config/mainline/config.json`.
struct PromptConfig: Codable, Equatable {
    /// Pre-step run before a CLI harness when the template sets `checkout: true`.
    /// Placeholders: any `{{pr.*}}`.
    var checkout: String
    /// `owner/repo` → local clone path (`~` allowed). Harnesses start here.
    var repos: [String: String]
    /// `owner/repo` (or `owner/*` for a whole org, `*` for every repo; exact beats org beats
    /// `*`) → harness key → URL template that replaces that web harness's `url`
    /// for matching PRs (e.g. point Agent0 at the dev stack and org for one repo).
    /// Must contain `{{prompt}}`; ignored for CLI harnesses.
    var repoUrls: [String: [String: String]]
    var harnesses: [String: HarnessConfig]
    /// Harness keys in priority order, first = default. Harnesses not listed come after,
    /// sorted by label.
    var order: [String]

    enum CodingKeys: String, CodingKey { case checkout, repos, repoUrls, harnesses, order }

    init(checkout: String, repos: [String: String], repoUrls: [String: [String: String]] = [:],
         harnesses: [String: HarnessConfig], order: [String] = []) {
        self.checkout = checkout
        self.repos = repos
        self.repoUrls = repoUrls
        self.harnesses = harnesses
        self.order = order
    }

    /// Lenient: a hand-edited file that omits a section keeps that section's default
    /// instead of being rejected whole (which would silently leave the defaults active).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PromptConfig.default
        checkout = try c.decodeIfPresent(String.self, forKey: .checkout) ?? d.checkout
        repos = try c.decodeIfPresent([String: String].self, forKey: .repos) ?? [:]
        repoUrls = try c.decodeIfPresent([String: [String: String]].self, forKey: .repoUrls) ?? [:]
        harnesses = Self.backfillingModelCommand(Self.backfillingResumeCommand(
            try c.decodeIfPresent([String: HarnessConfig].self, forKey: .harnesses) ?? d.harnesses, default: d), default: d)
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? d.order
    }

    /// A `config.json` written before `resumeCommand` existed (every install from before
    /// #94) has its own `"amp"`/`"claude"` harness objects with no such key at all, which
    /// decodes `resumeCommand` to `nil` — forever, since the `harnesses` key being present
    /// at all makes the whole dict win over `d.harnesses` above, never merging per-key. The
    /// result: "Continue session" can never appear for anyone who had already customized
    /// Settings → Prompts before this feature shipped, even when the Amp thread lookup
    /// finds a thread — the harness that would resume it is never `validResumeCommand`.
    /// Backfills only `resumeCommand`, only on a decoded entry that has none, for the
    /// known default harness keys; every other customization (`command`, `url`, `enabled`)
    /// is the user's own and untouched. A user who wants to opt a harness out of resuming
    /// keeps that choice: set `"resumeCommand": ""` explicitly and it decodes to a non-nil
    /// empty string, which this never overwrites. A default key entirely ABSENT from the
    /// user's own `harnesses` (not merely missing `resumeCommand` on an existing object) is
    /// not created here — `harnesses[key]?.resumeCommand = …` is a no-op through optional
    /// chaining when `harnesses[key]` is nil — so that harness stays absent rather than
    /// reappearing with just a `resumeCommand`. In practice this never happens:
    /// `PromptTemplateStore.writeConfig` always re-serializes the whole in-memory struct, so
    /// a saved `config.json` always carries every known harness key once Settings has ever
    /// written it.
    private static func backfillingResumeCommand(_ harnesses: [String: HarnessConfig], default d: PromptConfig) -> [String: HarnessConfig] {
        var harnesses = harnesses
        for key in d.harnesses.keys {
            guard harnesses[key]?.resumeCommand == nil, let defaultResume = d.harnesses[key]?.resumeCommand else { continue }
            harnesses[key]?.resumeCommand = defaultResume
        }
        return harnesses
    }

    /// Default `command`s earlier versions wrote into `config.json`: they are still "the stock command",
    /// so the backfill above still adds the model launch to a config that carries one.
    private static let legacyDefaultCommands: [String: [String]] = ["amp": ["echo {{prompt}} | amp"]]

    /// Same problem as `resumeCommand` above, for `modelCommand`: a `config.json` written before it
    /// existed has a `claude` object with no such key, and the whole `harnesses` dict wins over the
    /// default, so `model:` in a template would silently do nothing for anyone who had customized
    /// Settings → Prompts. Backfills only an absent `modelCommand` on a known default harness whose
    /// `command` is still the default's: a model launch runs `modelCommand` INSTEAD of `command`, so
    /// adding the stock one to a customised `command` (e.g. `claude --dangerously-skip-permissions
    /// {{prompt}}`) would launch a `model:` template without the user's flags. Such a harness keeps
    /// no `modelCommand` until the user writes one. A real value or an explicit `""` (opt-out) is
    /// never touched.
    private static func backfillingModelCommand(_ harnesses: [String: HarnessConfig], default d: PromptConfig) -> [String: HarnessConfig] {
        var harnesses = harnesses
        for key in d.harnesses.keys {
            let command = harnesses[key]?.command?.trimmingCharacters(in: .whitespacesAndNewlines)
            let stock = [d.harnesses[key]?.command] + (legacyDefaultCommands[key] ?? []).map { Optional($0) }
            guard harnesses[key]?.modelCommand == nil, let defaultModel = d.harnesses[key]?.modelCommand,
                  stock.contains(where: { $0?.trimmingCharacters(in: .whitespacesAndNewlines) == command }) else { continue }
            harnesses[key]?.modelCommand = defaultModel
        }
        return harnesses
    }

    static let `default` = PromptConfig(
        checkout: "gh pr checkout {{pr.number}}",
        repos: [:],
        harnesses: [
            // Development: runs in your terminal, in the repo's local clone.
            "claude": HarnessConfig(label: "Claude", command: "claude {{prompt}}", url: nil,
                                    resumeCommand: "claude --resume {{session}} {{prompt}}",
                                    // `--model` takes an alias (haiku / sonnet / opus) or a full model ID.
                                    modelCommand: "claude --model {{model}} {{prompt}}"),
            // Amp: piped stdin becomes the first message in Amp's interactive CLI; `threads
            // continue` resumes a thread's own conversation the same way. Best-effort default —
            // it's a plain string here, fully editable if Amp's CLI changes. `printf '%s\n'` rather
            // than `echo`: zsh's `echo` expands backslash escapes, so a `\n` or `\t` in the prompt
            // would reach Amp as a newline or tab.
            "amp": HarnessConfig(label: "Amp", command: "printf '%s\\n' {{prompt}} | amp", url: nil,
                                 resumeCommand: "printf '%s\\n' {{prompt}} | amp threads continue {{session}}",
                                 // `--mode` takes a smart/rush-style mode or a model as `provider/name`
                                 // (`amp models` lists them), so one template can use GPT or Claude here.
                                 //
                                 // `printf '%s\n'` rather than `echo`: zsh's `echo` expands backslash
                                 // escapes, so a `\n` or `\t` in the prompt would reach Amp as a newline/tab.
                                 modelCommand: "printf '%s\\n' {{prompt}} | amp --mode {{model}}"),
            // Analysing telemetry and verifying previews: opens in the browser.
            "agent0": HarnessConfig(label: "Agent0", command: nil,
                                    url: "https://app.dash0.com/goto/agent0?auto_submit=true&initial_prompt={{prompt}}",
                                    // A PR Agent0 opened names its thread in the description
                                    // (`Agent0ThreadLookup`); this reopens that thread. Best-effort
                                    // default, fully editable like the Amp one.
                                    resumeCommand: "https://app.dash0.com/goto/agent0?thread_id={{session}}&auto_submit=true&initial_prompt={{prompt}}"),
        ],
        order: ["claude", "amp", "agent0"]
    )

    /// ALL harnesses (enabled or not) in priority order: `order` first, then the rest by label.
    var orderedHarnesses: [(key: String, value: HarnessConfig)] {
        var rank: [String: Int] = [:]
        for (i, key) in order.enumerated() where rank[key] == nil { rank[key] = i }
        return harnesses.sorted { a, b in
            let ra = rank[a.key] ?? Int.max, rb = rank[b.key] ?? Int.max
            if ra != rb { return ra < rb }
            return a.value.label.localizedCaseInsensitiveCompare(b.value.label) == .orderedAscending
        }.map { (key: $0.key, value: $0.value) }
    }

    /// Enabled harnesses in priority order — what pickers offer; the first is the default.
    var enabledHarnesses: [(key: String, value: HarnessConfig)] {
        orderedHarnesses.filter { $0.value.isEnabled }
    }

    /// Moves a harness up (`-1`) or down (`+1`) in priority. Pure; no-op at the ends.
    func moving(_ key: String, by delta: Int) -> PromptConfig {
        var keys = orderedHarnesses.map(\.key)
        guard let i = keys.firstIndex(of: key), keys.indices.contains(i + delta) else { return self }
        keys.swapAt(i, i + delta)
        var copy = self
        copy.order = keys
        return copy
    }

    /// Enables or disables a harness (enabled is stored as an absent field). Pure.
    func settingEnabled(_ key: String, _ on: Bool) -> PromptConfig {
        var copy = self
        copy.harnesses[key]?.enabled = on ? nil : false
        return copy
    }

    /// `repoUrls` entries that apply to `repo`, least → most specific, with their original keys.
    func matchingRepoUrls(forRepo repo: String) -> [(pattern: String, overrides: [String: String])] {
        let owner = repo.split(separator: "/", maxSplits: 1).first.map(String.init) ?? repo
        return ["*", "\(owner)/*", repo].compactMap { pattern in
            repoUrls.first(where: { $0.key.caseInsensitiveCompare(pattern) == .orderedSame })
                .map { (pattern: $0.key, overrides: $0.value) }
        }
    }

    /// Overrides of web harnesses that lack `{{prompt}}` — they would fail every launch.
    var brokenRepoUrls: [(pattern: String, harness: String)] {
        repoUrls.flatMap { pattern, overrides in
            overrides.compactMap { key, raw in
                let url = raw.trimmingCharacters(in: .whitespaces)
                return !url.isEmpty && harnesses[key]?.isWeb == true && !url.contains(PromptEngine.promptToken)
                    ? (pattern: pattern, harness: key) : nil
            }
        }.sorted { ($0.pattern, $0.harness) < ($1.pattern, $1.harness) }
    }

    /// This config with each web harness's `url` swapped for the repo's `repoUrls` override
    /// (case-insensitive `owner/repo`, `owner/*` or `*`; the most specific match wins per
    /// harness). Blank overrides and CLI harnesses are left alone.
    func resolved(forRepo repo: String) -> PromptConfig {
        // Least → most specific, so a later layer wins per harness key: `*`, `owner/*`, `owner/repo`.
        var copy = self
        for (_, overrides) in matchingRepoUrls(forRepo: repo) {
            for (key, raw) in overrides {
                let url = raw.trimmingCharacters(in: .whitespaces)
                if !url.isEmpty, copy.harnesses[key]?.isWeb == true { copy.harnesses[key]?.url = url }
            }
        }
        return copy
    }

    /// Local path for a repo (case-insensitive `owner/repo` match), `~` expanded.
    func localPath(forRepo repo: String) -> String? {
        guard let raw = repos.first(where: { $0.key.caseInsensitiveCompare(repo) == .orderedSame })?.value,
              !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return (raw as NSString).expandingTildeInPath
    }
}

// MARK: - Target

/// What a prompt runs on: one PR, the whole stack it belongs to, or issues.
struct PromptTarget: Equatable {
    /// The PR the user acted on; nil for an issue target.
    var anchor: PRSnapshot?
    /// Its stack, bottom → top (merge order); just `[anchor]` when it isn't stacked.
    var members: [PRSnapshot]
    /// Run on every member rather than just `anchor`. Ignored when not stacked.
    var wholeStack: Bool
    /// `members` is an arbitrary header group (a deck section), not a merge-ordered stack:
    /// no stack wording, no `stacked` state token.
    var isGroup: Bool = false
    /// Non-empty for an issue target: the issue, or an Issues-tab section's issues.
    var issues: [IssueSnapshot] = []

    init(anchor: PRSnapshot, members: [PRSnapshot], wholeStack: Bool, isGroup: Bool = false) {
        self.anchor = anchor
        self.members = members
        self.wholeStack = wholeStack
        self.isGroup = isGroup
    }

    /// A prompt on one issue, or on a section of issues (`isGroup`).
    init(issues: [IssueSnapshot], isGroup: Bool = false) {
        precondition(!issues.isEmpty, "an issue prompt target needs at least one issue")
        self.anchor = nil
        self.members = []
        self.wholeStack = false
        self.isGroup = isGroup
        self.issues = issues
    }

    /// This target is about issues, not PRs.
    var isIssue: Bool { !issues.isEmpty }
    /// Which templates apply: PR or issue ones.
    var subject: PromptSubject { isIssue ? .issues : .prs }

    /// The PRs the prompt covers (empty for an issue target).
    var prs: [PRSnapshot] {
        guard let anchor else { return [] }
        return wholeStack && members.count > 1 ? members : [anchor]
    }
    /// Whose repo, branch and checkout the session uses: a stack's base, else the PR.
    /// PR targets only — an issue target has no PR (use `repoFullName`).
    var primary: PRSnapshot { prs[0] }
    /// The repo the session belongs to (an issue section uses its first issue's repo).
    var repoFullName: String { isIssue ? issues[0].repoFullName : primary.repoFullName }
    /// The anchor sits in a stack (so the scope can be switched, and `stacked` applies).
    var isStacked: Bool { members.count > 1 }
    var isStack: Bool { isIssue ? issues.count > 1 : prs.count > 1 }
    /// Whether the checkout pre-step runs: an issue prompt never checks out — `gh pr checkout`
    /// has no meaning for an issue — whatever the template says.
    func runsCheckout(_ templateWantsCheckout: Bool) -> Bool { templateWantsCheckout && !isIssue }
    /// How many items the prompt covers.
    var count: Int { isIssue ? issues.count : prs.count }
    /// Bounded telemetry vocabulary: a section is a group, a merge-ordered chain is a stack.
    var telemetryScope: String { isGroup ? "group" : isStack ? "stack" : "single" }

    /// The one PR a recorded session can resume for: not an issue, not a stack or a section
    /// group — a registry entry is keyed to one PR, which has no meaning for several at once.
    var resumableRepoNumber: (repo: String, number: Int)? {
        guard !isIssue, !isGroup, prs.count == 1 else { return nil }
        return (prs[0].repoFullName, prs[0].number)
    }

    var context: PromptContext {
        if isIssue {
            var c = PromptContext(issues: issues)
            c.isGroup = isGroup
            return c
        }
        var c = PromptContext(prs: prs)
        c.isGroup = isGroup
        return c
    }

    func state(myLogin: String) -> Set<String> {
        if isIssue { return [] }   // issue templates are not state-suggested yet
        return PromptState.active(prs: prs, myLogin: myLogin, stacked: isStack && !isGroup)
    }

    /// "#123", "stack #1 → #4 (4 PRs)" or "3 issues".
    var title: String {
        if isIssue { return issues.count > 1 ? "\(issues.count) issues" : "#\(issues[0].number)" }
        return isGroup && isStack ? "\(prs.count) PRs"
            : isStack ? "stack #\(prs.first!.number) → #\(prs.last!.number) (\(prs.count) PRs)" : "#\(anchor!.number)"
    }
}

// MARK: - Context

/// The PR facts available to `{{pr.*}}` placeholders.
struct PromptContext: Equatable {
    var values: [String: String]

    init(values: [String: String]) { self.values = values }

    init(pr: PRSnapshot) { self.init(prs: [pr]) }

    /// `prs` is one PR, or a stack bottom → top. `{{pr.*}}` describes the FIRST one (the
    /// stack's base: the repo and branch the agent works in); `{{stack.*}}` lists them all
    /// and is defined for a single PR too (size 1), so one template works for both.
    init(prs: [PRSnapshot]) {
        let pr = prs[0]
        let owner = pr.repoFullName.split(separator: "/").first.map(String.init) ?? ""
        values = [
            "pr.url": pr.htmlUrl,
            "pr.number": String(pr.number),
            "pr.title": pr.title,
            "pr.repo": pr.repoFullName,
            "pr.owner": owner,
            "pr.branch": pr.headRefName,
            "pr.base": pr.baseRefName,
            "pr.author": pr.author,
            "stack.size": String(prs.count),
            "stack.prs": PRListExport.markdown(prs: prs),
            "stack.urls": prs.map(\.htmlUrl).joined(separator: "\n"),
            "stack.branches": prs.map(\.headRefName).filter { !$0.isEmpty }.joined(separator: "\n"),
        ]
    }

    /// `issues` is one issue, or an Issues-tab section. `{{issue.*}}` describes the FIRST one
    /// (the repo the session belongs to); `{{issues.*}}` lists them all and is defined for a
    /// single issue too (size 1), so one template works for both.
    init(issues: [IssueSnapshot]) {
        let issue = issues[0]
        values = [
            "issue.url": issue.url,
            "issue.number": String(issue.number),
            "issue.title": issue.title,
            "issue.repo": issue.repoFullName,
            "issue.owner": issue.displayOrg,
            "issue.author": issue.author,
            "issue.labels": issue.labels.joined(separator: ", "),
            "issue.assignees": issue.assignees.joined(separator: ", "),
            "issues.size": String(issues.count),
            "issues.list": PRListExport.markdown(issues: issues),
            "issues.urls": issues.map(\.url).joined(separator: "\n"),
        ]
    }

    /// More than one PR.
    /// The PRs are a deck section, not a stack: only changes the appended wording.
    var isGroup = false
    var isStack: Bool { (Int(values["stack.size"] ?? "1") ?? 1) > 1 }
    /// More than one issue.
    var isIssueList: Bool { (Int(values["issues.size"] ?? "1") ?? 1) > 1 }
    /// The context describes issues, not PRs.
    var isIssue: Bool { values["issue.url"] != nil }

    static let placeholderNames = ["pr.url", "pr.number", "pr.title", "pr.repo",
                                   "pr.owner", "pr.branch", "pr.base", "pr.author",
                                   "stack.size", "stack.prs", "stack.urls", "stack.branches",
                                   "issue.url", "issue.number", "issue.title", "issue.repo",
                                   "issue.owner", "issue.author", "issue.labels", "issue.assignees",
                                   "issues.size", "issues.list", "issues.urls"]
}

// MARK: - PR state → template suggestions

/// Which templates fit a PR right now. A template's `when:` is a small expression over
/// PR-state tokens: `,` separates alternatives (OR), `+` joins tokens inside one
/// alternative (AND), `!` negates a token.
///
///     # either situation
///     when: authored+conflict, authored+ci-failing
///     # someone else's, not a draft
///     when: reviewing+!draft
///
/// A comment must sit on its own line — a trailing `# …` would become part of the value.
///
/// Suggested templates float to the top of the picker and the menu, ordered by
/// `priority` (higher first); the rest keep their usual order below them.
enum PromptState {
    /// token → what it means (drives validation, Settings help and the README).
    static let tokens: [(name: String, meaning: String)] = [
        ("ci-failing", "CI failed or errored"),
        ("ci-passing", "CI is green"),
        ("ci-pending", "CI is still running"),
        ("conflict", "has a merge conflict"),
        ("changes-requested", "a reviewer requested changes"),
        ("approved", "approved"),
        ("review-required", "still needs a review"),
        ("unresolved-threads", "has unresolved review threads"),
        ("draft", "is a draft"),
        ("ready", "open and not a draft"),
        ("ready-to-merge", "approved, green, mergeable and not already queued"),
        ("open", "not merged or closed"),
        ("merged", "merged"),
        ("closed", "closed without merging"),
        ("authored", "you opened it (or committed to it)"),
        ("reviewing", "someone else's PR"),
        ("stacked", "the prompt targets a whole stack of PRs"),
    ]
    static var tokenNames: [String] { tokens.map(\.name) }

    /// The tokens that hold for `pr`.
    static func active(pr: PRSnapshot, myLogin: String) -> Set<String> {
        active(prs: [pr], myLogin: myLogin, stacked: false)
    }

    /// The tokens that hold for a PR or a stack: a state holds when ANY member has it —
    /// except the branch-fixing ones (`branchStateTokens`), which only the base PR counts,
    /// since that is the branch the session works on — plus `stacked` when the target is a
    /// whole stack (the caller passes `stacked`; a deck-section group does not) — NOT when a stacked PR is run on its own.
    static func active(prs: [PRSnapshot], myLogin: String, stacked: Bool) -> Set<String> {
        var all = Set<String>()
        for (index, pr) in prs.enumerated() {
            var tokens = single(pr: pr, myLogin: myLogin)
            // The session works on the BASE PR's branch (`{{pr.*}}` + checkout), so a problem
            // only a later member has must not suggest a fix-it template aimed at the base —
            // and the role is the base's too (a colleague's base under your PR is `reviewing`).
            if index > 0 { tokens.subtract(branchStateTokens.union(["authored", "reviewing"])) }
            all.formUnion(tokens)
        }
        if stacked { all.insert("stacked") }
        return all
    }

    /// States a template fixes by working on the PR's own branch.
    private static let branchStateTokens: Set<String> = ["conflict", "ci-failing", "changes-requested", "unresolved-threads"]

    private static func single(pr: PRSnapshot, myLogin: String) -> Set<String> {
        var s = Set<String>()
        if pr.ciStatus == .failure || pr.ciStatus == .error { s.insert("ci-failing") }
        if pr.ciStatus == .success { s.insert("ci-passing") }
        if pr.ciStatus == .pending { s.insert("ci-pending") }
        if pr.mergeable == false { s.insert("conflict") }
        if pr.reviewDecision == .changesRequested { s.insert("changes-requested") }
        if pr.reviewDecision == .approved { s.insert("approved") }
        if pr.reviewDecision == .reviewRequired { s.insert("review-required") }
        if pr.unresolvedThreadCount > 0 { s.insert("unresolved-threads") }
        let isOpen = !pr.closed && !pr.merged
        if pr.isDraft { s.insert("draft") }
        if isOpen { s.insert("open"); if !pr.isDraft { s.insert("ready") } }
        if pr.readyToMerge { s.insert("ready-to-merge") }
        if pr.merged { s.insert("merged") }
        if pr.closed && !pr.merged { s.insert("closed") }
        s.insert(PRSnapshot.loginsMatch(pr.author, myLogin) || pr.viewerIsCommitter ? "authored" : "reviewing")
        return s
    }

    typealias Term = (token: String, negated: Bool)

    /// Parses an expression into OR-alternatives of AND-terms, and the unknown tokens.
    static func parse(_ expression: String) -> (alternatives: [[Term]], unknown: [String]) {
        var alternatives: [[Term]] = []
        var unknown: [String] = []
        for alt in expression.split(separator: ",") {
            var terms: [Term] = []
            for raw in alt.split(separator: "+") {
                var t = raw.trimmingCharacters(in: .whitespaces).lowercased()
                guard !t.isEmpty else { continue }
                let negated = t.hasPrefix("!")
                if negated { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
                if !tokenNames.contains(t) { unknown.append(t) }
                terms.append((token: t, negated: negated))
            }
            if !terms.isEmpty { alternatives.append(terms) }
        }
        return (alternatives, unknown)
    }

    /// The first alternative that holds, rendered for display ("authored + ci-failing");
    /// nil when none does or the expression is empty/invalid.
    static func matchedAlternative(_ expression: String, active: Set<String>) -> String? {
        let parsed = parse(expression)
        guard parsed.unknown.isEmpty else { return nil }
        for alt in parsed.alternatives where alt.allSatisfy({ active.contains($0.token) != $0.negated }) {
            return alt.map { ($0.negated ? "not " : "") + $0.token }.joined(separator: " + ")
        }
        return nil
    }

    struct Ranked: Equatable {
        var template: PromptTemplate
        /// Why it is suggested; nil = not suggested.
        var reason: String?
    }

    /// Suggested templates first (priority high → low, ties keep file order), then the
    /// rest in file order. Stable, so the unsuggested list never reshuffles.
    /// - Parameter canRun: templates that fail it (a disabled harness, a quoted placeholder…)
    ///   are never suggested — starring something ↵ can only fail on is worse than silence.
    static func ordered(_ templates: [PromptTemplate], active: Set<String>,
                        canRun: (PromptTemplate) -> Bool = { _ in true }) -> [Ranked] {
        let ranked = templates.map {
            Ranked(template: $0, reason: canRun($0) ? matchedAlternative($0.when, active: active) : nil)
        }
        let suggested = ranked.enumerated().filter { $0.element.reason != nil }
            .sorted { a, b in
                a.element.template.priority != b.element.template.priority
                    ? a.element.template.priority > b.element.template.priority
                    : a.offset < b.offset
            }.map(\.element)
        return suggested + ranked.filter { $0.reason == nil }
    }
}

// MARK: - Engine (pure)

/// Bounded telemetry vocabulary for a failed launch — never the message, which names harnesses.
extension PromptError {
    var telemetryType: String {
        switch self {
        case .missingPromptPlaceholder: return "missing_prompt_placeholder"
        case .unknownHarness: return "unknown_harness"
        case .unknownPlaceholder: return "unknown_placeholder"
        case .harnessHasNoTarget: return "harness_has_no_target"
        case .placeholderInQuotes: return "placeholder_in_quotes"
        case .harnessDisabled: return "harness_disabled"
        case .unknownStateToken: return "unknown_state_token"
        case .repoUrlMissingPrompt: return "repo_url_missing_prompt"
        }
    }

    static func telemetryType(of error: Error) -> String {
        (error as? PromptError)?.telemetryType ?? "launch_error"
    }
}

enum PromptError: Error, Equatable, LocalizedError {
    case missingPromptPlaceholder(harness: String)
    case unknownHarness(String)
    case unknownPlaceholder(String)
    case harnessHasNoTarget(String)
    case placeholderInQuotes(String)
    case harnessDisabled(String)
    case unknownStateToken(String)
    case repoUrlMissingPrompt(pattern: String, harness: String)

    var errorDescription: String? {
        switch self {
        case .missingPromptPlaceholder(let h):
            return "Harness “\(h)” must contain {{prompt}} in its command or url — that's where the prompt is inserted."
        case .unknownHarness(let h):
            return "Unknown harness “\(h)” — add it to config.json."
        case .unknownPlaceholder(let p):
            return "Unknown placeholder {{\(p)}}."
        case .harnessHasNoTarget(let h):
            return "Harness “\(h)” needs a `command` or a `url`."
        case .unknownStateToken(let t):
            return "Unknown state “\(t)” in `when:` — known: \(PromptState.tokenNames.joined(separator: ", "))."
        case .repoUrlMissingPrompt(let pattern, let h):
            return "repoUrls “\(pattern)” for harness “\(h)” must contain {{prompt}} — that's where the prompt is inserted."
        case .harnessDisabled(let h):
            return "Harness “\(h)” is disabled — turn it on in Settings → Prompts."
        case .placeholderInQuotes(let p):
            return "{{\(p)}} is inside quotes in a command — remove the quotes; Mainline already quotes it safely."
        }
    }
}

/// What the launcher should do.
enum PromptLaunch: Equatable {
    case web(URL)
    /// A zsh script for a terminal, plus the prompt text it reads from a file.
    case terminal(script: String, promptText: String)
}

enum PromptEngine {
    static let promptToken = "{{prompt}}"
    /// Fills with the recorded session/thread ID in a harness's `resumeCommand`, exactly
    /// like `{{pr.*}}` placeholders — present in `context.values` only while resolving a
    /// resume launch (`launch(…, resumeSessionId:)`), never while rendering a template body.
    static let sessionToken = "{{session}}"
    /// Fills with a template's `model:` in a harness's `modelCommand`; like `{{session}}` it exists
    /// only while a launch resolves, so a template body that uses it is an unknown placeholder.
    static let modelToken = "{{model}}"
    /// Pseudo harness key the Run Prompt picker shows as "Continue session" when a PR has a
    /// recorded, resumable session. Never a real entry in `PromptConfig.harnesses`: resolving
    /// it (`continueSession(for:enabled:registry:config:)`) swaps it for the recorded agent's
    /// real harness key before anything validates or launches it.
    static let continueSessionHarnessKey = "__mainline_continue_session__"

    // MARK: Parse / serialize

    /// Parses a template file. Returns nil only when there is no usable name — a
    /// file without frontmatter is still a template, named after its file.
    static func parse(fileName: String, text: String) -> PromptTemplate? {
        var meta: [String: String] = [:]
        var body = text.replacingOccurrences(of: "\r\n", with: "\n")

        if body.hasPrefix("---\n") {
            let rest = body.dropFirst(4)
            if let end = rest.range(of: "\n---") {
                let header = rest[rest.startIndex..<end.lowerBound]
                var after = rest[end.upperBound...]
                if after.hasPrefix("\n") { after = after.dropFirst() }
                body = String(after)
                for line in header.split(separator: "\n", omittingEmptySubsequences: true) {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("#") { continue }
                    guard let colon = trimmed.firstIndex(of: ":") else { continue }
                    let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                    // Whole-line `#` comments only: a trailing ` #` would cut a name like
                    // "Fix #123 regressions" short.
                    meta[key] = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            }
        }

        let fallbackName = (fileName as NSString).deletingPathExtension
        let name = (meta["name"]?.isEmpty == false ? meta["name"]! : fallbackName)
        guard !name.isEmpty else { return nil }
        let checkout = ["true", "yes", "1"].contains((meta["checkout"] ?? "").lowercased())
        let keys = (meta["harness"] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let sections = splitHarnessSections(body)
        return PromptTemplate(
            fileName: fileName,
            name: name,
            harness: keys.first ?? "claude",
            checkout: checkout,
            body: sections.body,
            when: meta["when"] ?? "",
            priority: Int(meta["priority"] ?? "") ?? 0,
            extraHarnesses: Array(keys.dropFirst()),
            harnessBodies: sections.bodies,
            on: meta["on"] ?? "",
            hookScope: meta["scope"] ?? "",
            hookRole: meta["role"] ?? "",
            hookCheck: meta["check"] ?? "",
            subject: PromptSubject.parse(meta["for"]),
            hookEnabled: !["false", "no", "0", "off"].contains((meta["enabled"] ?? "").lowercased()),
            hookSelf: ["true", "yes", "1", "on"].contains((meta["self"] ?? "").lowercased()),
            hookMaxRuns: max(0, Int((meta["max-runs"] ?? "").trimmingCharacters(in: .whitespaces)) ?? 0),
            model: meta["model"] ?? ""
        )
    }

    /// Marker line that starts a harness's own prompt text: `--- harness: agent0`.
    private static let sectionMarker = "--- harness:"

    /// Splits a body into the shared text and per-harness sections. Each section runs from
    /// its marker line to the next marker. An empty section is dropped (= use the shared text).
    static func splitHarnessSections(_ text: String) -> (body: String, bodies: [String: String]) {
        var shared: [String] = []
        var bodies: [String: [String]] = [:]
        var current: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(sectionMarker) {
                let key = trimmed.dropFirst(sectionMarker.count).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { current = key; bodies[key] = bodies[key] ?? []; continue }
            }
            if let current { bodies[current, default: []].append(line) } else { shared.append(line) }
        }
        func clean(_ lines: [String]) -> String { lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        return (clean(shared), bodies.mapValues(clean).filter { !$0.value.isEmpty })
    }

    /// The text after the frontmatter: the shared prompt, then one `--- harness: key` section per
    /// harness that has its own wording.
    private static func bodyBlock(_ t: PromptTemplate) -> String {
        // Sections follow the order of `harnessKeys`; keys not in it keep a stable (sorted) order.
        let sectionKeys = t.harnessKeys + t.harnessBodies.keys.sorted().filter { !t.harnessKeys.contains($0) }
        let sections = sectionKeys.compactMap { key -> String? in
            guard let text = t.harnessBodies[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return "\n\(sectionMarker) \(key)\n\(text)\n"
        }.joined()
        return "\(t.body)\n\(sections)"
    }

    static func serialize(_ t: PromptTemplate) -> String {
        return """
        ---
        name: \(t.name)
        harness: \(t.harnessKeys.joined(separator: ", "))
        checkout: \(t.checkout ? "true" : "false")
        \(t.subject == .prs ? "" : "for: \(t.subject.rawValue)\n")\(t.when.isEmpty ? "" : "when: \(t.when)\n")\(t.priority == 0 ? "" : "priority: \(t.priority)\n")\(t.on.isEmpty ? "" : "on: \(t.on)\n")\(t.hookScope.isEmpty ? "" : "scope: \(t.hookScope)\n")\(t.hookRole.isEmpty ? "" : "role: \(t.hookRole)\n")\(t.hookCheck.isEmpty ? "" : "check: \(t.hookCheck)\n")\(t.hookEnabled ? "" : "enabled: false\n")\(t.hookSelf ? "self: true\n" : "")\(t.hookMaxRuns > 0 ? "max-runs: \(t.hookMaxRuns)\n" : "")\(t.model.isEmpty ? "" : "model: \(t.model)\n")---
        \(bodyBlock(t))
        """
    }

    // MARK: Patching an existing file

    /// The frontmatter keys Settings edits. Every other key and every `#` comment in a file is left alone.
    static let ownedKeys = ["name", "harness", "checkout", "for", "when", "priority", "on", "scope", "role", "check", "enabled", "self", "max-runs", "model"]

    /// Sets (`set`) or drops (`remove`) frontmatter keys in `text` line by line, so comments, blank lines,
    /// unknown keys and their order survive. A key already present keeps its line when the value is
    /// unchanged; a key not present is added just before the closing `---`; an empty value removes.
    /// A file with no frontmatter gains one. The body is returned untouched.
    static func patchFrontmatter(_ text: String, set: [String: String], remove: Set<String> = []) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.components(separatedBy: "\n")
        let canonical = ownedKeys.filter { set[$0] != nil } + set.keys.filter { !ownedKeys.contains($0) }.sorted()
        func line(_ key: String) -> String { "\(key): \(set[key] ?? "")" }
        guard normalized.hasPrefix("---\n"), let end = lines.indices.dropFirst().first(where: { lines[$0].hasPrefix("---") }) else {
            let header = canonical.filter { !(set[$0] ?? "").isEmpty }.map(line)
            return (["---"] + header + ["---"]).joined(separator: "\n") + "\n" + normalized
        }
        var seen = Set<String>()
        var out: [String] = [lines[0]]
        for i in 1..<end {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let colon = trimmed.firstIndex(of: ":") else { out.append(raw); continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if remove.contains(key) || (set[key]?.isEmpty ?? false) { continue }
            guard let value = set[key] else { out.append(raw); continue }
            let current = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            seen.insert(key)
            out.append(current == value ? raw : line(key))
        }
        for key in canonical where !seen.contains(key) && !(set[key] ?? "").isEmpty && !remove.contains(key) { out.append(line(key)) }
        out.append(contentsOf: lines[end...])
        lines = out
        return lines.joined(separator: "\n")
    }

    /// `existing` rewritten with the values of `t`: the owned keys and the prompt change, nothing else does.
    static func patch(existing: String, with t: PromptTemplate) -> String {
        var set: [String: String] = [
            "name": t.name, "harness": t.harnessKeys.joined(separator: ", "), "checkout": t.checkout ? "true" : "false",
        ]
        var drop = Set<String>()
        func opt(_ key: String, _ value: String) { if value.isEmpty { drop.insert(key) } else { set[key] = value } }
        opt("for", t.subject == .prs ? "" : t.subject.rawValue)
        opt("when", t.when); opt("on", t.on); opt("scope", t.hookScope); opt("role", t.hookRole); opt("check", t.hookCheck)
        opt("priority", t.priority == 0 ? "" : String(t.priority))
        opt("enabled", t.hookEnabled ? "" : "false")
        opt("self", t.hookSelf ? "true" : ""); opt("max-runs", t.hookMaxRuns > 0 ? String(t.hookMaxRuns) : "")
        opt("model", t.model.trimmingCharacters(in: .whitespaces))
        let headerPatched = patchFrontmatter(existing, set: set, remove: drop)
        // Replace everything after the closing `---` with the template's prompt.
        let lines = headerPatched.components(separatedBy: "\n")
        guard let end = lines.indices.dropFirst().first(where: { lines[$0].hasPrefix("---") }) else { return headerPatched }
        return lines[...end].joined(separator: "\n") + "\n" + bodyBlock(t)
    }

    /// `Review PR!` → `review-pr`.
    static func slug(_ name: String) -> String {
        name.lowercased()
            .map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
    }

    /// `Review PR!` → `review-pr.md`, de-duplicated against `existing`.
    static func fileName(forName name: String, existing: Set<String>) -> String {
        let s = slug(name)
        let base = s.isEmpty ? "template" : s
        var candidate = "\(base).md"
        var n = 2
        while existing.contains(candidate) { candidate = "\(base)-\(n).md"; n += 1 }
        return candidate
    }

    /// The file a freshly created template or hook should move to once the user has named it, or nil to
    /// keep `current`. Only a file still carrying its placeholder name (`new-hook.md`, `new-hook-3.md`,
    /// `new-template.md`) is renamed: a file the user named, or one they renamed on disk, is never touched.
    /// `existing` is every OTHER file name, so the result cannot overwrite one.
    static func renamedFileName(current: String, name: String, existing: Set<String>) -> String? {
        let stem = current.hasSuffix(".md") ? String(current.dropLast(3)) : current
        var base = stem
        if let dash = stem.lastIndex(of: "-"), Int(stem[stem.index(after: dash)...]) != nil {
            base = String(stem[..<dash])
        }
        guard base == "new-hook" || base == "new-template" else { return nil }
        let wanted = slug(name)
        guard !wanted.isEmpty, wanted != base else { return nil }
        return fileName(forName: name, existing: existing)
    }

    // MARK: Validation

    /// Problems that would stop `template` from running; empty when it is fine.
    static func validate(_ template: PromptTemplate, config: PromptConfig) -> [PromptError] {
        var errors: [PromptError] = []
        // A template runs when ANY of its harnesses does; only when none can is a harness error shown.
        if runnableHarnesses(template, config: config).isEmpty {
            errors.append(contentsOf: validate(harnessKey: template.harness, config: config))
        }
        var seenNames = Set<String>()
        for text in [template.body] + template.harnessKeys.compactMap({ template.harnessBodies[$0] }) {
            for name in placeholders(in: text)
            where !PromptContext.placeholderNames.contains(name) && seenNames.insert(name).inserted {
                errors.append(.unknownPlaceholder(name))
            }
        }
        // A placeholder from the other subject's context can never fill: flag it now, not at run time.
        let foreign: (String) -> Bool = { name in
            switch template.subject {
            case .prs: return name.hasPrefix("issue.") || name.hasPrefix("issues.")
            case .issues: return name.hasPrefix("pr.") || name.hasPrefix("stack.")
            case .both: return false
            }
        }
        for text in [template.body] + template.harnessKeys.compactMap({ template.harnessBodies[$0] }) {
            for name in placeholders(in: text) where foreign(name) && seenNames.insert(name).inserted {
                errors.append(.unknownPlaceholder(name))
            }
        }
        errors.append(contentsOf: PromptState.parse(template.when).unknown.map(PromptError.unknownStateToken))
        // `launch` refuses a quoted placeholder in `modelCommand` only when a model applies; surface it
        // here too, so the editor warns and a hook fails before its countdown, not after.
        for key in template.harnessKeys where !template.model(for: key).isEmpty {
            guard let harness = config.harnesses[key], harness.isEnabled, let modelCommand = harness.validModelCommand,
                  let bad = quotedPlaceholders(in: modelCommand).first else { continue }
            if !errors.contains(.placeholderInQuotes(bad)) { errors.append(.placeholderInQuotes(bad)) }
        }
        if template.checkout, let bad = quotedPlaceholders(in: config.checkout).first {
            errors.append(.placeholderInQuotes(bad))
        }
        return errors
    }

    /// The harnesses of `template` that can run right now (known, enabled, with a `{{prompt}}`
    /// target), in the template's own order.
    static func runnableHarnesses(_ template: PromptTemplate, config: PromptConfig) -> [String] {
        template.harnessKeys.filter { validate(harnessKey: $0, config: config).isEmpty }
    }

    /// `template` ready to run: on its default harness when that can run, else on the first
    /// one that can; unchanged when none can (so the run reports why).
    static func effective(_ template: PromptTemplate, config: PromptConfig) -> PromptTemplate {
        let runnable = runnableHarnesses(template, config: config)
        return template.resolved(for: runnable.first ?? template.harness)
    }

    /// The harness a free-typed "Ask" runs on: the one picked with ←/→ when it is still enabled,
    /// else what the row showed. Pure so the pick can't be lost between keypress and ↵.
    static func askHarnessKey(picked: String?, row: String, enabled: [String]) -> String {
        if let picked, enabled.contains(picked) { return picked }
        return row
    }

    /// The session `target` can resume, when `enabled` (the `session-reuse` flag AND
    /// `settings.offerSessionContinuation`) and a usable source exists for its one PR. Two
    /// sources, in order:
    ///
    /// 1. **`ampThreadId`** — the Amp thread Mainline asked Amp about for this PR
    ///    (`AmpThreadLookupCache`, looked up live by thread-PR linkage). It wins whenever
    ///    present: Amp links a thread to a PR it opens wherever the thread ran, cloud orbs
    ///    included, while the registry below only ever sees a PR opened on THIS Mac. Still
    ///    needs the `amp` harness itself to be configured, enabled, and resumable — a
    ///    thread link is of no use if nothing can act on it.
    /// 2. **`registry`** — the local capture-hook entry (`SessionRegistry`,
    ///    `~/.config/mainline/sessions.json`), written by the Claude Code and (optional) Amp
    ///    capture hooks. The only source for Claude Code, whose sessions are never visible
    ///    to Amp, and a fallback for Amp when no linked thread was found (lookup disabled,
    ///    `amp` not installed, offline, or genuinely no match).
    ///
    /// Both the picker (show the "Continue session" chip, and preselect it) and the launch
    /// path (resolve `continueSessionHarnessKey`) call this, so they can never disagree about
    /// whether a PR has a usable recorded session.
    static func continueSession(for target: PromptTarget, enabled: Bool, registry: SessionRegistry,
                                config: PromptConfig, ampThreadId: String? = nil,
                                agent0ThreadId: String? = nil) -> (agent: String, sessionId: String)? {
        guard enabled, target.resumableRepoNumber != nil else { return nil }
        func resumable(_ agent: String) -> Bool {
            config.harnesses[agent]?.canResumeSession == true
        }
        if let ampThreadId, resumable("amp") { return ("amp", ampThreadId) }
        // The PR description names the Agent0 thread that opened it (`Agent0ThreadLookup`). Before
        // the registry: that only ever holds PRs opened by a Claude Code / Amp hook on this Mac.
        if let agent0ThreadId, resumable("agent0") { return ("agent0", agent0ThreadId) }
        guard let (repo, number) = target.resumableRepoNumber,
              let entry = registry.entry(repo: repo, number: number), resumable(entry.agent)
        else { return nil }
        return (entry.agent, entry.sessionId)
    }

    /// Opens an existing conversation only. Never use a resumeCommand here: it sends a prompt.
    static func sessionURL(agent: String, sessionId: String) -> URL? {
        switch agent {
        case "amp":
            guard sessionId.hasPrefix("T-"), UUID(uuidString: String(sessionId.dropFirst(2))) != nil else { return nil }
            return URL(string: "https://ampcode.com/threads/\(sessionId)")
        case "agent0":
            guard UUID(uuidString: sessionId) != nil else { return nil }
            var url = URLComponents(string: "https://app.dash0.com/goto/agent0")!
            url.queryItems = [URLQueryItem(name: "thread_id", value: sessionId),
                              URLQueryItem(name: "dataset", value: "default")]
            return url.url
        default:
            return nil
        }
    }

    /// `validate` minus what must not stop a run: a bad `when:` only affects suggestions.
    static func blockingErrors(_ template: PromptTemplate, config: PromptConfig) -> [PromptError] {
        validate(template, config: config).filter {
            if case .unknownStateToken = $0 { return false }
            return true
        }
    }

    static func validate(harnessKey: String, config: PromptConfig) -> [PromptError] {
        guard let harness = config.harnesses[harnessKey] else { return [.unknownHarness(harnessKey)] }
        if !harness.isEnabled { return [.harnessDisabled(harnessKey)] }
        if harness.target.isEmpty { return [.harnessHasNoTarget(harnessKey)] }
        if !harness.target.contains(promptToken) { return [.missingPromptPlaceholder(harness: harnessKey)] }
        if let command = harness.command, let bad = quotedPlaceholders(in: command).first {
            return [.placeholderInQuotes(bad)]
        }
        return []
    }

    /// Placeholders that sit inside shell quotes in `command`: any `{{pr.*}}` (its value
    /// is single-quoted on substitution, which only protects it OUTSIDE quotes — inside
    /// double quotes a PR title like `$(…)` would still run) and `{{prompt}}` (it expands
    /// to its own double-quoted `"$(cat …)"`, so inside either kind of quote that
    /// substitution leaves the `$(…)` unquoted and the prompt splits into many arguments).
    static func quotedPlaceholders(in command: String) -> [String] {
        var found: [String] = []
        var quote: Character?
        var i = command.startIndex
        while i < command.endIndex {
            let c = command[i]
            if c == "\\" && quote != "'" {            // an escaped character is never a quote
                i = command.index(after: i)
                if i < command.endIndex { i = command.index(after: i) }
                continue
            }
            if quote == nil {
                if c == "'" || c == "\"" { quote = c }
            } else if c == quote {
                quote = nil
            } else if c == "{", command[i...].hasPrefix("{{"),
                      let close = command.range(of: "}}", range: i..<command.endIndex) {
                let name = command[command.index(i, offsetBy: 2)..<close.lowerBound]
                    .trimmingCharacters(in: .whitespaces)
                if name == "prompt" || name == "model" || PromptContext.placeholderNames.contains(name) { found.append(name) }
                i = close.upperBound
                continue
            }
            i = command.index(after: i)
        }
        return found
    }

    /// Names inside `{{…}}`, in order.
    static func placeholders(in text: String) -> [String] {
        var out: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: "{{"), let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) {
            out.append(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces))
            rest = rest[close.upperBound...]
        }
        return out
    }

    // MARK: Rendering

    /// Replaces every `{{pr.*}}` in `text` via `transform` and `{{prompt}}` with `prompt`
    /// (left as the literal token when nil), in ONE pass — substituted values are never
    /// re-scanned, so a PR title containing `{{prompt}}` stays inert text.
    /// Throws on an unknown placeholder.
    static func substitute(_ text: String, context: PromptContext, prompt: String? = nil,
                           transform: (String) -> String = { $0 }) throws -> String {
        var result = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{{") {
            guard let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) else { break }
            result += rest[rest.startIndex..<open.lowerBound]
            let name = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if name == "prompt" {
                result += prompt ?? promptToken
            } else if let value = context.values[name] {
                result += transform(value)
            } else {
                throw PromptError.unknownPlaceholder(name)
            }
            rest = rest[close.upperBound...]
        }
        result += rest
        return result
    }

    /// The prompt text a template produces for a PR.
    static func renderBody(_ template: PromptTemplate, context: PromptContext) throws -> String {
        // `{{prompt}}` in a body would recurse into itself — it is reserved.
        if placeholders(in: template.body).contains("prompt") { throw PromptError.unknownPlaceholder("prompt") }
        return withStackContext(try substitute(template.body, context: context),
                                source: template.body, context: context)
    }

    /// On a stack, a template that never mentions `{{stack.*}}` would silently see only the
    /// base PR; append the stack list so it still knows about the rest.
    static func withStackContext(_ rendered: String, source: String, context: PromptContext) -> String {
        if context.isIssueList, !placeholders(in: source).contains(where: { $0.hasPrefix("issues.") }) {
            return rendered + "\n\nThis covers \(context.values["issues.size"] ?? "?") issues (they may be unrelated, possibly in different repos):\n"
                + (context.values["issues.list"] ?? "")
        }
        guard context.isStack,
              !placeholders(in: source).contains(where: { $0.hasPrefix("stack.") }) else { return rendered }
        let size = context.values["stack.size"] ?? "?"
        let intro = context.isGroup
            ? "This covers \(size) PRs (they may be unrelated, possibly in different repos):\n"
            : "This is a stack of \(size) PRs (bottom → top, merge order):\n"
        return rendered + "\n\n" + intro + (context.values["stack.prs"] ?? "")
    }

    /// Single-quote a value for zsh.
    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// RFC 3986 unreserved characters only, so `&`, `=`, `#`, `+` and `?` in a
    /// prompt can't break out of the query value.
    static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// The model a launch will actually run on: `model` trimmed, when it is set, the harness has a valid
    /// `modelCommand`, and the launch is not resuming a session (a resumed conversation keeps its own
    /// model). Nil means the harness runs on its default. One rule for the launch and the toast.
    static func appliedModel(_ model: String?, harness: HarnessConfig?, resumeSessionId: String?) -> String? {
        let model = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !model.isEmpty, let harness, harness.validModelCommand != nil else { return nil }
        if resumeSessionId != nil, harness.validResumeCommand != nil { return nil }
        return model
    }

    /// Builds the launch for an already-rendered prompt.
    /// - Parameters:
    ///   - promptFile: where the launcher will write `prompt` so a CLI harness reads it
    ///     via `"$(cat …)"` — no quoting of arbitrary text into the command line.
    ///   - workingDirectory: nil starts in the user's home directory.
    ///   - resumeSessionId: continues a recorded session instead of starting fresh, using
    ///     `harness.resumeCommand` with `{{session}}` filled in. A harness with no
    ///     `validResumeCommand` just runs fresh — the caller already decided whether to
    ///     offer resume at all (`PromptEngine.continueSession`), so this never errors here.
    ///   - model: the template's `model:`; switches to `harness.modelCommand` when the harness has a
    ///     valid one (see `appliedModel`), else it is ignored and the harness runs on its default.
    static func launch(prompt: String, harnessKey: String, config: PromptConfig,
                       context: PromptContext, checkout: Bool,
                       workingDirectory: String?, promptFile: String,
                       resumeSessionId: String? = nil, model: String? = nil) throws -> PromptLaunch {
        if let error = validate(harnessKey: harnessKey, config: config).first { throw error }
        let harness = config.harnesses[harnessKey]!

        var context = context
        let variantTarget: String?
        if let resumeSessionId, let valid = harness.validResumeCommand {
            context.values["session"] = resumeSessionId
            variantTarget = valid
        } else if let model = appliedModel(model, harness: harness, resumeSessionId: resumeSessionId),
                  let valid = harness.validModelCommand {
            if let bad = quotedPlaceholders(in: valid).first { throw PromptError.placeholderInQuotes(bad) }
            context.values["model"] = model
            variantTarget = valid
        } else {
            variantTarget = nil
        }

        if harness.isWeb {
            let urlTemplate = variantTarget ?? harness.url ?? ""
            let filled = try substitute(urlTemplate, context: context,
                                        prompt: percentEncode(prompt), transform: percentEncode)
            guard let url = URL(string: filled) else { throw PromptError.harnessHasNoTarget(harnessKey) }
            return .web(url)
        }

        let command = try substitute(variantTarget ?? harness.command ?? "", context: context,
                                     prompt: "\"$(cat \(shellQuote(promptFile)))\"", transform: shellQuote)

        var lines = ["#!/bin/zsh -il"]
        if let dir = workingDirectory { lines.append("cd \(shellQuote(dir)) || exit 1") }
        if checkout, workingDirectory != nil {
            if let bad = quotedPlaceholders(in: config.checkout).first { throw PromptError.placeholderInQuotes(bad) }
            let pre = try substitute(config.checkout, context: context, transform: shellQuote)
            if !pre.trimmingCharacters(in: .whitespaces).isEmpty {
                // A failed checkout must stop the session: the fix-it templates push, and
                // would otherwise push from whatever branch the clone happens to be on.
                lines.append(pre + " || { echo '⚠︎ checkout failed — not starting the session'; exit 1; }")
            }
        }
        lines.append(command)
        return .terminal(script: lines.joined(separator: "\n") + "\n", promptText: prompt)
    }

    // MARK: Picker filtering

    /// Case-insensitive match on name or harness label; empty query keeps everything.
    static func filter(_ templates: [PromptTemplate], query: String, config: PromptConfig) -> [PromptTemplate] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return templates }
        return templates.filter { t in
            t.name.lowercased().contains(q)
                || t.harnessKeys.contains { config.harnesses[$0]?.label.lowercased().contains(q) ?? false }
        }
    }

    /// Wraps a free-typed prompt with the PR it is about.
    static func customBody(_ typed: String, issue: Bool = false) -> String {
        issue ? "Regarding {{issue.url}} ({{issue.title}}):\n\n\(typed)"
              : "Regarding {{pr.url}} ({{pr.title}}):\n\n\(typed)"
    }
}

// MARK: - Starter files

enum PromptStarters {
    static let readme = """
    Mainline prompt templates
    =========================

    Each *.md file in this folder is one template. Right-click a PR → "Run prompt",
    or press the Prompt key (default A) in the deck, to pick one. Edits here show up
    in Mainline immediately; you can also edit them in Settings → Prompts.

    File format
    -----------
        ---
        # Whole-line comments like this one are ignored (not trailing ones).
        name: Review PR
        harness: claude
        checkout: true
        ---
        Your prompt. Placeholders: {{pr.url}} {{pr.number}} {{pr.title}} {{pr.repo}}
        {{pr.owner}} {{pr.branch}} {{pr.base}} {{pr.author}}

    PRs or issues
    -------------
    Add `for: issues` (or `for: both`) to run a template on issues instead of PRs; with no
    `for:` it is a PR template, so it never shows up on an issue. On an issue (press the
    Prompt key on an Issues-tab row, or right-click an issue or a section header) use:

        {{issue.url}} {{issue.number}} {{issue.title}} {{issue.repo}} {{issue.owner}}
        {{issue.author}} {{issue.labels}} {{issue.assignees}}

    and these list every issue when a whole section is run (size 1 for a single issue; a
    template that mentions none of them gets the list appended):

        {{issues.size}}  {{issues.list}}  {{issues.urls}}

    {{pr.*}} is not available in an issue template, and an issue prompt never runs the
    checkout step. The issue body is not included: the agent reads it from {{issue.url}}.

    Several harnesses for one template
    ----------------------------------
    List more than one, comma-separated: the first is the default, and in the picker
    ←/→ switch between them before ↵ runs. A harness that needs its own wording (Claude
    Code has slash commands, Agent0 does not) gets a section after the shared prompt:

        harness: claude, agent0
        ---
        /ci-auto-fix {{pr.url}}

        --- harness: agent0
        CI is failing on {{pr.url}}. Find the cause and fix it on {{pr.branch}}.

    A harness without a section uses the shared prompt. A disabled harness drops out
    of the choices; the template still runs on the others.

    Choosing the AI model
    ---------------------
    Add `model:` to run one template on a specific model; templates without it use the
    harness's own default. Whatever you write is passed to the harness's `modelCommand`
    (config.json), where it fills {{model}}. Claude takes an alias (haiku, sonnet, opus) or a
    full model ID; Amp takes `provider/name` (run `amp models` to list them), so it can use
    GPT as well as Claude:

        model: haiku

    Harnesses name models differently, so list one per harness when a template offers several.
    A bare value is the fallback for harnesses without their own entry:

        model: claude=haiku, amp=openai/gpt-6-astra

    A model ID cannot contain a comma (it separates the entries). `name=` counts as a
    harness entry only when `name` is one of the template's harnesses; any other `=` is
    part of a bare model ID.

    A harness with no `modelCommand` (Agent0) ignores `model:`, and so does "Continue
    session", which keeps the session's own model. See config.json below.

    Suggesting templates by PR state
    --------------------------------
    Add `when:` to float a template to the top of the picker and the right-click menu
    when the PR is in that state, and `priority:` to order templates that match at once
    (higher first; default 0). Templates without `when:` stay available, just never
    floated. Syntax: `,` = or, `+` = and, `!` = not:

        # either situation
        when: authored+conflict, authored+ci-failing
        # someone else's PR, not a draft
        when: reviewing+ready

    Hooks: run a template automatically
    -----------------------------------
    Add `on:` and the template ALSO runs by itself when a poll sees that change. A countdown
    notification (Cancel button) shows first; Settings → Prompts can pause all hooks.

        on: approved, ci-failed          # triggers, comma-separated
        scope: acme/*, me/side-project   # optional: owner/repo, owner/*, * (default everywhere)
        role: authored                   # authored (default) | reviewing | any
        when: !conflict                  # optional extra state guard, as above

    `self: true` lets your own comments and reviews start a hook (default: they never do);
    `max-runs: N` starts it at most N times per PR or issue.
    Triggers: \(HookTrigger.allCases.map(\.rawValue).joined(separator: ", ")). A hook never fires for a PR's first
    sighting, at most once per PR + trigger per 30 minutes, and at most 10 launches an hour.
    `role` defaults to authored so an agent never starts on a stranger's PR unless you say so.
    A hook never runs the checkout step (parallel hooks would switch branches in one clone):
    have the prompt create its own worktree from {{pr.branch}}.

    Comments must be on their own line: a trailing "# …" would become part of the value.
    A bad `when:` only switches the suggestion off — the template still runs.

    States: \(PromptState.tokenNames.joined(separator: " "))

    Stacks
    ------
    Run a prompt on a whole stack of PRs (A on any stacked PR, or right-click ▸ Run Prompt
    on Stack). {{pr.*}} is then the stack's BASE PR — the repo and branch the agent works in —
    and these list every PR, bottom → top:

        {{stack.size}}  {{stack.prs}} (Markdown list with CI/review state)  {{stack.urls}}  {{stack.branches}}

    They work for a single PR too (size 1). A template that doesn't mention any {{stack.*}}
    gets the stack list appended automatically. A state holds for a stack when ANY of its
    PRs has it — except conflict, ci-failing, changes-requested, unresolved-threads and the
    authored / reviewing role, which only the base PR counts (the session works on its
    branch; run on a single PR to fix a later one) — and `stacked` holds when the prompt targets a whole stack (not when a
    stacked PR is run on its own).

    config.json
    -----------
    "harnesses" maps a key to either a `command` (run in your terminal) or a `url`
    (opened in your browser). It MUST contain {{prompt}} — that is where the rendered
    template goes. Mainline refuses to run a harness that doesn't, so you always
    control how the prompt is passed:

        "claude": { "label": "Claude", "command": "claude {{prompt}}" }
        "agent0": { "label": "Agent0",      "url": "https://app.dash0.com/goto/agent0?auto_submit=true&initial_prompt={{prompt}}" }

    Defaults: Claude (development, in your terminal) and Agent0 (analysing
    telemetry and verifying previews, in your browser), in that priority. Add more
    harnesses the same way, e.g. "codex": { "label": "Codex", "command": "codex {{prompt}}" }

    "order" lists harness keys by priority (first = default: the one a free-typed
    prompt asks first). Set "enabled": false on a harness to hide it and refuse to
    run it. Settings → Prompts edits both with a toggle and up/down buttons.

    "modelCommand" is the command used instead of `command` for a template that sets
    `model:`. It must contain {{prompt}} and {{model}}, and, like {{pr.*}}, {{model}} must
    not be quoted (Mainline quotes it safely):

        "claude": { "label": "Claude", "command": "claude {{prompt}}",
                    "modelCommand": "claude --model {{model}} {{prompt}}" }

    In a url, {{prompt}} is percent-encoded for you. In a command it expands to the
    prompt as a single shell argument.

    "repos" maps owner/repo to your local clone, so CLI harnesses start there:

        "repos": { "dash0hq/dash0": "~/Workspace/dash0.git/main" }

    "repoUrls" overrides a web harness's url for one repo, e.g. to send a repo's
    Agent0 sessions to the dev stack and a specific org (must contain {{prompt}}):

        "repoUrls": {
            "mthines/mainline": {
                "agent0": "https://app.dash0-dev.com/goto/agent0?org=<org-id>&auto_submit=true&initial_prompt={{prompt}}"
            }
        }

    Keys may be a whole org ("mthines/*") or everything ("*"); an exact repo beats
    its org, which beats "*". Repos matching nothing use the harness's own url.

    "checkout" is the command a template runs first when it sets `checkout: true`
    (default: gh pr checkout {{pr.number}}; e.g. `gw checkout {{pr.branch}}`).
    Without a repos entry a CLI harness starts in ~ and the checkout is skipped.

    Don't wrap {{pr.*}} placeholders in quotes inside a command or checkout step:
    Mainline already quotes each value safely, and extra quotes would defeat that
    (a PR title is untrusted text). Mainline refuses to run such a command.
    """

    /// The first starter is written WITH comments so opening it teaches the format;
    /// the parser ignores `#` lines in the frontmatter.
    static func fileContents(for t: PromptTemplate) -> String {
        guard t.fileName == "review-pr.md" else { return PromptEngine.serialize(t) }
        return """
        ---
        # Each *.md file in this folder is one template (see README.txt).
        # name: what the picker and the right-click menu show.
        name: \(t.name)
        # harness: keys from ../config.json "harnesses" (claude, agent0, or your own). List several,
        #          comma-separated, to pick between them with ←/→ in the picker; the first is the default.
        #          A harness that needs its own wording gets a `--- harness: <key>` section (see fix-ci.md).
        harness: \(t.harnessKeys.joined(separator: ", "))
        # checkout: true runs config.json's "checkout" step in the repo's local clone first.
        #           Needs the repo listed under "repos" in config.json.
        checkout: true
        # when: float this template to the top when the PR is in this state. `,` = or, `+` = and,
        #       `!` = not. States: ci-failing ci-passing ci-pending conflict changes-requested approved
        #       review-required unresolved-threads draft ready ready-to-merge open merged closed authored reviewing stacked
        when: reviewing+ready
        # priority: orders templates that are suggested at once (higher first). Default 0.
        priority: 10
        # Everything below the closing --- is the prompt, sent as-is, with these filled in:
        # {{pr.url}} {{pr.number}} {{pr.title}} {{pr.repo}} {{pr.owner}} {{pr.branch}} {{pr.base}} {{pr.author}}
        ---
        \(t.body)

        """
    }

    static let templates: [PromptTemplate] = [
        PromptTemplate(
            fileName: "review-pr.md", name: "Review PR", harness: "claude", checkout: true,
            body: """
            Review {{pr.url}} — "{{pr.title}}" ({{pr.branch}} → {{pr.base}}).
            Focus on correctness, missed edge cases and unresolved review threads.
            Report findings ranked by severity; don't change any code.
            """,
            when: "reviewing+ready", priority: 10, extraHarnesses: ["agent0"]),
        PromptTemplate(
            fileName: "review-stack.md", name: "Review stack", harness: "claude", checkout: true,
            body: """
            Review this stack of PRs as one change set, bottom to top. Check that each PR
            stands on its own, then how they fit together.

            {{stack.prs}}

            Focus on correctness and on review feedback still unresolved. Don't change any code.
            """,
            when: "reviewing+stacked", priority: 12, extraHarnesses: ["agent0"]),
        PromptTemplate(
            fileName: "resolve-conflicts.md", name: "Resolve merge conflicts", harness: "claude", checkout: true,
            body: """
            {{pr.url}} ({{pr.branch}}) has merge conflicts with {{pr.base}}. Merge or
            rebase {{pr.base}} into the branch, resolve the conflicts keeping both sides'
            intent, run the tests, and push.
            """,
            when: "authored+conflict", priority: 30),
        PromptTemplate(
            fileName: "fix-ci.md", name: "Fix failing CI", harness: "claude", checkout: true,
            body: """
            CI is failing on {{pr.url}} ({{pr.branch}}). Read the failing job logs, find the
            cause, fix it on this branch, verify locally and push. Never weaken a test.
            """,
            when: "authored+ci-failing", priority: 20, extraHarnesses: ["agent0"],
            // A harness that can't do the shared wording gets its own: Agent0 has no local checkout.
            harnessBodies: ["agent0": """
            CI is failing on {{pr.url}} ({{pr.repo}}#{{pr.number}}). Read the failing job logs,
            find the cause and propose a fix for {{pr.branch}}. Never weaken a test.
            """]),
        PromptTemplate(
            fileName: "address-feedback.md", name: "Address review feedback", harness: "claude", checkout: true,
            body: """
            Read the review comments on {{pr.url}} and address each unresolved thread
            on this branch ({{pr.branch}}). Commit each fix separately.
            """,
            when: "authored+changes-requested, authored+unresolved-threads", priority: 15,
            extraHarnesses: ["agent0"]),
        PromptTemplate(
            fileName: "analyse-telemetry.md", name: "Analyse telemetry", harness: "agent0", checkout: false,
            body: """
            Look at the telemetry for the services {{pr.url}} ("{{pr.title}}") touches in
            {{pr.repo}}. Has error rate, latency or log volume changed since it was
            deployed? Report what you find and what it points to.
            """,
            when: "merged", priority: 5),
        PromptTemplate(
            fileName: "verify-preview.md", name: "Verify preview", harness: "agent0", checkout: false,
            body: """
            Verify the preview deployment of {{pr.url}} ("{{pr.title}}"): exercise the
            change, then check the telemetry from that traffic for errors and slow paths.
            """,
            when: "authored+ready+ci-passing", priority: 5),
        // Issue starters: `for: issues` keeps them off PRs. No checkout — an issue has no branch.
        PromptTemplate(
            fileName: "triage-issue.md", name: "Triage issue", harness: "claude", checkout: false,
            body: """
            Triage {{issue.url}} — "{{issue.title}}" in {{issue.repo}}.
            Read the issue and its comments, then say what it is (bug, feature, question),
            how severe or valuable it looks, what is missing to act on it, and suggest
            labels and a next step. Don't change any code or post anything.
            """,
            extraHarnesses: ["agent0"], subject: .issues),
        PromptTemplate(
            fileName: "plan-implementation.md", name: "Plan implementation", harness: "claude", checkout: false,
            body: """
            Plan the implementation of {{issue.url}} — "{{issue.title}}" in {{issue.repo}}.
            Read the issue and the relevant code, then propose a short plan: the approach,
            the files likely to change, the risks, and how to test it. Break it into
            small tasks that could each be a PR. Don't change any code.
            """,
            extraHarnesses: ["agent0"], subject: .issues),
    ]
}

// MARK: - Checks

#if DEBUG
enum PromptTemplateChecks {
    static func run() {
        let ctx = PromptContext(values: [
            "pr.url": "https://github.com/o/r/pull/12", "pr.number": "12", "pr.title": "feat: it's & more",
            "pr.repo": "o/r", "pr.owner": "o", "pr.branch": "feat/x", "pr.base": "main", "pr.author": "me",
        ])
        let cfg = PromptConfig.default
        // Telemetry vocabulary stays bounded: a PromptError maps to a fixed slug, anything else to one fallback.
        assert(PromptError.telemetryType(of: PromptError.unknownHarness("secret-harness")) == "unknown_harness", "telemetry error slug")
        assert(PromptError.telemetryType(of: CommentError.empty) == "launch_error", "telemetry error fallback")
        // A file keeps its placeholder name until the user names it; then it follows the name.
        assert(PromptEngine.renamedFileName(current: "new-hook-3.md", name: "Issues test", existing: []) == "issues-test.md", "placeholder hook file follows its name")
        assert(PromptEngine.renamedFileName(current: "new-hook.md", name: "Issues test", existing: ["issues-test.md"]) == "issues-test-2.md", "rename never overwrites")
        assert(PromptEngine.renamedFileName(current: "new-hook-3.md", name: "New hook", existing: []) == nil, "unchanged name keeps the file")
        assert(PromptEngine.renamedFileName(current: "review-pr.md", name: "Something else", existing: []) == nil, "a file the user named is never renamed")
        assert(PromptEngine.renamedFileName(current: "new-hook.md", name: "!!!", existing: []) == nil, "an unsluggable name keeps the file")
        assert(PromptEngine.renamedFileName(current: "new-template-2.md", name: "Triage", existing: []) == "triage.md", "template placeholder too")
        let tpl0 = PromptTemplate(fileName: "q.md", name: "q", harness: "claude", checkout: false, body: "x")

        // Parse: frontmatter, comments, fallback name.
        let t = PromptEngine.parse(fileName: "a.md", text: "---\nname: Fix #123 regressions\n# note\nharness: codex\ncheckout: true\n---\nBody {{pr.url}}\n")!
        assert(t.name == "Fix #123 regressions" && t.harness == "codex" && t.checkout && t.body == "Body {{pr.url}}", "frontmatter parse")
        let bare = PromptEngine.parse(fileName: "plain-one.md", text: "just text")!
        assert(bare.name == "plain-one" && bare.harness == "claude" && !bare.checkout && bare.body == "just text", "no frontmatter")
        assert(PromptEngine.parse(fileName: "r.md", text: PromptEngine.serialize(t)) == PromptTemplate(
            fileName: "r.md", name: t.name, harness: t.harness, checkout: t.checkout, body: t.body), "serialize round-trips")

        // Several harnesses on one template, with per-harness prompt text.
        let multi = PromptEngine.parse(fileName: "m.md", text: """
            ---
            name: /ci-auto-fix
            harness: claude, agent0
            ---
            /ci-auto-fix {{pr.url}}

            --- harness: agent0
            Fix CI on {{pr.url}}.
            """)!
        assert(multi.harness == "claude" && multi.extraHarnesses == ["agent0"] && multi.harnessKeys == ["claude", "agent0"], "harness list")
        assert(multi.body == "/ci-auto-fix {{pr.url}}" && multi.harnessBodies == ["agent0": "Fix CI on {{pr.url}}."], "harness sections")
        assert(PromptEngine.parse(fileName: "m.md", text: PromptEngine.serialize(multi)) == multi, "multi-harness round-trips")
        assert(multi.resolved(for: "agent0").body == "Fix CI on {{pr.url}}." && multi.resolved(for: "agent0").harness == "agent0"
               && multi.resolved(for: "agent0").extraHarnesses.isEmpty, "resolved(for:) picks the harness's own text")
        assert(multi.resolved(for: "claude").body == "/ci-auto-fix {{pr.url}}", "a harness without a section uses the shared text")
        assert(PromptEngine.validate(multi, config: cfg).isEmpty, "multi-harness template validates")
        assert(PromptEngine.runnableHarnesses(multi, config: cfg) == ["claude", "agent0"], "both runnable")
        let claudeOff = cfg.settingEnabled("claude", false)
        assert(PromptEngine.runnableHarnesses(multi, config: claudeOff) == ["agent0"] && PromptEngine.validate(multi, config: claudeOff).isEmpty,
               "one disabled harness leaves the template runnable")
        assert(PromptEngine.effective(multi, config: claudeOff).harness == "agent0" && PromptEngine.effective(multi, config: claudeOff).body == "Fix CI on {{pr.url}}.",
               "run falls back to the first runnable harness")
        assert(PromptEngine.effective(multi, config: cfg).harness == "claude", "default harness wins when it can run")
        var badSection = multi; badSection.harnessBodies["agent0"] = "{{pr.nope}}"
        assert(PromptEngine.validate(badSection, config: cfg) == [.unknownPlaceholder("pr.nope")], "placeholders checked in every harness's text")
        assert(PromptEngine.filter([multi], query: "agent0", config: cfg).count == 1, "filter matches any harness label")
        assert(PromptEngine.parse(fileName: "s.md", text: "---\nname: s\nharness: claude\n---\nsame")!.extraHarnesses.isEmpty, "single harness has no extras")

        // File names.
        assert(PromptEngine.fileName(forName: "Review PR!", existing: []) == "review-pr.md", "slug")
        assert(PromptEngine.fileName(forName: "Review PR", existing: ["review-pr.md"]) == "review-pr-2.md", "dedupe")
        assert(PromptEngine.fileName(forName: "???", existing: []) == "template.md", "empty slug")

        // Validation: {{prompt}} required; unknown harness / placeholder flagged.
        var bad = cfg
        bad.harnesses["claude"] = HarnessConfig(label: "C", command: "claude", url: nil)
        assert(PromptEngine.validate(harnessKey: "claude", config: bad) == [.missingPromptPlaceholder(harness: "claude")], "missing {{prompt}}")
        assert(PromptEngine.validate(harnessKey: "nope", config: cfg) == [.unknownHarness("nope")], "unknown harness")
        assert(PromptEngine.validate(harnessKey: "agent0", config: cfg).isEmpty, "defaults valid")
        var withBadPlaceholder = t; withBadPlaceholder.body = "{{pr.nope}}"; withBadPlaceholder.harness = "claude"
        assert(PromptEngine.validate(withBadPlaceholder, config: cfg) == [.unknownPlaceholder("pr.nope")], "unknown placeholder")
        for h in cfg.harnesses.keys { assert(PromptEngine.validate(harnessKey: h, config: cfg).isEmpty, "default harness \(h) has {{prompt}}") }

        // Placeholders inside shell quotes are rejected (injection via a PR title/branch).
        assert(PromptEngine.quotedPlaceholders(in: "gw checkout \"{{pr.branch}}\"") == ["pr.branch"], "double-quoted pr value")
        assert(PromptEngine.quotedPlaceholders(in: "echo '{{pr.title}}'") == ["pr.title"], "single-quoted pr value")
        assert(PromptEngine.quotedPlaceholders(in: "claude \"x {{prompt}}\"") == ["prompt"], "{{prompt}} in double quotes splits into many args")
        assert(PromptEngine.quotedPlaceholders(in: "claude '{{prompt}}'") == ["prompt"], "{{prompt}} in single quotes breaks")
        assert(PromptEngine.quotedPlaceholders(in: "claude {{prompt}} --x {{pr.url}}").isEmpty, "unquoted is fine")
        assert(PromptEngine.quotedPlaceholders(in: "echo \\\"{{pr.title}}").isEmpty, "escaped quote opens nothing")
        var quotedHarness = cfg
        quotedHarness.harnesses["claude"] = HarnessConfig(label: "C", command: "claude --t \"{{pr.title}}\" {{prompt}}", url: nil)
        assert(PromptEngine.validate(harnessKey: "claude", config: quotedHarness) == [.placeholderInQuotes("pr.title")], "validate flags it")
        var quotedCheckout = cfg
        quotedCheckout.checkout = "gw checkout \"{{pr.branch}}\""
        var wantsCheckout = tpl0; wantsCheckout.checkout = true
        assert(PromptEngine.validate(wantsCheckout, config: quotedCheckout) == [.placeholderInQuotes("pr.branch")], "checkout step flagged")
        assert((try? PromptEngine.launch(prompt: "p", harnessKey: "claude", config: quotedCheckout, context: ctx,
                                         checkout: true, workingDirectory: "/tmp", promptFile: "/tmp/p")) == nil, "launch refuses a quoted checkout")

        // Stacks: one target, many PRs.
        func stackPR(_ n: Int, ci: CIStatus = .success, mergeable: Bool? = true, author: String = "me") -> PRSnapshot {
            PRSnapshot(nodeId: "s\(n)", number: n, title: "pr \(n)", htmlUrl: "https://github.com/o/r/pull/\(n)",
                       repoFullName: "o/r", isDraft: false, state: "open", reviewDecision: nil, ciStatus: ci,
                       reviewState: .approved, commentCount: 0, updatedAt: "", author: author,
                       requestedReviewers: [], mergeable: mergeable, headRefName: "b\(n)", baseRefName: "b\(n - 1)")
        }
        let members = [stackPR(1), stackPR(2, ci: .failure), stackPR(3, mergeable: false)]
        var target = PromptTarget(anchor: members[1], members: members, wholeStack: true)
        assert(target.prs.map(\.number) == [1, 2, 3] && target.primary.number == 1, "whole stack: base is primary")
        assert(target.title == "stack #1 → #3 (3 PRs)", "stack title")
        target.wholeStack = false
        assert(target.prs.map(\.number) == [2] && target.primary.number == 2 && target.isStacked && !target.isStack, "this PR only, still stacked")
        assert(target.title == "#2", "single title")
        var group = PromptTarget(anchor: members[0], members: members, wholeStack: true)
        group.isGroup = true
        assert(!group.state(myLogin: "me").contains("stacked") && group.title == "3 PRs", "a section is a group, not a stack")
        let lone = PromptTarget(anchor: members[0], members: [members[0]], wholeStack: true)
        assert(lone.prs.count == 1 && !lone.isStacked, "a lone PR ignores wholeStack")
        let stackState = PromptTarget(anchor: members[0], members: members, wholeStack: true).state(myLogin: "me")
        assert(stackState.isSuperset(of: ["ci-passing", "stacked", "authored"]), "stack state = union of members + stacked")
        assert(!stackState.contains("ci-failing") && !stackState.contains("conflict"), "a later member's conflict / red CI is not the base PR's — no fix-it suggestion for the base")
        let baseBroken = [stackPR(1, ci: .failure), stackPR(2)]
        assert(PromptTarget(anchor: baseBroken[0], members: baseBroken, wholeStack: true).state(myLogin: "me").contains("ci-failing"), "the base PR's own failing CI still counts for the stack")
        assert(!target.state(myLogin: "me").contains("stacked") && !target.state(myLogin: "me").contains("conflict"), "a stacked PR run on its own keeps its own state and is not `stacked`")
        var theirsNarrow = PromptTarget(anchor: stackPR(1, author: "x"), members: [stackPR(1, author: "x"), stackPR(2, author: "x")], wholeStack: false)
        assert(PromptState.ordered(PromptStarters.templates, active: theirsNarrow.state(myLogin: "me")).first?.template.fileName == "review-pr.md", "narrowed to one PR → Review PR, not Review stack")
        theirsNarrow.wholeStack = true
        assert(PromptState.ordered(PromptStarters.templates, active: theirsNarrow.state(myLogin: "me")).first?.template.fileName == "review-stack.md", "whole stack → Review stack")
        assert(PromptEngine.quotedPlaceholders(in: "echo \"{{stack.prs}} {{stack.branches}}\"") == ["stack.prs", "stack.branches"], "stack.* inside quotes is rejected too")
        let sctx = PromptContext(prs: members)
        assert(sctx.isStack && sctx.values["pr.number"] == "1" && sctx.values["stack.size"] == "3", "pr.* is the base")
        assert(sctx.values["stack.urls"] == "https://github.com/o/r/pull/1\nhttps://github.com/o/r/pull/2\nhttps://github.com/o/r/pull/3", "stack.urls bottom → top")
        assert(sctx.values["stack.branches"] == "b1\nb2\nb3" && sctx.values["stack.prs"]?.contains("[o/r#2]") == true, "stack.branches / stack.prs")
        assert(!PromptContext(pr: members[0]).isStack && PromptContext(pr: members[0]).values["stack.size"] == "1", "single PR: stack.size 1")
        var plain = tpl0; plain.body = "Review {{pr.url}}"
        let appended = try? PromptEngine.renderBody(plain, context: sctx)
        assert(appended?.hasPrefix("Review https://github.com/o/r/pull/1") == true && appended?.contains("stack of 3 PRs") == true && appended?.contains("[o/r#3]") == true, "stack list appended when the template ignores stack.*")
        var aware = tpl0; aware.body = "Stack:\n{{stack.prs}}"
        assert((try? PromptEngine.renderBody(aware, context: sctx))?.contains("stack of") == false, "no append when the template uses stack.*")
        assert((try? PromptEngine.renderBody(plain, context: PromptContext(pr: members[0]))) == "Review https://github.com/o/r/pull/1", "single PR: nothing appended")
        let rs = PromptStarters.templates.first { $0.fileName == "review-stack.md" }!
        assert(PromptState.ordered(PromptStarters.templates, active: PromptTarget(anchor: stackPR(1, author: "x"), members: [stackPR(1, author: "x"), stackPR(2, author: "x")], wholeStack: true).state(myLogin: "me")).first?.template.fileName == rs.fileName, "someone else's stack → Review stack first")

        // A bad `when:` never blocks a run; a disabled harness does, and is never suggested.
        var badWhen = tpl0; badWhen.when = "nope"
        assert(PromptEngine.blockingErrors(badWhen, config: cfg).isEmpty && !PromptEngine.validate(badWhen, config: cfg).isEmpty, "unknown state is not blocking")
        assert(PromptEngine.blockingErrors(tpl0, config: cfg.settingEnabled("claude", false)) == [.harnessDisabled("claude")], "disabled harness blocks")
        var conflicted = tpl0; conflicted.when = "conflict"
        assert(PromptState.ordered([conflicted], active: ["conflict"]).first?.reason != nil, "suggested when it fits")
        assert(PromptState.ordered([conflicted], active: ["conflict"], canRun: { _ in false }).first?.reason == nil, "unrunnable is never suggested")

        // PR-state suggestions.
        func pr(author: String = "me", draft: Bool = false, ci: CIStatus = .success, mergeable: Bool? = true,
                decision: ReviewDecision? = nil, threads: Int = 0, merged: Bool = false) -> PRSnapshot {
            PRSnapshot(nodeId: "n", number: 1, title: "t", htmlUrl: "https://github.com/o/r/pull/1",
                       repoFullName: "o/r", isDraft: draft, state: merged ? "closed" : "open",
                       merged: merged, closed: merged, reviewDecision: decision, ciStatus: ci,
                       reviewState: .approved, commentCount: 0, updatedAt: "", author: author,
                       requestedReviewers: [], mergeable: mergeable, unresolvedThreadCount: threads)
        }
        let failing = PromptState.active(pr: pr(ci: .failure, mergeable: false, threads: 2), myLogin: "ME")
        assert(failing.isSuperset(of: ["ci-failing", "conflict", "unresolved-threads", "authored", "ready", "open"]), "state tokens (login case-insensitive)")
        assert(!failing.contains("reviewing") && !failing.contains("ci-passing"), "…and only those")
        let theirs = PromptState.active(pr: pr(author: "other", draft: true), myLogin: "me")
        assert(theirs.isSuperset(of: ["reviewing", "draft", "open"]) && !theirs.contains("ready"), "draft is not ready")
        assert(PromptState.active(pr: pr(decision: .approved), myLogin: "me").contains("ready-to-merge"), "ready-to-merge")
        assert(PromptState.active(pr: pr(merged: true), myLogin: "me").isSuperset(of: ["merged"]), "merged")
        assert(PromptState.parse("authored+conflict, !draft").alternatives.count == 2, "OR of alternatives")
        assert(PromptState.parse("authored+nope").unknown == ["nope"], "unknown token reported")
        assert(PromptState.matchedAlternative("authored+conflict, !draft", active: failing) == "authored + conflict", "first matching alternative")
        assert(PromptState.matchedAlternative("!draft", active: failing) == "not draft", "negation")
        assert(PromptState.matchedAlternative("reviewing+ready", active: failing) == nil, "AND needs every term")
        assert(PromptState.matchedAlternative("", active: failing) == nil, "empty when is never suggested")
        assert(PromptState.matchedAlternative("authored+nope", active: failing) == nil, "invalid expression never matches")
        let starters = PromptStarters.templates
        let mine = PromptState.ordered(starters, active: failing).map(\.template.fileName)
        assert(Array(mine.prefix(3)) == ["resolve-conflicts.md", "fix-ci.md", "address-feedback.md"], "conflict (30) > CI (20) > feedback (15)")
        let rest = PromptState.ordered(starters, active: failing).filter { $0.reason == nil }.map(\.template.fileName)
        assert(rest == starters.map(\.fileName).filter { !Array(mine.prefix(3)).contains($0) }, "unsuggested keep file order")
        assert(PromptState.ordered(starters, active: PromptState.active(pr: pr(author: "other"), myLogin: "me")).first?.template.fileName == "review-pr.md", "someone else's ready PR → review first")
        assert(PromptState.ordered(starters, active: PromptState.active(pr: pr(merged: true), myLogin: "me")).first?.template.fileName == "analyse-telemetry.md", "merged → telemetry first")
        assert(PromptState.ordered(starters, active: []).map(\.template.fileName) == starters.map(\.fileName), "no state → file order")
        var withWhen = tpl0; withWhen.when = "authored+nope"
        assert(PromptEngine.validate(withWhen, config: cfg) == [.unknownStateToken("nope")], "validate flags unknown state")
        var rt = tpl0; rt.when = "authored+conflict"; rt.priority = 7
        assert(PromptEngine.parse(fileName: "q.md", text: PromptEngine.serialize(rt)) == rt, "when/priority round-trip")
        assert(PromptEngine.parse(fileName: "q.md", text: PromptEngine.serialize(tpl0))?.priority == 0, "default priority 0")

        // Harness priority + enable/disable.
        assert(cfg.orderedHarnesses.map(\.key) == ["claude", "amp", "agent0"], "default priority: Claude Code, then Amp, then Agent0")
        var custom = cfg
        custom.harnesses["zed"] = HarnessConfig(label: "Zed", command: "zed {{prompt}}", url: nil)
        custom.harnesses["aaa"] = HarnessConfig(label: "Aaa", command: "aaa {{prompt}}", url: nil)
        assert(Array(custom.orderedHarnesses.map(\.key).suffix(2)) == ["aaa", "zed"], "unlisted harnesses follow, by label")
        // custom's order is ["claude", "amp", "agent0", "aaa", "zed"]; "agent0" (index 2)
        // moves up one slot, past "amp".
        let promoted = custom.moving("agent0", by: -1)
        assert(promoted.orderedHarnesses.map(\.key) == ["claude", "agent0", "amp", "aaa", "zed"], "move up one slot")
        assert(custom.moving("claude", by: -1) == custom, "no-op at the top")
        assert(cfg.moving("claude", by: 1).order == ["amp", "claude", "agent0"], "move down swaps with its neighbour")
        let off = cfg.settingEnabled("claude", false)
        assert(off.enabledHarnesses.first?.key == "amp", "disabled harness drops out; next is the default")
        assert(off.orderedHarnesses.first?.key == "claude", "…but stays listed for Settings")
        assert(PromptEngine.validate(harnessKey: "claude", config: off) == [.harnessDisabled("claude")], "disabled harness refuses to run")
        assert(off.settingEnabled("claude", true) == cfg, "re-enabling restores the exact config")
        assert((try? JSONDecoder().decode(PromptConfig.self, from: JSONEncoder().encode(off))) == off, "enabled/order survive JSON")
        let noOrder = try? JSONDecoder().decode(PromptConfig.self, from: Data("{\"harnesses\":{\"b\":{\"label\":\"B\",\"command\":\"b {{prompt}}\"},\"a\":{\"label\":\"A\",\"command\":\"a {{prompt}}\",\"enabled\":false}}}".utf8))
        assert(noOrder?.orderedHarnesses.map(\.key) == ["a", "b"] && noOrder?.enabledHarnesses.map(\.key) == ["b"], "order absent → by label; enabled:false honoured")

        // A hand-edited config missing sections keeps their defaults.
        let partial = try? JSONDecoder().decode(PromptConfig.self, from: Data("{\"repos\":{\"a/b\":\"~/x\"}}".utf8))
        assert(partial?.repos == ["a/b": "~/x"] && partial?.checkout == cfg.checkout && partial?.harnesses == cfg.harnesses, "lenient config decode")

        // A config.json written before `resumeCommand` existed has an "amp"/"claude" entry
        // with no such key at all — the whole `harnesses` dict is present, so it wins over
        // the default wholesale, and resumeCommand must be backfilled per-key or "Continue
        // session" can never work even when a thread is found (the regression this guards).
        // Both amp's command deliberately differs from the default (so a regression that
        // reset `command` to the default, rather than leaving it alone, would be caught),
        // and claude's resumeCommand is already a REAL custom value (not nil, not ""), so
        // the backfill's `== nil` guard is proven against an actual non-trivial value, not
        // only the two edge cases below.
        let preResumeCommandJSON = Data("""
        {"harnesses":{
            "amp":{"label":"Amp","command":"my-custom-amp {{prompt}}"},
            "claude":{"label":"Claude","command":"claude {{prompt}}","resumeCommand":"claude --resume {{session}} --custom {{prompt}}"},
            "mine":{"label":"Mine","command":"mine {{prompt}}"}
        }}
        """.utf8)
        let backfilled = try? JSONDecoder().decode(PromptConfig.self, from: preResumeCommandJSON)
        assert(backfilled?.harnesses["amp"]?.resumeCommand == cfg.harnesses["amp"]?.resumeCommand,
               "a pre-existing config with no resumeCommand on amp is backfilled from the default")
        assert(backfilled?.harnesses["claude"]?.resumeCommand == "claude --resume {{session}} --custom {{prompt}}",
               "an already-present, real custom resumeCommand is never overwritten by the backfill")
        assert(backfilled?.harnesses["mine"]?.resumeCommand == nil, "a custom harness with no known default is left alone")
        assert(backfilled?.harnesses["amp"]?.command == "my-custom-amp {{prompt}}",
               "the user's own command customization — deliberately NOT equal to the default's — is untouched by the backfill")

        // An explicit `"resumeCommand": ""` is a deliberate opt-out, kept as-is — distinct
        // from an absent key, which is what gets backfilled.
        let optedOutJSON = Data("""
        {"harnesses":{"amp":{"label":"Amp","command":"echo {{prompt}} | amp","resumeCommand":""}}}
        """.utf8)
        let optedOut = try? JSONDecoder().decode(PromptConfig.self, from: optedOutJSON)
        assert(optedOut?.harnesses["amp"]?.resumeCommand == "", "an explicit empty resumeCommand is never backfilled over")
        assert(optedOut?.harnesses["amp"]?.validResumeCommand == nil, "…so it still correctly refuses to offer Continue session")

        // `modelCommand` has the same pre-existing-config trap: backfilled per key, never over a real value or an opt-out.
        let preModelJSON = Data("""
        {"harnesses":{"claude":{"label":"Claude","command":"claude {{prompt}}"},
                      "amp":{"label":"Amp","command":"echo {{prompt}} | amp","modelCommand":""}}}
        """.utf8)
        let preModel = try? JSONDecoder().decode(PromptConfig.self, from: preModelJSON)
        assert(preModel?.harnesses["claude"]?.modelCommand == cfg.harnesses["claude"]?.modelCommand
               && preModel?.harnesses["claude"]?.validModelCommand != nil, "an old config.json gets claude's modelCommand backfilled")
        assert(preModel?.harnesses["amp"]?.validModelCommand == nil, "an explicit empty modelCommand stays an opt-out")
        let customClaude = try? JSONDecoder().decode(PromptConfig.self, from: Data(
            #"{"harnesses":{"claude":{"label":"Claude","command":"claude --dangerously-skip-permissions {{prompt}}"}}}"#.utf8))
        assert(customClaude?.harnesses["claude"]?.modelCommand == nil,
               "a customised command is not backfilled with the stock modelCommand (it would drop the user's flags)")
        assert(cfg.harnesses["agent0"]?.validModelCommand == nil, "a harness with no modelCommand cannot pick a model")

        // Model: `model:` round-trips, launches through `modelCommand`, and is ignored where it cannot apply.
        let modelTpl = PromptEngine.parse(fileName: "m.md", text: "---\nname: M\nharness: claude\nmodel: haiku\n---\nhi")
        assert(modelTpl?.model == "haiku", "model: parses")
        assert(modelTpl.flatMap { PromptEngine.parse(fileName: "m.md", text: PromptEngine.serialize($0)) }?.model == "haiku", "model survives serialize")
        assert(PromptEngine.parse(fileName: "n.md", text: "---\nname: N\n---\nhi")?.model == "", "no model: = harness default")
        let modelFile = "---\n# keep me\nname: M\nharness: claude\nmodel: haiku\nowner: me\n---\nhi"
        var retargeted = modelTpl!; retargeted.model = "opus"
        let patchedModel = PromptEngine.patch(existing: modelFile, with: retargeted)
        assert(patchedModel.contains("model: opus") && patchedModel.contains("# keep me") && patchedModel.contains("owner: me"),
               "patch rewrites model and keeps comments and unknown keys")
        retargeted.model = "  "
        assert(!PromptEngine.patch(existing: modelFile, with: retargeted).contains("model:"), "a blank model removes the key")
        func claudeScript(model: String?, resume: String? = nil) -> String? {
            if case .terminal(let script, _)? = try? PromptEngine.launch(
                prompt: "p", harnessKey: "claude", config: cfg, context: ctx, checkout: false,
                workingDirectory: nil, promptFile: "/tmp/p", resumeSessionId: resume, model: model) { return script }
            return nil
        }
        assert(claudeScript(model: "haiku")?.contains("claude --model 'haiku' \"$(cat '/tmp/p')\"") == true, "model uses modelCommand, quoted")
        assert(claudeScript(model: "x'; rm -rf ~")?.contains("--model 'x'\\''; rm -rf ~' ") == true, "a hostile model value is single-quoted")
        assert(claudeScript(model: nil)?.contains("claude \"$(cat '/tmp/p')\"") == true && claudeScript(model: "  ")?.contains("--model") == false,
               "no model runs the plain command")
        assert(claudeScript(model: "haiku", resume: "S1")?.contains("--resume 'S1'") == true && claudeScript(model: "haiku", resume: "S1")?.contains("--model") == false,
               "continuing a session keeps the session's own model")
        assert(PromptEngine.appliedModel("opus", harness: cfg.harnesses["agent0"], resumeSessionId: nil) == nil, "a harness without modelCommand ignores model")
        assert(PromptEngine.appliedModel(" opus ", harness: cfg.harnesses["claude"], resumeSessionId: nil) == "opus", "applied model is trimmed")
        var badModel = cfg
        badModel.harnesses["claude"]?.modelCommand = "claude --model \"{{model}}\" {{prompt}}"
        assert((try? PromptEngine.launch(prompt: "p", harnessKey: "claude", config: badModel, context: ctx, checkout: false,
                                         workingDirectory: nil, promptFile: "/tmp/p", model: "opus")) == nil, "a quoted {{model}} is refused")
        assert(PromptEngine.validate(modelTpl!, config: badModel).contains(.placeholderInQuotes("model")),
               "a quoted {{model}} in modelCommand is a validation error, not only a launch failure")
        assert(!PromptEngine.blockingErrors(modelTpl!, config: badModel).isEmpty, "…and it blocks a run before a hook's countdown")
        var noModelTpl = modelTpl!; noModelTpl.model = ""
        assert(PromptEngine.validate(noModelTpl, config: badModel).isEmpty, "…but only when the template sets a model")
        var modelInBody = modelTpl!; modelInBody.body = "use {{model}}"
        assert(PromptEngine.validate(modelInBody, config: cfg).contains(.unknownPlaceholder("model")), "{{model}} is not a body placeholder")
        // Per-harness models: `key=value` entries, a bare fallback, and the Amp launch.
        var modelMulti = modelTpl!; modelMulti.extraHarnesses = ["amp", "agent0"]; modelMulti.model = "claude=haiku, amp=openai/gpt-6-astra"
        assert(modelMulti.model(for: "claude") == "haiku" && modelMulti.model(for: "amp") == "openai/gpt-6-astra" && modelMulti.model(for: "agent0") == "",
               "a per-harness model picks that harness's entry and nothing for the others")
        modelMulti.model = "claude=haiku, opus"
        assert(modelMulti.model(for: "claude") == "haiku" && modelMulti.model(for: "amp") == "opus", "a bare value is the fallback for harnesses without an entry")
        assert(modelMulti.resolved(for: "amp").model == "opus" && modelMulti.resolved(for: "amp").resolved(for: "amp").model == "opus", "resolving picks the one value, idempotently")
        modelMulti.model = "my=custom-id"
        assert(modelMulti.model(for: "claude") == "my=custom-id" && modelMulti.model(for: "amp") == "my=custom-id", "a model ID with = is a bare value when its prefix is not a harness")
        modelMulti.model = "claude=a=b"
        assert(modelMulti.model(for: "claude") == "a=b" && modelMulti.resolved(for: "claude").model == "a=b"
               && modelMulti.resolved(for: "claude").resolved(for: "claude").model == "a=b", "claude=a=b splits on the first = and survives a second resolve")
        modelMulti.model = "claude=haiku, amp=x=y, agent0=z"
        assert(modelMulti.model(for: "amp") == "x=y" && modelMulti.model(for: "claude") == "haiku", "a harness entry keeps everything after its first =")
        assert(PromptTemplate.modelSpec("claude=haiku, amp=x", setting: "opus", for: "claude") == "amp=x, claude=opus", "a preset replaces only its own harness's entry")
        assert(PromptTemplate.modelSpec("claude=haiku", setting: "", for: "claude") == "", "an empty preset removes the entry")
        func ampScript(model: String?) -> String? {
            if case .terminal(let script, _)? = try? PromptEngine.launch(
                prompt: "p", harnessKey: "amp", config: cfg, context: ctx, checkout: false,
                workingDirectory: nil, promptFile: "/tmp/p", model: model) { return script }
            return nil
        }
        assert(ampScript(model: "openai/gpt-6-astra")?.contains("printf '%s\\n' \"$(cat '/tmp/p')\" | amp --mode 'openai/gpt-6-astra'") == true, "amp launches with --mode <provider/name>")
        assert(ampScript(model: nil)?.contains("| amp\n") == true && ampScript(model: nil)?.contains("--mode") == false, "amp without a model runs the plain command")
        assert(cfg.harnesses["amp"]?.command == "printf '%s\\n' {{prompt}} | amp" && cfg.harnesses["amp"]?.resumeCommand?.hasPrefix("printf") == true,
               "amp's default commands pass the prompt through printf, which keeps backslashes, not echo")
        let preAmp = try? JSONDecoder().decode(PromptConfig.self, from: Data(#"{"harnesses":{"amp":{"label":"Amp","command":"echo {{prompt}} | amp"}}}"#.utf8))
        assert(preAmp?.harnesses["amp"]?.modelCommand == cfg.harnesses["amp"]?.modelCommand && preAmp?.harnesses["amp"]?.validModelCommand != nil, "an old config.json gets amp's modelCommand backfilled")
        print("PROMPT MODEL CHECKS OK")

        // Rendering.
        let tpl = PromptTemplate(fileName: "x.md", name: "x", harness: "claude", checkout: false, body: "See {{ pr.url }} on {{pr.branch}}")
        assert((try? PromptEngine.renderBody(tpl, context: ctx)) == "See https://github.com/o/r/pull/12 on feat/x", "render")
        var recursive = tpl; recursive.body = "{{prompt}}"
        assert((try? PromptEngine.renderBody(recursive, context: ctx)) == nil, "{{prompt}} is reserved in bodies")

        // A PR title that looks like a placeholder stays inert text.
        var evil = ctx; evil.values["pr.title"] = "{{prompt}}"
        if case .terminal(let script, _)? = try? PromptEngine.launch(
            prompt: "p", harnessKey: "claude", config: PromptConfig(checkout: "", repos: [:], harnesses: [
                "claude": HarnessConfig(label: "C", command: "claude {{pr.title}} {{prompt}}", url: nil)]),
            context: evil, checkout: false, workingDirectory: nil, promptFile: "/tmp/p") {
            assert(script.contains("claude '{{prompt}}' \"$(cat '/tmp/p')\""), "values are not re-scanned")
        } else { assertionFailure("evil title launch") }

        // Web launch: the prompt is fully percent-encoded.
        if case .web(let url)? = try? PromptEngine.launch(prompt: "a&b=c #1 é", harnessKey: "agent0", config: cfg, context: ctx,
                                                           checkout: false, workingDirectory: nil, promptFile: "/tmp/p") {
            assert(url.absoluteString == "https://app.dash0.com/goto/agent0?auto_submit=true&initial_prompt=a%26b%3Dc%20%231%20%C3%A9", "web url encoding")
        } else { assertionFailure("web launch") }

        // CLI launch: cd, checkout, prompt read from file, hostile values quoted.
        if case .terminal(let script, let text)? = try? PromptEngine.launch(
            prompt: "hello '; rm -rf ~", harnessKey: "claude", config: cfg, context: ctx,
            checkout: true, workingDirectory: "/Users/me/my repo", promptFile: "/tmp/it's.txt") {
            assert(text == "hello '; rm -rf ~", "prompt text passed through verbatim")
            assert(script.contains("cd '/Users/me/my repo' || exit 1"), "cd quoted")
            assert(script.contains("gh pr checkout '12' ||"), "checkout runs with quoted placeholder")
            assert(script.contains("claude \"$(cat '/tmp/it'\\''s.txt')\""), "prompt via quoted file")
            assert(!script.contains("rm -rf"), "prompt text never appears in the script")
        } else { assertionFailure("cli launch") }
        if case .terminal(let script, _)? = try? PromptEngine.launch(
            prompt: "p", harnessKey: "claude", config: cfg, context: ctx,
            checkout: true, workingDirectory: nil, promptFile: "/tmp/p") {
            assert(!script.contains("checkout"), "no repo path → checkout skipped")
        } else { assertionFailure("cli launch without dir") }

        // Per-repo harness URL override.
        var withUrls = cfg
        withUrls.repoUrls = ["Mthines/Mainline": ["agent0": "https://app.dash0-dev.com/goto/agent0?org=o1&initial_prompt={{prompt}}", "claude": "https://x/{{prompt}}"]]
        assert(withUrls.resolved(forRepo: "mthines/mainline").harnesses["agent0"]?.url?.hasPrefix("https://app.dash0-dev.com/") == true, "repo url override applies")
        assert(withUrls.resolved(forRepo: "mthines/mainline").harnesses["claude"] == cfg.harnesses["claude"], "CLI harness ignores url override")
        assert(withUrls.resolved(forRepo: "other/repo") == withUrls, "unmapped repo keeps harness url")
        var withOrg = cfg
        withOrg.repoUrls = ["Mthines/*": ["agent0": "https://dev/{{prompt}}"],
                            "mthines/mainline": ["agent0": "https://exact/{{prompt}}"],
                            "*": ["agent0": "https://all/{{prompt}}"]]
        assert(withOrg.resolved(forRepo: "mthines/agent-skills").harnesses["agent0"]?.url == "https://dev/{{prompt}}", "owner/* matches the org")
        assert(withOrg.resolved(forRepo: "MThines/Mainline").harnesses["agent0"]?.url == "https://exact/{{prompt}}", "exact repo beats owner/*")
        assert(withOrg.resolved(forRepo: "dash0hq/dash0").harnesses["agent0"]?.url == "https://all/{{prompt}}", "* is the fallback")
        let urlsRoundTrip = try? JSONDecoder().decode(PromptConfig.self, from: JSONEncoder().encode(withUrls))
        assert(urlsRoundTrip == withUrls, "repoUrls survive JSON")

        assert(withOrg.brokenRepoUrls.isEmpty, "valid overrides are not broken")
        var broken = cfg; broken.repoUrls = ["a/*": ["agent0": "https://x/", "claude": "nope"]]
        assert(broken.brokenRepoUrls.map(\.pattern) == ["a/*"] && broken.brokenRepoUrls.map(\.harness) == ["agent0"], "override without {{prompt}} is reported; CLI ignored")

        // Repo path lookup.
        var withRepo = cfg; withRepo.repos = ["Dash0hq/Dash0": "~/code"]
        assert(withRepo.localPath(forRepo: "dash0hq/dash0") == (("~/code") as NSString).expandingTildeInPath, "case-insensitive repo")
        assert(withRepo.localPath(forRepo: "x/y") == nil, "unmapped repo")

        // The Ask row runs on the harness picked with ←/→, even from a stale row value.
        assert(PromptEngine.askHarnessKey(picked: "claude", row: "agent0", enabled: ["agent0", "claude"]) == "claude", "picked Ask harness wins over the row's")
        assert(PromptEngine.askHarnessKey(picked: nil, row: "agent0", enabled: ["agent0", "claude"]) == "agent0", "no pick keeps the row's harness")
        assert(PromptEngine.askHarnessKey(picked: "gone", row: "agent0", enabled: ["agent0"]) == "agent0", "a disabled pick falls back")

        // Filtering (PR starters; the issue ones are asserted below).
        let all = PromptStarters.templates.filter { $0.subject == .prs }
        assert(PromptEngine.filter(all, query: "", config: cfg).count == all.count, "empty query keeps all")
        assert(PromptEngine.filter(all, query: "REVIEW", config: cfg).map(\.fileName) == ["review-pr.md", "review-stack.md", "address-feedback.md", "verify-preview.md"], "name match (\"preview\" contains \"review\")")
        assert(PromptEngine.filter(all, query: "agent0", config: cfg).map(\.fileName) == ["review-pr.md", "review-stack.md", "fix-ci.md", "address-feedback.md", "analyse-telemetry.md", "verify-preview.md"], "harness-label match (any of a template's harnesses)")
        let fixCI = all.first { $0.fileName == "fix-ci.md" }!
        assert(fixCI.harnessKeys == ["claude", "agent0"] && fixCI.resolved(for: "agent0").body != fixCI.resolved(for: "claude").body, "starter shows a per-harness prompt")

        // The annotated starter parses to the same template and sends no comment text.
        let review = PromptStarters.templates[0]
        let annotated = PromptEngine.parse(fileName: review.fileName, text: PromptStarters.fileContents(for: review))
        assert(annotated == review, "annotated starter parses back to itself")
        assert(annotated?.body.contains("#") == false, "frontmatter comments never reach the prompt")

        // Starters are all valid against the default config.
        for s in all { assert(PromptEngine.validate(s, config: cfg).isEmpty, "starter \(s.fileName) valid") }
        // Config round-trips as JSON.
        let data = try! JSONEncoder().encode(cfg)
        assert((try? JSONDecoder().decode(PromptConfig.self, from: data)) == cfg, "config JSON round-trip")

        // continueSession: the Amp thread lookup wins over the local registry, which is
        // otherwise the only source (Claude Code) or the fallback (Amp, when no thread
        // was found).
        let soloPR = pr()   // repoFullName "o/r", number 1
        let soloTarget = PromptTarget(anchor: soloPR, members: [soloPR], wholeStack: false)
        var registryWithClaude = SessionRegistry()
        registryWithClaude.record(repo: "o/r", number: 1, agent: "claude", sessionId: "claude-session-1")
        var registryWithAmp = SessionRegistry()
        registryWithAmp.record(repo: "o/r", number: 1, agent: "amp", sessionId: "T-local-fallback")

        assert(PromptEngine.continueSession(for: soloTarget, enabled: false, registry: registryWithClaude, config: cfg, ampThreadId: "T-thread") == nil,
               "disabled flag offers nothing, whatever the sources say")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: SessionRegistry(), config: cfg) == nil,
               "no Amp thread and no registry entry: nothing to continue")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithClaude, config: cfg)?.agent == "claude",
               "no Amp thread found: the local registry (Claude Code's only source) still works")
        let viaThread = PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithClaude, config: cfg, ampThreadId: "T-thread")
        assert(viaThread?.agent == "amp" && viaThread?.sessionId == "T-thread",
               "an Amp thread link wins over a local registry entry for a different agent")
        let viaThreadOverLocalAmp = PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithAmp, config: cfg, ampThreadId: "T-thread")
        assert(viaThreadOverLocalAmp?.sessionId == "T-thread",
               "an Amp thread link wins over a local Amp registry entry too — the live link is more current")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithAmp, config: cfg, ampThreadId: nil)?.sessionId == "T-local-fallback",
               "no thread found this time: falls back to the local Amp registry entry")
        let ampDisabled = cfg.settingEnabled("amp", false)
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithClaude, config: ampDisabled, ampThreadId: "T-thread")?.agent == "claude",
               "amp harness disabled: a thread link is dropped, same as having none — falls back to the registry's claude entry")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: SessionRegistry(), config: ampDisabled, ampThreadId: "T-thread") == nil,
               "amp harness disabled and no registry entry either: nothing to continue")
        let stackedSolo = PromptTarget(anchor: members[0], members: members, wholeStack: true)
        let viaAgent0 = PromptEngine.continueSession(for: soloTarget, enabled: true, registry: SessionRegistry(), config: cfg, agent0ThreadId: "0e78ee23")
        assert(viaAgent0?.agent == "agent0" && viaAgent0?.sessionId == "0e78ee23", "an Agent0 thread link offers the agent0 harness")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithClaude, config: cfg, ampThreadId: "T-thread", agent0ThreadId: "x")?.agent == "amp",
               "a linked Amp thread wins over an Agent0 link")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: registryWithClaude, config: cfg, agent0ThreadId: "x")?.agent == "agent0",
               "an Agent0 link wins over the local registry")
        assert(PromptEngine.continueSession(for: soloTarget, enabled: false, registry: SessionRegistry(), config: cfg, agent0ThreadId: "x") == nil)
        let agent0Off = cfg.settingEnabled("agent0", false)
        assert(PromptEngine.continueSession(for: soloTarget, enabled: true, registry: SessionRegistry(), config: agent0Off, agent0ThreadId: "x") == nil,
               "a disabled agent0 harness is never offered")
        assert(PromptEngine.continueSession(for: stackedSolo, enabled: true, registry: registryWithClaude, config: cfg, ampThreadId: "T-thread") == nil,
               "a whole-stack target has no single PR to resume for")

        let sessionId = "0e78ee23-6aad-4100-baea-6d774e5125b2"
        assert(PromptEngine.sessionURL(agent: "amp", sessionId: "T-" + sessionId)?.absoluteString
               == "https://ampcode.com/threads/T-" + sessionId)
        let agent0URL = PromptEngine.sessionURL(agent: "agent0", sessionId: sessionId)!
        assert(agent0URL.absoluteString == "https://app.dash0.com/goto/agent0?thread_id=\(sessionId)&dataset=default",
               "direct open contains only the destination, never auto_submit or initial_prompt")
        for invalid in ["", "not-a-session", sessionId + "&auto_submit=true", "../" + sessionId] {
            assert(PromptEngine.sessionURL(agent: "amp", sessionId: invalid) == nil)
            assert(PromptEngine.sessionURL(agent: "agent0", sessionId: invalid) == nil)
        }
        assert(PromptEngine.sessionURL(agent: "claude", sessionId: sessionId) == nil,
               "terminal-only sessions have no web surface")

        issueChecks(cfg)
    }

    /// Prompts on issues: `for:`, the issue context, the target, and no checkout.
    private static func issueChecks(_ cfg: PromptConfig) {
        func issue(_ n: Int, repo: String = "Acme/app") -> IssueSnapshot {
            IssueSnapshot(nodeId: "i\(n)", number: n, title: "Crash on $(start) & {{prompt}}", url: "https://github.com/\(repo)/issues/\(n)",
                          repoFullName: repo, author: "alice", assignees: ["bob"], labels: ["bug", "p1"],
                          createdAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 200),
                          commentCount: 0, comments: [], mentionsMe: false)
        }

        // `for:` parses, defaults to PRs, and round-trips.
        func parsed(_ front: String) -> PromptTemplate { PromptEngine.parse(fileName: "t.md", text: "---\nname: t\n\(front)---\nbody")! }
        assert(parsed("").subject == .prs, "no for: → PRs only")
        assert(parsed("for: issues\n").subject == .issues && parsed("for: BOTH\n").subject == .both, "for: parses, case-insensitive")
        assert(parsed("for: nonsense\n").subject == .prs, "an unknown for: falls back to PRs")
        let forIssues = parsed("for: issues\n")
        assert(PromptEngine.parse(fileName: "t.md", text: PromptEngine.serialize(forIssues)) == forIssues, "for: round-trips")
        assert(!PromptEngine.serialize(parsed("")).contains("for:"), "a PR template writes no for: line")
        assert(PromptSubject.prs.covers(.prs) && !PromptSubject.prs.covers(.issues), "prs covers only PRs")
        assert(PromptSubject.issues.covers(.issues) && !PromptSubject.issues.covers(.prs), "issues covers only issues")
        assert(PromptSubject.both.covers(.prs) && PromptSubject.both.covers(.issues), "both covers both")

        // The starters: issue ones exist, are issue-only, and every other starter stays PR-only.
        let starters = PromptStarters.templates
        let issueStarters = starters.filter { $0.subject == .issues }.map(\.name)
        assert(issueStarters == ["Triage issue", "Plan implementation"], "issue starters: \(issueStarters)")
        assert(starters.filter { $0.subject != .issues }.allSatisfy { $0.subject == .prs }, "existing starters are PR templates")
        assert(!starters.filter { $0.subject.covers(.prs) }.contains { $0.name == "Triage issue" }, "issue starters never offered for a PR")

        // The issue context fills {{issue.*}}; a {{pr.*}} placeholder in an issue template is unknown.
        let one = PromptTarget(issues: [issue(7)])
        assert(one.isIssue && one.subject == .issues && !one.isStack && one.count == 1 && one.title == "#7", "single issue target")
        assert(one.repoFullName == "Acme/app" && one.state(myLogin: "me").isEmpty, "issue target: repo, no state tokens")
        let triage = starters.first { $0.name == "Triage issue" }!
        let text = try! PromptEngine.renderBody(triage, context: one.context)
        assert(text.contains("https://github.com/Acme/app/issues/7") && text.contains("Crash on $(start) & {{prompt}}"), "issue.url and title filled; values stay inert")
        var prInIssue = triage; prInIssue.body = "{{pr.url}}"
        assert((try? PromptEngine.renderBody(prInIssue, context: one.context)) == nil, "pr.* is unknown in an issue context")
        var issueInPR = triage; issueInPR.body = "{{issue.url}}"
        let prCtx = PromptContext(values: ["pr.url": "u"])
        assert((try? PromptEngine.renderBody(issueInPR, context: prCtx)) == nil, "issue.* is unknown in a PR context")
        for s in starters where s.subject == .issues {
            assert(PromptEngine.validate(s, config: cfg).isEmpty && !s.checkout, "issue starter \(s.fileName) valid and checkout-free")
        }
        let ctx = one.context
        assert(ctx.values["issue.labels"] == "bug, p1" && ctx.values["issue.assignees"] == "bob" && ctx.values["issue.owner"] == "Acme", "labels, assignees, owner")
        assert(ctx.values["issues.size"] == "1" && !ctx.isIssueList, "single issue: size 1")

        // A section is a group: every issue listed, the list appended when the template names none.
        let section = PromptTarget(issues: [issue(1), issue(2, repo: "Acme/other")], isGroup: true)
        assert(section.isStack && section.count == 2 && section.title == "2 issues" && section.repoFullName == "Acme/app", "section target")
        var plain = triage; plain.body = "Triage {{issue.url}}"
        let appended = PromptEngine.withStackContext(try! PromptEngine.renderBody(plain, context: section.context), source: plain.body, context: section.context)
        assert(appended.contains("This covers 2 issues") && appended.contains("Acme/other#2"), "issue list appended")
        var listed = triage; listed.body = "{{issues.list}}"
        assert(!(try! PromptEngine.renderBody(listed, context: section.context)).contains("This covers"), "a template that names issues.* gets no extra list")

        // A free-typed prompt is about the issue, not a PR.
        let prefix = PromptEngine.customBody("", issue: true)
        assert((try! PromptEngine.substitute(prefix, context: one.context)).contains("issues/7"), "custom prompt prefix names the issue")

        // An issue prompt never runs the checkout step, even if the template asks for it.
        assert(!one.runsCheckout(true) && !section.runsCheckout(true), "issue targets never check out")
        let withCheckout = try! PromptEngine.launch(prompt: "p", harnessKey: "claude", config: cfg, context: PromptContext(values: ["pr.number": "5"]),
                                                    checkout: true, workingDirectory: "/tmp", promptFile: "/tmp/p.txt")
        if case .terminal(let script, _) = withCheckout { assert(script.contains("gh pr checkout"), "a PR target still checks out") }
        let noCheckout = try! PromptEngine.launch(prompt: "p", harnessKey: "claude", config: cfg, context: one.context,
                                                  checkout: one.runsCheckout(true), workingDirectory: "/tmp", promptFile: "/tmp/p.txt")
        if case .terminal(let script, _) = noCheckout { assert(!script.contains("gh pr checkout"), "issue prompt launches without a checkout") }
        else { assertionFailure("claude is a terminal harness") }

        // Validation flags a placeholder the template's own subject can never fill.
        var wrongIssue = triage; wrongIssue.body = "{{pr.url}}"
        assert(PromptEngine.validate(wrongIssue, config: cfg) == [.unknownPlaceholder("pr.url")], "pr.* in an issue template is flagged")
        var wrongPR = PromptStarters.templates[0]; wrongPR.body = "{{issue.url}}"
        assert(PromptEngine.validate(wrongPR, config: cfg) == [.unknownPlaceholder("issue.url")], "issue.* in a PR template is flagged")
        var either = triage; either.subject = .both; either.body = "{{pr.url}} {{issue.url}}"
        assert(PromptEngine.validate(either, config: cfg).isEmpty, "a both template may use either")

        // {{issue.*}} are quoted into a command like {{pr.*}}: inside quotes it is refused.
        assert(PromptEngine.quotedPlaceholders(in: "claude \"{{issue.title}}\"") == ["issue.title"], "issue.* inside quotes is caught")
    }
}
#endif
