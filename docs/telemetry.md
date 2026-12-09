# Mainline Telemetry

Anonymous, opt-in observability for the Mainline macOS menu-bar app. Signals
are exported via OTLP/HTTP to Dash0 using opentelemetry-swift 1.17.1.

## Opt-in model

Telemetry is **disabled by default**. The user must explicitly enable it
through one of two paths:

1. **Banner** — shown once at the top of Settings → Privacy when
   `telemetryBannerDismissed` is false. Tapping "Enable" sets
   `MainlineSettings.telemetryEnabled = true`.
2. **Toggle** — the "Share anonymous usage data" toggle in Settings → Privacy.

Disabling the toggle stops new events from being recorded immediately
(all `TelemetryService` methods guard-return on `telemetryEnabled == false`).
In-flight spans are flushed at the next `applicationWillTerminate`.

## Architecture

```
MainlineSettings.telemetryEnabled (UserDefaults)
       │
       ├── true  → TelemetryService.shared.configure()
       │           Sets up trace/metric/log providers → OTLP/HTTP → Dash0
       │
       └── false → All TelemetryService methods are no-ops
```

**Single entry point:** `TelemetryService.shared` is a private-init singleton.
`configure()` is called from:
- `MainlineSettings.telemetryEnabled.didSet` (on enable)
- `AppDelegate.applicationDidFinishLaunching` in `MainlineApp.swift` (at launch, if already enabled)

`shutdown()` is called from `AppDelegate.applicationWillTerminate`.

## SDK notes

opentelemetry-swift 1.17.1 requires a **wildcard view registration** for the
stable metrics API — without it, all metric instruments silently record to
no-op storage:

```swift
StableMeterProviderSdk.builder()
    .registerView(
        selector: InstrumentSelector.builder().setInstrument(name: ".*").build(),
        view: StableView.builder().build()
    )
```

This is already in `TelemetryService.setupOTel()`. Do not remove it.

## Configuration

Credentials are embedded at build time via Info.plist and build settings:

| Info.plist key        | Build setting                  | Purpose                        |
| --------------------- | ------------------------------ | ------------------------------ |
| `Dash0AuthToken`      | `$(DASH0_AUTH_TOKEN)`          | Bearer token for Dash0 ingest  |
| `OTelExporterEndpoint`| `$(OTEL_EXPORTER_OTLP_ENDPOINT)` | OTLP/HTTP base URL           |
| `GitCommitSHA`        | injected by PlistBuddy shell phase | Service version suffix     |

Override priority (highest → lowest):
1. Process environment (`DASH0_AUTH_TOKEN`, `OTEL_EXPORTER_OTLP_ENDPOINT`)
2. `~/.config/mainline/.env` file (developer convenience)
3. Info.plist (embedded at build time)

If `DASH0_AUTH_TOKEN` is unset or empty, `setupOTel()` exits early —
telemetry silently does nothing (correct for dev builds without the token).

## Signals

### Traces

| Span name          | When started              | Key attributes                                           |
| ------------------ | ------------------------- | -------------------------------------------------------- |
| `mainline session` | On `configure()`          | `session.app_version`                                    |
| `mainline poll`    | `recordPollStarted()`     | `poll.query_type`, `poll.result`, `poll.result_count`, `poll.duration_s`, `poll.degraded` |

### Metrics

| Metric name                        | Type      | Attributes                                               |
| ---------------------------------- | --------- | -------------------------------------------------------- |
| `mainline.app.launch`              | counter   | —                                                        |
| `mainline.poll.duration`           | histogram | `poll.query_type`, `poll.result`, `poll.degraded`        |
| `mainline.poll.etag_hits`          | counter   | `poll.query_type`                                        |
| `mainline.poll.errors`             | counter   | `poll.query_type`, `error.type`, `poll.recovered`        |
| `mainline.poll.carried_forward`    | counter   | `poll.carry_forward_reason`                              |
| `mainline.poll.carried_forward_dropped` | counter | —                                                     |
| `mainline.issues.observed`         | counter   | —                                                        |
| `mainline.issues.carried_forward`  | counter   | —                                                        |
| `mainline.issues.incomplete_fetches` | counter | `issues.incomplete_reason` (`graphql_errors`, `degraded_page`) |
| `mainline.write_actions`           | counter   | `write.action`, `write.result`, `write.merge_method`     |
| `mainline.triage_interactions`     | counter   | `interaction.type`                                       |
| `mainline.notifications.fired`     | counter   | `notification.event_type`, `notification.attention_level`|
| `mainline.notifications.suppressed`| counter   | —                                                        |
| `mainline.global_shortcut.used`    | counter   | —                                                        |
| `mainline.token.invalid`           | counter   | —                                                        |
| `mainline.setting.changed`         | counter   | `setting.name`, `setting.enabled`                        |
| `mainline.attention_policy.changed`| counter   | `attention.event`, `attention.level`                     |
| `mainline.agent.runs`              | counter   | `agent.origin` (`prompt_template`, `prompt_custom`, `hook`), `agent.subject` (`pr`, `issue`, `check`), `agent.scope` (`single`, `stack`, `group`), `agent.result`, `error.type` (failure only) |
| `mainline.agent.session_opens`     | counter   | `agent.session_open.outcome` (`opened`, `no_session`, `no_web_surface`, `open_failed`) |
| `mainline.hook.decisions`          | counter   | `hook.decision` (`matched`, `no_match`, `throttled`, `held`, `skipped`, `cancelled`), `hook.subject`, `hook.trigger`, `hook.reason` (`paused`, `rate_limited`, `flag_off`, `muted`, `notifications_off`, `max_runs`) |
| `mainline.comment.posts`           | counter   | `comment.source` (`template`, `typed`), `comment.result` (`success`, `failure`, `writes_off`, `empty`) |

Direct session navigation is counted separately from agent launches. `opened` means macOS
accepted the URL, not that the remote page loaded. Missing sessions and sessions without a web
surface are outcomes, not errors; `open_failed` also emits a warning. Feature-disabled calls and
duplicate calls ignored while an open is in progress record nothing. No session IDs, URLs or PR
data are included. Like every signal here, recording requires telemetry opt-in.

Agent runs, hook decisions and comment posts carry fixed vocabularies only: never template
names, harness keys, check names, repos, titles or comment text. To answer "why did my hook not
start": `mainline.hook.decisions` shows whether the event arrived, matched, was throttled, held or
skipped; `mainline.agent.runs{agent.result="failure"}` shows launch failures by `error.type`.
Having no hooks configured records nothing (it would dominate the counter). Your own comments and reviews are events only when some hook sets `self: true`; without one they are not counted. `max_runs` is recorded when a hook has reached its `max-runs` for that PR or issue, at scheduling and again when its countdown ends. Quiet focus-discovered PRs are dropped by the poller before the runner and leave no decision. A hook whose events never reach the runner (flag off at the poller, issue hooks not yet armed on
the first poll) leaves no decision.

### Logs

Structured log records for key lifecycle events:

| Body                 | Severity | Attributes                                        |
| -------------------- | -------- | ------------------------------------------------- |
| `App launched`       | INFO     | `app.version`                                     |
| `App upgraded`       | INFO     | `deployment.from_version`, `deployment.to_version`|
| `Session ended`      | INFO     | `session.duration_s`                              |
| `Session heartbeat`  | INFO     | — (fires every 5 minutes)                         |
| `Write action …`     | INFO/WARN| `write.action`, `write.result`, `write.duration_s`|
| `Token imported`     | INFO     | `token.import_method`                             |
| `Token invalid`      | WARN     | —                                                 |
| `Setting changed`    | INFO     | `setting.name`, `setting.enabled`                 |
| `Attention policy changed` | INFO | `attention.event`, `attention.level`            |
| `Agent session open failed` | WARN | `agent.session_open.outcome` (`open_failed`)    |

### Resource attributes (on every signal)

| Attribute                        | Value                                        |
| -------------------------------- | -------------------------------------------- |
| `service.name`                   | `"mainline"`                                 |
| `service.namespace`              | `"mainline"`                                 |
| `service.version`                | bundle short version + build + git SHA       |
| `service.instance.id`            | random UUID per install (from UserDefaults)  |
| `enduser.id`                     | HMAC-SHA256 of hardware UUID (non-reversible)|
| `os.type`                        | `"darwin"`                                   |
| `os.version`                     | `ProcessInfo.operatingSystemVersionString`   |
| `deployment.environment.name`    | `"development"` (DEBUG) / `"production"`     |

## Bounded attribute values

All attributes use **bounded, low-cardinality values** — never raw user data.

| Attribute            | Allowed values                                                                                   |
| -------------------- | ------------------------------------------------------------------------------------------------ |
| `poll.query_type`    | `"author"`, `"reviewer"`, `"committed"` (the opt-in committed-PR bot search), `"issues"` (issue searches) — derived from query identity, not content |
| `poll.result`        | `"success"`, `"etag_304"`, `"failure"`, `"abandoned"`, `"app_shutdown"`                          |
| `poll.degraded`      | `true` / `false` — `true` when the poll only succeeded on the reduced-page retry after a 5xx, so its result set is a SUBSET of the tab. Set on BOTH the success and failure paths, so `sum by (poll_degraded)` never gets an empty-labelled bucket |
| `poll.recovered`     | `true` / `false` — on `mainline.poll.errors`. `true` is a 5xx the reduced-page retry rescued (the poll still succeeded); `false` is a poll that gave up. Read "polls that failed" as `poll.recovered="false"` |
| `poll.carry_forward_reason` | `"degraded_page"`, `"no_data"` — why a tab's PRs had to be carried forward from the previous baseline |
| `error.type`         | `"unauthorized"`, `"rate_limited"`, `"server_error"`, `"cancelled"`, `"decoding"`, `"network_error"`, `"action_failed"`, `"not_modified"`, `"unknown"` |
| `write.action`       | `"approve"`, `"merge"`, `"request_changes"`, `"mark_ready"`, `"convert_to_draft"`, `"close"`, `"reopen"`, `"comment"` |
| `write.result`       | `"success"`, `"failure"`                                                                         |
| `write.merge_method` | `"squash"`, `"merge"`, `"rebase"`, `"auto"` (from resolved preference, never PR title/branch)   |
| `interaction.type`   | `"snooze"`, `"unsnooze"`, `"mark_seen"`, `"dismiss"`, `"open_in_browser"`, `"diff_preview"`, `"copy_branch"`, `"open_preview"`, `"tab_switch"`, `"scope_filter_change"`, `"toggle_drafts"`, `"pr_state_open"`, `"pr_state_merged"`, `"pr_state_closed"`, `"inbox_mute"`, `"inbox_unmute"`, `"undo"`, `"refresh"`, `"multi_select_toggle"`, `"mark_ready"`, `"convert_to_draft"`, `"copy_link"`, `"copy_pr_list"`, `"run_prompt_template"`, `"run_prompt_template_stack"`, `"run_custom_prompt"`, `"run_custom_prompt_stack"`, `"run_hook"`, `"run_hook_issue"` |
| `notification.event_type` | `"newPR"`, `"readyForReview"`, `"ciChanged"`, `"reviewComment"`                           |
| `notification.attention_level` | `"notify"`, `"quiet"`                                                                |
| `attention.event`    | `PREvent` raw values (e.g. `"reviewRequested"`, `"ciFailedOnMyPR"`) — never PR content |
| `attention.level`    | `"notify"`, `"quiet"`, `"off"`                                                                   |
| `token.import_method`| `"gh"`, `"paste"`                                                                                |
| `setting.name`       | UserDefaults key names (never values) — `"writeActionsEnabled"`, `"vercelPreviewEnabled"`, `"notifyOnlyHumanComments"`, `"menuBarScopeFollowsSelection"`, `"globalShortcutEnabled"`, `"compactRows"`, `"splitDrafts"`, `"muteBotAuthors"` |

## Privacy contract

**NEVER include in any telemetry attribute:**
- PR titles, PR descriptions, PR numbers
- Repository names, organisation names, branch names
- Author usernames, reviewer usernames, any GitHub login
- GitHub tokens or credentials
- Raw error messages (use error *categories* only)
- IP addresses or network identifiers

This is enforced by:
1. `TelemetryService` methods accept only typed/bounded parameters (no PR model objects).
2. `categorizeGitHubError(_ error: GitHubAPIError)` maps typed errors to category strings.
3. AC-34 grep check: `grep -n '\.title\|\.nodeId\|repoFullName\|\.author\|\.headRefName' TelemetryService.swift` must return empty.

## How to add instrumentation

1. Identify the signal type: trace span, metric counter/histogram, or log.
2. Add a method to `TelemetryService` following the existing pattern:
   - Guard on `MainlineSettings.shared.telemetryEnabled` at the top.
   - Call `ensureSetup()`.
   - Use only bounded attribute values — no PR model fields.
3. Add the instrument (`counterBuilder`, `histogramBuilder`) to `setupOTel()` and declare the property.
4. Call the new method from the instrumented site.
5. Add the new metric/span/log to the tables above.
6. Verify the privacy contract (step 3 of Privacy contract above).

## SPM dependency

```
https://github.com/open-telemetry/opentelemetry-swift
exact: 1.17.1
products: OpenTelemetryApi, OpenTelemetrySdk, OpenTelemetryProtocolExporterHTTP
```

Wired into `Mainline.xcodeproj/project.pbxproj` using `OT000…`-prefixed IDs.

## Feature-flag evaluations

`FeatureFlagClient` records each flag evaluation through `TelemetryService.recordFlagEvaluation` (no-op while telemetry is off): counter `mainline.feature_flag.evaluations` and an info log "Feature flag evaluated" once per distinct (key, variant, reason) per launch. Attributes use OTel's names: `feature_flag.key`, `feature_flag.result.variant`, `feature_flag.result.reason` (`override`/`split`/`static`/`error`), `feature_flag.provider.name` (`mainline-flags`). Only these four; never PR, repo, branch, or login data. Join arms to other telemetry on `enduser.id`. See `docs/feature-flags.md`.
