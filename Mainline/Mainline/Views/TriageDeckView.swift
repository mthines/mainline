import SwiftUI
import AppKit

// MARK: - TriageAction

/// All actions available for a PR in the triage deck. Surfaced via the row
/// context menu (right-click) and dispatched through `handleTriageAction`.
enum TriageAction: Identifiable {
    case approve
    case merge
    case requestChanges
    case markReady
    case convertToDraft
    case close
    case reopen
    case snooze(SnoozeDuration)
    case resume
    case markSeen
    case dismiss
    case viewDiff
    case openInBrowser
    case openOnGitHub
    case openPreview
    case toggleMute
    case copyLink
    case copyBranch
    case togglePin
    case runPrompt
    case openAgentSession
    case addComment

    var id: String { label }

    var label: String {
        switch self {
        case .approve:            return "Approve PR"
        case .merge:              return "Merge PR"
        case .requestChanges:     return "Request Changes"
        case .markReady:          return "Mark Ready for Review"
        case .convertToDraft:     return "Convert to Draft"
        case .close:              return "Close PR"
        case .reopen:             return "Reopen PR"
        case .snooze(let d):      return "Later — \(d.title)"
        case .resume:             return "Resume"
        case .markSeen:           return "Mark as Seen"
        case .dismiss:            return "Dismiss"
        case .viewDiff:           return "View Details"
        case .openInBrowser:      return "Open in Browser"
        case .openOnGitHub:       return "Open on GitHub"
        case .openPreview:        return "Open Preview"
        case .toggleMute:         return "Mute / Move Up"
        case .copyLink:           return "Copy Link"
        case .copyBranch:         return "Copy Branch Name"
        case .togglePin:          return "Pin / Unpin"
        case .runPrompt:          return "Run Prompt…"
        case .openAgentSession:   return "Open Agent Session"
        case .addComment:         return "Comment…"
        }
    }

    var symbolName: String {
        switch self {
        case .approve:         return "checkmark.circle"
        case .merge:           return "arrow.triangle.merge"
        case .requestChanges:  return "text.bubble"
        case .markReady:       return "paperplane"
        case .convertToDraft:  return "pencil.circle"
        case .close:           return "xmark.circle"
        case .reopen:          return "arrow.uturn.backward.circle"
        case .snooze:          return "clock"
        case .resume:          return "play.circle"
        case .markSeen:        return "eye"
        case .dismiss:         return "xmark"
        case .viewDiff:        return "rectangle.stack"
        case .openInBrowser:   return "safari"
        case .openOnGitHub:    return "arrow.up.right.square"
        case .openPreview:     return "globe"
        case .toggleMute:      return "arrow.down.circle"
        case .copyLink:        return "link"
        case .copyBranch:      return "doc.on.doc"
        case .togglePin:       return "pin"
        case .runPrompt:       return "terminal"
        case .openAgentSession: return "bubble.left.and.bubble.right"
        case .addComment:      return "text.bubble"
        }
    }

    /// Returns true if this action requires write-actions to be enabled.
    var requiresWriteActions: Bool {
        switch self {
        case .approve, .merge, .requestChanges, .markReady, .convertToDraft, .close, .reopen, .addComment: return true
        default: return false
        }
    }
}

// MARK: - RowMetrics

/// Shared layout metrics for PR rows, driven by `settings.compactRows`. Used by
/// the `TriageDeckView` deck rows so every actionability section stays visually
/// consistent at either density.
struct RowMetrics {
    /// Title line limit (1 = single-line truncating tail; 2 = comfortable).
    let titleLineLimit: Int
    /// Vertical padding applied to each row.
    let rowVerticalPadding: CGFloat
    /// Spacing between the title and the metadata line.
    let titleMetadataSpacing: CGFloat
    /// Square frame size for the leading STATUS icon (CI / trigger). This is the
    /// single "icon frame" every PR row shares — see `LeadingColumn`.
    let leadingIconSize: CGFloat
    /// Spacing between the leading icons and the text column.
    let rowHStackSpacing: CGFloat
    /// Top padding for per-state section headers.
    let sectionHeaderTopPadding: CGFloat
    /// Bottom padding for per-state section headers.
    let sectionHeaderBottomPadding: CGFloat

    /// Fixed width of the leading UNREAD-DOT slot, reserved on EVERY PR row whether
    /// or not an unread dot is shown, so the status icon that follows it starts at
    /// the same x in every section. The unread dot itself is 7pt; the slot is a
    /// touch wider to give the dot breathing room and keep the icon column stable.
    let unreadDotSlotWidth: CGFloat

    /// Horizontal padding applied to the leading/trailing edge of every PR row and
    /// section header. Kept on `RowMetrics` so headers, rows, dividers and the
    /// "looking good" summary all read from ONE constant.
    static let horizontalPadding: CGFloat = 12

    static let compact = RowMetrics(
        titleLineLimit: 1,
        rowVerticalPadding: 3,
        titleMetadataSpacing: 1,
        leadingIconSize: 16,
        rowHStackSpacing: 6,
        sectionHeaderTopPadding: 10,
        sectionHeaderBottomPadding: 8,
        unreadDotSlotWidth: 10
    )

    static let comfortable = RowMetrics(
        titleLineLimit: 2,
        rowVerticalPadding: 6,
        titleMetadataSpacing: 2,
        leadingIconSize: 20,
        rowHStackSpacing: 8,
        sectionHeaderTopPadding: 14,
        sectionHeaderBottomPadding: 10,
        unreadDotSlotWidth: 12
    )

    static func forCompact(_ compact: Bool) -> RowMetrics {
        compact ? .compact : .comfortable
    }

    /// The x at which row CONTENT (the title/metadata column) begins, measured from
    /// the row's leading edge INCLUDING the row's horizontal padding. This is the
    /// single source of truth for aligning the row divider's leading inset so it
    /// starts under the title in every section and at both densities.
    ///
    ///   horizontalPadding + unreadDotSlot + spacing + iconFrame + spacing
    func dividerInset(forHorizontalPadding hPad: CGFloat = RowMetrics.horizontalPadding) -> CGFloat {
        hPad + unreadDotSlotWidth + rowHStackSpacing + leadingIconSize + rowHStackSpacing
    }
}

// MARK: - LeadingColumn

/// The single, shared leading structure for EVERY PR row — every actionability
/// section's deck rows compose it so their unread-dot slot and status icon (and
/// therefore their titles) line up in one column at both densities.
///
/// Layout (left → right), all inside the row's `.padding(.horizontal, RowMetrics.horizontalPadding)`:
///   [unread-dot slot: FIXED `unreadDotSlotWidth`, renders the dot when `isUnread`,
///    else an equal-width empty spacer]
///   [status-icon slot: FIXED `leadingIconSize` == the shared icon frame]
///
/// The HStack that hosts this uses `metrics.rowHStackSpacing`, matching
/// `dividerInset(forHorizontalPadding:)`, so the content column and the divider
/// share one measurement.
struct LeadingColumn<Icon: View>: View {
    let metrics: RowMetrics
    let isUnread: Bool
    /// The status-icon view (CI icon for deck rows, trigger icon for needs-human).
    /// It is framed to the shared `leadingIconSize` by this column so callers don't
    /// have to remember to.
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        // Unread-dot slot — ALWAYS reserved at a fixed width so the icon that
        // follows starts at the same x whether or not a dot is shown.
        ZStack {
            if isUnread {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                    .accessibilityLabel("Unread")
            } else {
                Color.clear
            }
        }
        .frame(width: metrics.unreadDotSlotWidth)

        // Status-icon slot — fixed square == the shared icon frame.
        icon()
            .frame(width: metrics.leadingIconSize, height: metrics.leadingIconSize)
    }
}

// MARK: - TriageDeckView

/// Keyboard-driven triage deck. Manages selection, key bindings,
/// single-key verb dispatch, multi-select, PR peek, a per-row context
/// menu (right-click), and the undo toast stack.
///
/// Key bindings (user-configurable in Settings → Keyboard):
///   J / ↓  — next PR (default: j)
///   K / ↑  — previous PR (default: k)
///   Space  — peek: glance card + files (PRPeekView) (default: space)
///   ↵      — open selected PR in browser (works while peek is open too)
///   M      — merge (write-gated) (default: m)
///   F      — mark draft PR ready for review (write-gated, draft-only) (default: f)
///   R      — refresh (default: r)
///   E      — open preview (default: e; was p)
///   S      — postpone (uses the default duration set in Settings) (default: s)
///   N      — mark seen (default: n; was e)
///   X      — dismiss (default: x)
///   V      — toggle multi-select mode (default: v)
///   D      — toggle draft visibility (default: d)
///   Q      — toggle Inbox mute (default: q)
///   C      — copy the focused PR's branch name to the clipboard (default: c)
///   ⌘Z     — undo last action (default: z with ⌘)
///   right-click — full action menu (see `rowContextMenu`)
struct TriageDeckView: View {
    let prs: [PRSnapshot]
    /// Muted PRs for the Inbox tab. Empty on the For-me / Created tabs.
    var mutedPRs: [PRSnapshot] = []
    /// Whether the Inbox view is active (two role sections + Muted group).
    var inboxMode: Bool = false
    /// Whether the search query is non-empty. When true, `prs` is the already-filtered
    /// search result set and the deck renders a single flat "Results" list (no
    /// actionability grouping, no Postponed/Done/Muted sections) so you can scan,
    /// J/K, and pin a specific PR. Overrides `inboxMode`.
    var searchMode: Bool = false
    /// Whether the search field currently holds keyboard focus. While it does, no row
    /// shows the keyboard-focus highlight — otherwise the first result looks selected
    /// the instant search opens, before the user has pressed Down to enter the list.
    /// The highlight appears once Down blurs the field (and hides again when Up on the
    /// first row returns focus to it).
    var searchFieldFocused: Bool = false
    /// Search bar is open (even with an empty query, when the grouped deck is still
    /// shown and `searchMode` is false). Drives focus-hiding and the Up-to-field handoff.
    var searchActive: Bool = false
    /// Non-nil while the state menu is on Merged / Closed: `prs` is then the finished list
    /// (already search-filtered) and the deck renders it flat, newest first, with no
    /// grouping, pinning, Postponed or Muted. Rows are display-only (click opens).
    var finishedMode: PRStateFilter? = nil
    @ObservedObject var manager: PRManager
    @ObservedObject var settings: MainlineSettings

    @State private var selectedIndex: Int = 0
    /// Index into the Inbox's issue rows when keyboard/hover focus is on one (nil = on a PR).
    /// Kept apart from `selectedIndex` so `orderedPRs` — the PR index space every PR verb
    /// reads — never changes; while this is set, `focusedPR` is nil and PR verbs no-op.
    @State private var selectedIssueIndex: Int? = nil
    /// The stack or section whose header the pointer is over. The box is a reference type, so
    /// hovering never re-renders the deck; read only by the `runPrompt` key handler.
    @State private var hoveredGroup = HoveredGroupBox()
    /// Whether the peek overlay is open. The peek TARGET lives on `manager.peekPR`
    /// (so `MenuBarView` can present the card at the panel level and use the full
    /// popover height); this deck only reads/sets it. Set by both the Space key
    /// (focused row) and the row context menu (the right-clicked row), so the peek
    /// always matches the row the user acted on — not merely the keyboard-focused one.
    private var showPeek: Bool { manager.peekPR != nil }
    @State private var multiSelectMode: Bool = false
    @State private var selectedPRs: Set<String> = []   // nodeIds

    // Scroll-thrash guard: hover selection is suppressed briefly after a scroll
    // wheel event so that scrolling the list (which sweeps the stationary pointer
    // across many rows, each firing `.onHover`) doesn't cause the selection — and
    // its revealed action cluster — to jump around while you scroll.
    @State private var lastScrollAt: Date = .distantPast
    @State private var scrollMonitor: Any?

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            if let state = finishedMode {
                finishedList(state)
            } else if searchMode {
                // Flat search-results list — grouping is suspended so a single query
                // shows every match together (pinned first), across all groups.
                if prs.isEmpty {
                    searchEmptyState
                } else {
                    searchResultsList
                }
            } else if inboxMode {
                // Inbox view: role sections ("Needs your review" / "Your PRs") +
                // a collapsed "Muted / low-priority" group at the bottom.
                if inboxSections.isEmpty && mutedPRs.isEmpty && !hasInboxIssues {
                    emptyState
                } else {
                    inboxList
                }
            } else {
                // Show "Queue clear" only when there is genuinely nothing to display —
                // no active PRs AND no Postponed/Done sections. Guarding on `prs` (the
                // active list) alone hid the Postponed and Done sections whenever the
                // active list was empty, so postponing everything in a scope left no way
                // to see or resume those PRs. `sections` already folds in Postponed/Done.
                if sections.isEmpty {
                    emptyState
                } else {
                    prList
                }
            }
        }
        // Neither the peek overlay nor the undo toast is rendered here — both are
        // presented at the PANEL level in `MenuBarView` (reading `manager.peekPR` /
        // `manager.undoEntries`) so they lay out against the full popover instead
        // of this deck's (content-sized) bounds. `MenuBarView` owns the exact
        // anchor for each — see the `.overlay` declarations there.
        //
        // Keyboard triage capture. A first-responder NSView that overrides keyDown
        // directly — reliable inside the MenuBarExtra popover regardless of how it
        // was opened, unlike a global/local NSEvent monitor which needs the app to
        // be active. `handleKeyDown` returns nil when it consumed the key.
        .background(
            KeyCaptureView(
                handler: { event in handleKeyDown(event) },
                onDismiss: {
                    // Popover closed: dismiss any peek AND exit search, so
                    // reopening the panel starts on the normal grouped deck
                    // rather than a stale search field.
                    manager.peekPR = nil
                    hoveredGroup.group = nil
                    manager.promptPickerTarget = nil
                    manager.commentPickerTarget = nil
                    manager.closeSearch()
                },
                // The picker's text field takes first responder like the search field,
                // so the key view must reclaim it when either closes.
                searchActive: searchActive || manager.promptPickerTarget != nil || manager.commentPickerTarget != nil
            )
        )
        .onAppear { installScrollMonitor(); publishKeyFocus() }
        .onDisappear { removeScrollMonitor() }
        // Keep the footer legend on the row the keyboard is actually on.
        .onChange(of: selectedIndex) { _ in publishKeyFocus() }
        .onChange(of: selectedIssueIndex) { _ in publishKeyFocus() }
        // Opening search, switching to/from the flat results, or changing the query
        // focuses the top row, so a stale index can't point off-screen or off the set
        // (Down from the field must land on row 0).
        .onChange(of: searchActive) { if $0 { selectedIndex = 0 } }
        .onChange(of: searchMode) { _ in selectedIndex = 0; selectedIssueIndex = nil }
        .onChange(of: manager.searchQuery) { _ in if searchMode { selectedIndex = 0 } }
        // An issue row that leaves the list (archived, muted, collapsed, scope change) must
        // not leave focus pointing past the end or at nothing.
        .onChange(of: inboxIssuesShown.map(\.nodeId)) { ids in
            guard let i = selectedIssueIndex else { return }
            if ids.isEmpty { selectedIssueIndex = nil }
            else if i >= ids.count { selectedIssueIndex = ids.count - 1 }
        }
    }

    // MARK: - Scroll monitor (hover-thrash guard)

    /// Installs a local scroll-wheel monitor that timestamps the last scroll, so
    /// `.onHover` can ignore selection changes that fire merely because content
    /// scrolled under a stationary pointer. Local monitor → only this app's events.
    private func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            lastScrollAt = Date()
            return event
        }
    }

    private func removeScrollMonitor() {
        if let monitor = scrollMonitor {
            NSEvent.removeMonitor(monitor)
            scrollMonitor = nil
        }
    }

    /// True within a short window after the last scroll — used to gate hover
    /// selection so scrolling doesn't drag the highlight around.
    private var isScrolling: Bool {
        Date().timeIntervalSince(lastScrollAt) < 0.18
    }

    // MARK: - PR list

    /// PRs in the raw flat triage sort — Open/InReview/Approved above Draft, then
    /// most-recently-updated first. This is the WITHIN-GROUP ordering base only; it
    /// is NOT the keyboard index space. J/K navigation walks `orderedPRs` below,
    /// which follows the grouped display order so focus never crosses a group
    /// boundary in the wrong visual direction.
    private var triageSorted: [PRSnapshot] {
        prs.sorted(by: PRSnapshot.triageOrder)
    }

    /// Whether a PR is pinned (reads the live pinned set).
    private func isPinned(_ pr: PRSnapshot) -> Bool {
        settings.pinnedNodeIds.contains(pr.nodeId)
    }

    /// Orders a list for display: PINNED PRs float to the top of the list, then the
    /// normal triage sort applies within each partition. Used everywhere a section's
    /// rows are ordered so pinned PRs rise to the top of their group while the
    /// grouping itself is preserved — and so the display order and the keyboard index
    /// space (`orderedPRs`) never diverge. Snapshots the pinned set once per call.
    private func sortedForDisplay(_ list: [PRSnapshot]) -> [PRSnapshot] {
        let pinned = settings.pinnedNodeIds
        return list.sorted { a, b in
            let pa = pinned.contains(a.nodeId)
            let pb = pinned.contains(b.nodeId)
            if pa != pb { return pa && !pb }
            return PRSnapshot.triageOrder(a, b)
        }
    }

    /// The focusable actionability sections (Needs attention → Ready to merge →
    /// Waiting → Draft → …) in canonical display order, excluding the display-only
    /// Postponed and Done sections. Both `sections` (display) and `orderedPRs`
    /// (keyboard index space) build on this, so the two orderings never diverge.
    private var actionabilitySections: [(group: ActionGroup, prs: [PRSnapshot])] {
        sectionsWithPinned(from: prs)
    }

    /// Splits a role/tab's PR list into a leading `.pinned` section (the pinned PRs,
    /// triage-sorted) followed by the normal actionability sections built from the
    /// REST (pinned PRs removed). This is what makes a pin its own subsection at the
    /// top of the group instead of merely floating inside another subsection — so
    /// collapsing e.g. "Waiting" no longer hides a pinned PR. Excludes the display-
    /// only Postponed/Done/Muted groups (their membership is assembled elsewhere).
    ///
    /// Stack-aware: every member of a detected stack is placed under the group of the
    /// stack's BOTTOM PR (stacks merge bottom-up, so the bottom is the one you act on
    /// first), and `orderWithStacks` keeps the members contiguous and bottom→top at the
    /// bottom's sort position — so a stack renders as a single unit rather than scattered
    /// across Ready-to-merge / Waiting.
    private func sectionsWithPinned(from list: [PRSnapshot]) -> [(group: ActionGroup, prs: [PRSnapshot])] {
        // Build the stack index ONCE per section pass and thread it into the per-PR
        // helpers below — they run for every PR, so reading the recomputed `stackIndex`
        // property inside them would rebuild it O(N) times per render.
        let idx = stackIndex
        let pinnedRows = orderWithStacks(list.filter { isPinnedForPartition($0, idx) }, idx)
        let rest = list.filter { !isPinnedForPartition($0, idx) }

        var result: [(group: ActionGroup, prs: [PRSnapshot])] = []
        if !pinnedRows.isEmpty {
            result.append((.pinned, pinnedRows))
        }

        let grouped = Dictionary(grouping: rest, by: { effectiveGroupFor($0, idx) })
        result += ActionGroup.allCases
            .filter { $0 != .pinned && $0 != .postponed && $0 != .done && $0 != .muted }
            .sorted { $0.sortIndex < $1.sortIndex }
            .compactMap { group -> (group: ActionGroup, prs: [PRSnapshot])? in
                guard let prs = grouped[group], !prs.isEmpty else { return nil }
                return (group, orderWithStacks(prs, idx))
            }
        return result
    }

    // MARK: - Stacked PRs

    /// The stacks detected across the deck's current PR list. Recomputed per access, so
    /// callers that touch it per row MUST build it once and thread the result in (see
    /// `sectionsWithPinned` / `orderedPRs`), not read this property inside a per-PR loop.
    private var stackIndex: StackEngine.Index {
        StackEngine.index(prs)
    }

    /// The group a PR is placed under, made stack-aware: a member of a stack inherits
    /// the group of its stack's BOTTOM PR so the whole stack lands in one section.
    private func effectiveGroupFor(_ pr: PRSnapshot, _ idx: StackEngine.Index) -> ActionGroup {
        if let stack = idx.stack(containing: pr.nodeId) {
            return groupFor(stack.bottom)
        }
        return groupFor(pr)
    }

    /// Whether a PR belongs in the Pinned subsection. Stack-aware: a stack pins as a
    /// UNIT — if ANY member is pinned, every member floats to Pinned together, so a
    /// partly-pinned stack (e.g. a new child of a pinned stack) is never split across
    /// the Pinned and actionability sections (which would render absent members inside
    /// the card). The pin GLYPH still reflects each PR's own real pin state.
    private func isPinnedForPartition(_ pr: PRSnapshot, _ idx: StackEngine.Index) -> Bool {
        if isPinned(pr) { return true }
        guard let stack = idx.stack(containing: pr.nodeId) else { return false }
        return stack.members.contains { isPinned($0) }
    }

    /// Orders a group's PRs so that each stack's members stay contiguous, in
    /// bottom→top order, positioned at the stack bottom's normal triage slot. Non-
    /// stacked PRs keep their triage position. Keeps the flat section array (and hence
    /// `orderedPRs`) matching the on-screen stack-card layout.
    private func orderWithStacks(_ list: [PRSnapshot], _ idx: StackEngine.Index) -> [PRSnapshot] {
        let present = Set(list.map(\.nodeId))
        var emitted = Set<String>()
        var units: [(rep: PRSnapshot, members: [PRSnapshot])] = []
        for pr in list.sorted(by: PRSnapshot.triageOrder) {
            if let stack = idx.stack(containing: pr.nodeId) {
                guard !emitted.contains(stack.id) else { continue }
                emitted.insert(stack.id)
                let members = stack.members.filter { present.contains($0.nodeId) }
                if let bottom = members.first { units.append((rep: bottom, members: members)) }
            } else {
                units.append((rep: pr, members: [pr]))
            }
        }
        // A PR you committed to, kept in the reviewer role by `.prioritizedReview`,
        // floats to the top of its section; triage order applies within each half.
        let myLogin = settings.githubUsername
        let placement = settings.committedPRPlacement
        func prioritized(_ unit: (rep: PRSnapshot, members: [PRSnapshot])) -> Bool {
            unit.members.contains { $0.isPrioritizedCommit(myLogin: myLogin, committedPlacement: placement) }
        }
        units.sort { a, b in
            let pa = prioritized(a), pb = prioritized(b)
            if pa != pb { return pa }
            return PRSnapshot.triageOrder(a.rep, b.rep)
        }
        return units.flatMap { $0.members }
    }

    /// One section's keyboard stops, honoring stack collapse. A standalone PR is
    /// always a stop. For a stack rendered in THIS section: every present member is a
    /// stop when expanded; when collapsed, only the section's rendered representative
    /// — the bottom if present here, otherwise the first present member (mirroring
    /// `stackCard`/`deckItems`' own `rep` fallback) — so a stack split across two
    /// sections (e.g. a cross-role inbox stack whose base sits in the other role's
    /// section) still contributes exactly one stop per rendered row. Filtering per
    /// section rather than over the flattened list is what keeps the keyboard index
    /// space aligned with the on-screen layout: a section-blind `stack.bottom` check
    /// dropped a member row that renders here but whose base lives elsewhere, so the
    /// row displayed yet had no J/K stop (and, via `orderedIndexByNodeId`, collapsed
    /// to index 0).
    private func keyboardStops(inSection prs: [PRSnapshot], _ idx: StackEngine.Index) -> [PRSnapshot] {
        let present = Set(prs.map(\.nodeId))
        return prs.filter { pr in
            guard let stack = idx.stack(containing: pr.nodeId) else { return true }
            if isStackExpanded(stack.id) { return true }
            let rep = present.contains(stack.bottom.nodeId)
                ? stack.bottom.nodeId
                : stack.members.first { present.contains($0.nodeId) }?.nodeId
            return pr.nodeId == rep
        }
    }

    /// Stack cards are expanded by default. Collapse state is persisted in the shared
    /// `collapsedSectionsRaw` store under a `"stack:<id>"` key (which never decodes to
    /// an `ActionGroup`, so the typed `collapsedSections` accessor ignores it).
    private func isStackExpanded(_ stackId: String) -> Bool {
        !settings.collapsedSectionsRaw.contains("stack:" + stackId)
    }

    private func stackExpansionBinding(for stackId: String) -> Binding<Bool> {
        let key = "stack:" + stackId
        return Binding(
            get: { !settings.collapsedSectionsRaw.contains(key) },
            set: { expanded in
                var raw = settings.collapsedSectionsRaw
                if expanded { raw.removeAll { $0 == key } }
                else if !raw.contains(key) { raw.append(key) }
                settings.collapsedSectionsRaw = raw
            }
        )
    }

    /// The keyboard index space that J/K navigation walks. Flattens the focusable
    /// actionability sections IN DISPLAY ORDER so the flat index matches the on-
    /// screen top-to-bottom row order. (Previously this was a single flat
    /// `triageOrder` sort that ignored grouping — which put non-draft PRs above
    /// drafts in the index while the display rendered the draft-heavy "Needs
    /// attention" group first, so pressing J/K jumped focus into the group above.)
    private var orderedPRs: [PRSnapshot] {
        if searchMode {
            // Flat results — pinned first, then triage order.
            return sortedForDisplay(prs)
        }
        let idx = stackIndex
        if inboxMode {
            // Inbox: keyboard index space is role-sections + (expanded) muted rows.
            // Filter each section independently so a collapsed stack keeps its
            // per-section representative (see `keyboardStops`); the Muted group never
            // stacks in display, so its rows pass through as-is.
            var list = inboxSections.flatMap { section in
                section.actionSections.flatMap { keyboardStops(inSection: $0.prs, idx) }
            }
            if settings.collapsedSections.contains(.muted) {
                list += sortedForDisplay(mutedPRs)
            }
            return list
        }
        var list = actionabilitySections.flatMap { keyboardStops(inSection: $0.prs, idx) }
        // Include Postponed rows in the keyboard/hover focus space ONLY while that
        // section is expanded (it is collapsed by default). Expanded ⇔ the section
        // is present in `collapsedSections` — `expansionBinding` inverts the default
        // for Postponed/Done. This lets J/K and hover focus postponed rows (and S
        // resume them) without ever focusing a row hidden in a collapsed section.
        // Done stays display-only (a finished PR has no triage verb).
        if settings.collapsedSections.contains(.postponed) {
            list += manager.postponedPRs.sorted(by: postponedWakeOrder)
        }
        return list
    }

    /// The actionability section a PR is grouped under for DISPLAY. Delegates to
    /// `PRSnapshot.actionGroup(splitDrafts:)` — the single source of truth — so the
    /// list groups by "does this still need me?" (Needs attention / Ready to merge /
    /// Waiting) rather than raw review state. Drafts either form their own section
    /// (`splitDrafts`) or mix into their actionability group (default).
    private func groupFor(_ pr: PRSnapshot) -> ActionGroup {
        pr.actionGroup(
            splitDrafts: settings.splitDrafts,
            myLogin: settings.githubUsername,
            reviewReady: settings.reviewReadyConfig,
            committedPlacement: settings.committedPRPlacement
        )
    }

    /// Grouped sections in canonical actionability order, excluding empty ones:
    /// Needs attention → Ready to merge → Waiting → Draft → Merged → Closed →
    /// Postponed. The active `prs` (already snooze-excluded upstream) fill the
    /// actionability groups; the trailing `.postponed` section is appended from
    /// `manager.postponedPRs` (snoozed & not expired for the current tab + scope),
    /// so it is always LAST and its membership is independent of actionability.
    private var sections: [(group: ActionGroup, prs: [PRSnapshot])] {
        var result = actionabilitySections

        let postponed = manager.postponedPRs.sorted(by: postponedWakeOrder)
        if !postponed.isEmpty {
            result.append((.postponed, postponed))
        }

        return result
    }

    // MARK: - Inbox sections

    /// The role-section + actionability structure for the Inbox view.
    /// Two outer role sections in canonical order (Needs-your-review first),
    /// each populated with `prs` matching that role and sorted by actionability.
    private var inboxSections: [(role: InboxRole, actionSections: [(group: ActionGroup, prs: [PRSnapshot])])] {
        let needsReview = inboxRolePRs(for: .needsYourReview)
        let yourPRs = inboxRolePRs(for: .yourPRs)

        var result: [(role: InboxRole, actionSections: [(group: ActionGroup, prs: [PRSnapshot])])] = []
        for (role, rolePRs) in [(InboxRole.yourPRs, yourPRs), (.needsYourReview, needsReview)] {
            guard !rolePRs.isEmpty else { continue }
            // Per role: a leading Pinned subsection, then the actionability sections.
            let actionSections = sectionsWithPinned(from: rolePRs)
            if !actionSections.isEmpty {
                result.append((role: role, actionSections: actionSections))
            }
        }
        return result
    }

    /// The Inbox list: role sections, then the shared Muted group.
    private var inboxList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(inboxSections, id: \.role.rawValue) { section in
                // Display order (pinned first, then each actionability group), so a copied
                // list matches the screen.
                inboxRoleSectionHeader(for: section.role, prs: section.actionSections.flatMap(\.prs))
                ForEach(section.actionSections, id: \.group) { actionSection in
                    sectionView(
                        group: actionSection.group,
                        prs: actionSection.prs,
                        expansion: inboxExpansionBinding(for: section.role, group: actionSection.group),
                        headingPrefix: inboxRoleTitle(section.role)
                    )
                }
            }
            // Issues rank after blocked PRs and reviews, before the Muted group.
            inboxIssuesGroup
            if !mutedPRs.isEmpty {
                mutedGroupView
            }
        }
    }

    // MARK: Inbox issue group

    /// Most issue rows the Inbox group shows before collapsing the rest into "+N more".
    private static let inboxIssueCap = 3

    private var inboxIssueSelection: IssueClassifier.InboxSelection {
        manager.inboxIssueSelection
    }

    /// The issue rows actually on screen — what J/K, hover and the issue keys address.
    /// Empty outside the Inbox, in search, or while the group is collapsed.
    private var inboxIssuesShown: [IssueSnapshot] {
        guard inboxMode, !searchMode, inboxIssuesExpansion.wrappedValue else { return [] }
        return Array(inboxIssueSelection.items.prefix(Self.inboxIssueCap))
    }

    private var hasInboxIssues: Bool {
        let selection = inboxIssueSelection
        return !selection.items.isEmpty || selection.hiddenNew > 0
    }

    private var inboxIssuesExpansion: Binding<Bool> {
        let key = "inbox:issues"
        return Binding(
            get: { !settings.collapsedSectionsRaw.contains(key) },
            set: { expanded in
                var raw = settings.collapsedSectionsRaw
                if expanded {
                    raw.removeAll { $0 == key }
                } else if !raw.contains(key) {
                    raw.append(key)
                }
                settings.collapsedSectionsRaw = raw
            }
        )
    }

    /// Issues in the Inbox: assigned, mentions and replies always; new issues from
    /// All-issues repos only with "Show new issues in Inbox" (otherwise one line that
    /// points at the Issues tab). Reads the SAME unread set as the Issues tab.
    @ViewBuilder
    private var inboxIssuesGroup: some View {
        let selection = inboxIssueSelection
        if !selection.items.isEmpty || selection.hiddenNew > 0 {
            let expansion = inboxIssuesExpansion
            let shown = Array(selection.items.prefix(Self.inboxIssueCap))
            let extra = selection.items.count - shown.count
            Button {
                expansion.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("Issues")
                        .font(.caption)
                        .fontWeight(.bold)
                        .foregroundStyle(.primary)
                    Text("\(selection.items.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Spacer()
                    Image(systemName: expansion.wrappedValue ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, RowMetrics.horizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expansion.wrappedValue {
                ForEach(Array(shown.enumerated()), id: \.element.nodeId) { index, issue in
                    IssueRowView(issue: issue, isUnread: manager.issueStore.isUnread(issue.nodeId),
                                 isMuted: false,
                                 isFocused: selectedIssueIndex == index && showsKeyboardFocus,
                                 onHoverSelect: {
                                     guard !showPeek, !isScrolling else { return }
                                     selectedIssueIndex = index
                                 },
                                 manager: manager, settings: settings)
                }
                if extra > 0 {
                    inboxIssueLink("+\(extra) more")
                }
                if selection.hiddenNew > 0 {
                    inboxIssueLink(selection.hiddenNew == 1
                                   ? "1 new issue → Issues tab"
                                   : "\(selection.hiddenNew) new issues → Issues tab")
                }
            }
        }
    }

    private func inboxIssueLink(_ text: String) -> some View {
        Button {
            settings.selectedTab = .issues
        } label: {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, RowMetrics.horizontalPadding)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func inboxRolePRs(for role: InboxRole) -> [PRSnapshot] {
        let myLogin = settings.githubUsername
        let placement = settings.committedPRPlacement
        return prs.filter { $0.inboxRole(myLogin: myLogin, committedPlacement: placement) == role }
    }

    @ViewBuilder
    private func inboxRoleSectionHeader(for role: InboxRole, prs rolePRs: [PRSnapshot]) -> some View {
        let title = inboxRoleTitle(role)
        HoverReveal(onHoverChange: hoverTracker(id: "role:\(title)", members: rolePRs, isGroup: true)) { hovering in
            HStack(spacing: 6) {
                Text(title)
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.primary)
                Text("\(rolePRs.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                copyListButton(heading: title, prs: rolePRs, visible: hovering)
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
            .contextMenu {
                copyListMenuItem(heading: title, prs: rolePRs)
                groupPromptMenu(heading: title, prs: rolePRs)
            }
        }
    }

    private func inboxRoleTitle(_ role: InboxRole) -> String {
        role == .needsYourReview ? "Needs your review" : "Your PRs"
    }

    /// The shared "Muted / low-priority (N)" group rendered at the bottom of the
    /// Inbox view. Collapsed by default (persisted via `.muted` in collapsedSections).
    @ViewBuilder
    private var mutedGroupView: some View {
        let expansion = expansionBinding(for: .muted)
        Button {
            expansion.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "eye.slash")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ActionGroup.muted.title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Text("\(mutedPRs.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Image(systemName: expansion.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.top, metrics.sectionHeaderTopPadding)
            .padding(.bottom, metrics.sectionHeaderBottomPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expansion.wrappedValue ? "Collapse muted PRs" : "Expand muted PRs")

        if expansion.wrappedValue {
            sectionRows(group: .muted, prs: sortedForDisplay(mutedPRs))
        }
    }

    /// Ordering for the Postponed section: soonest wake first, then title.
    private func postponedWakeOrder(_ lhs: PRSnapshot, _ rhs: PRSnapshot) -> Bool {
        let lw = manager.snoozeStore.wakeTime(nodeId: lhs.nodeId) ?? .distantFuture
        let rw = manager.snoozeStore.wakeTime(nodeId: rhs.nodeId) ?? .distantFuture
        if lw != rw { return lw < rw }
        return lhs.title < rhs.title
    }

    /// The single main list: the keyboard-navigable deck grouped into
    /// collapsible actionability sections. Row focus indices map back into
    /// `orderedPRs`, which is itself flattened from these sections in display order,
    /// so J/K navigation follows the on-screen top-to-bottom row order.
    ///
    /// Renders as a plain (NON-lazy, NON-scrolling) `VStack`: this view is hosted
    /// inside `MenuBarView`'s SINGLE outer `ScrollView`, so it must contribute its
    /// FULL natural height to the layout. A nested inner `ScrollView` here would be
    /// greedy — it would fill whatever height the outer offers while the outer's
    /// frame is derived from measuring content that CONTAINS this scroll view,
    /// creating a mutual layout dependency (infinite re-layout → beachball freeze)
    /// and hiding expanded rows below the small measured frame. Using an eager
    /// `VStack` makes every row (including a freshly expanded Postponed/Done bucket)
    /// realized and measured, so expanding a section grows the measured body height
    /// and the outer region follows it up to the cap, then scrolls.
    private var prList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections, id: \.group) { section in
                sectionView(group: section.group, prs: section.prs, expansion: expansionBinding(for: section.group))
            }
        }
    }

    // MARK: - Merged / Closed list

    /// The state menu's Merged / Closed view: one flat newest-first list of `doneRow`s,
    /// with loading / error / empty states. Same on every tab.
    @ViewBuilder
    private func finishedList(_ state: PRStateFilter) -> some View {
        let rows = prs.sorted { $0.updatedAt > $1.updatedAt }
        if rows.isEmpty {
            HStack {
                Spacer()
                VStack(spacing: 6) {
                    if manager.finishedLoading {
                        ProgressView().controlSize(.small)
                        Text("Loading \(state.label.lowercased()) PRs…")
                    } else if let err = manager.finishedError {
                        Image(systemName: "exclamationmark.triangle").font(.title2)
                        Text(err)
                    } else {
                        Image(systemName: state == .merged ? "arrow.triangle.merge" : "xmark.circle")
                            .font(.title2)
                        Text(searchActive && !manager.searchQuery.isEmpty ? "No matching PRs" : "No \(state.label.lowercased()) PRs found")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.vertical, 20)
                Spacer()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(state.label)
                        .font(.caption).fontWeight(.bold)
                    Text("\(rows.count)")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Spacer()
                }
                .padding(.horizontal, RowMetrics.horizontalPadding)
                .padding(.top, 12).padding(.bottom, 4)
                ForEach(rows, id: \.nodeId) { pr in
                    doneRow(pr: pr)
                    Divider().padding(.leading, metrics.dividerInset())
                }
            }
        }
    }

    // MARK: - Search results

    /// Flat, ungrouped list of the current search matches (pinned first). Reuses the
    /// standard deck row + keyboard index space (`orderedPRs` returns these rows in
    /// search mode), so J/K, pin, and every verb work exactly as in the normal deck.
    private var searchResultsList: some View {
        let indexMap = orderedIndexByNodeId
        let results = sortedForDisplay(prs)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Results")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundStyle(.primary)
                Text("\(results.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 4)

            ForEach(results, id: \.nodeId) { pr in
                memoizedDeckRow(pr: pr, index: indexMap[pr.nodeId] ?? 0)
                Divider().padding(.leading, metrics.dividerInset())
            }
        }
    }

    /// Empty state shown when a search query matches nothing in the current tab.
    /// A bare number can only be matched against already-loaded PRs (there's no repo
    /// to fetch it from), so when that's what was typed we nudge the user to paste
    /// the full URL — which *does* fetch a PR outside the loaded set.
    private var searchEmptyState: some View {
        let isBareNumber: Bool = {
            if case .number = PRSearchFilter.parse(manager.searchQuery) { return true }
            return false
        }()
        return HStack {
            Spacer()
            VStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("No matching PRs")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if isBareNumber {
                    Text("Paste the full PR URL to open one outside this list.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 20)
            Spacer()
        }
    }

    /// Row layout metrics for the current density.
    private var metrics: RowMetrics {
        RowMetrics.forCompact(settings.compactRows)
    }

    @ViewBuilder
    private func sectionView(
        group: ActionGroup,
        prs sectionPRs: [PRSnapshot],
        expansion: Binding<Bool>,
        headingPrefix: String? = nil
    ) -> some View {
        let copyHeading = headingPrefix.map { "\($0) › \(group.title)" } ?? group.title
        // Whole-header tap toggles the section (label + count + chevron), matching
        // the Needs-a-Human header. Replaces DisclosureGroup so tapping the text or
        // count — not just the triangle — expands/collapses. The copy button is an
        // overlay (not nested in the toggle's label) so its click doesn't also toggle.
        HoverReveal(onHoverChange: hoverTracker(id: "sec:\(copyHeading)", members: sectionPRs, isGroup: true)) { hovering in
        Button {
            // No withAnimation: animating the expand makes the body height change
            // every frame, which the GeometryReader/BodyHeightKey → .frame(height:)
            // path re-measures every frame → per-frame popover resize → layout loop
            // → beachball. Toggle instantly so height changes in a single step.
            expansion.wrappedValue.toggle()
        } label: {
            HStack(spacing: 6) {
                if group == .pinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                Text(group.title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Text("\(sectionPRs.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                Spacer()
                Image(systemName: expansion.wrappedValue ? "chevron.up" : "chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.top, metrics.sectionHeaderTopPadding)
            .padding(.bottom, metrics.sectionHeaderBottomPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expansion.wrappedValue ? "Collapse \(group.title)" : "Expand \(group.title)")
        .overlay(alignment: .trailing) {
            // Sits just left of the chevron.
            copyListButton(heading: copyHeading, prs: sectionPRs, visible: hovering)
                .padding(.trailing, RowMetrics.horizontalPadding + 18)
        }
        .contextMenu {
            copyListMenuItem(heading: copyHeading, prs: sectionPRs)
            groupPromptMenu(heading: copyHeading, prs: sectionPRs)
        }
        }

        if expansion.wrappedValue {
            sectionRows(group: group, prs: sectionPRs)
        }
    }

    /// Renders a section's rows using a nodeId→index map computed ONCE (not per
    /// row via `flatIndex`). Deck rows are memoized via `memoizedDeckRow`.
    private func sectionRows(group: ActionGroup, prs sectionPRs: [PRSnapshot]) -> some View {
        let indexMap = orderedIndexByNodeId
        let stacks = stackIndex
        return ForEach(deckItems(for: group, prs: sectionPRs, stacks: stacks)) { item in
            switch item {
            case .row(let pr):
                rowFor(group: group, pr: pr, index: indexMap[pr.nodeId] ?? 0)
                Divider().padding(.leading, metrics.dividerInset())
            case .stack(let stack, let visible):
                stackCard(stack, visibleMembers: visible, indexMap: indexMap)
            }
        }
    }

    /// One entry in a section's rendered layout: either a standalone PR row or a
    /// stack card wrapping the stack's members present in this section (≥ 2).
    private enum DeckItem: Identifiable {
        case row(PRSnapshot)
        case stack(StackEngine.Stack, visible: [PRSnapshot])
        var id: String {
            switch self {
            case .row(let pr):        return "r:" + pr.nodeId
            case .stack(let s, _):    return "s:" + s.id
            }
        }
    }

    /// Collapses a section's flat PR list into render items, folding each stack's
    /// contiguous members into a single `.stack` card. Display-only groups
    /// (Postponed / Done / Muted) never stack. A stack with only one member present
    /// in this section (split by a filter) degrades to a normal row.
    private func deckItems(for group: ActionGroup, prs: [PRSnapshot], stacks: StackEngine.Index) -> [DeckItem] {
        guard group != .postponed, group != .done, group != .muted else {
            return prs.map { .row($0) }
        }
        let present = Set(prs.map(\.nodeId))
        var items: [DeckItem] = []
        var emitted = Set<String>()
        for pr in prs {
            guard let stack = stacks.stack(containing: pr.nodeId) else {
                items.append(.row(pr))
                continue
            }
            guard !emitted.contains(stack.id) else { continue }
            emitted.insert(stack.id)
            let visibleMembers = stack.members.filter { present.contains($0.nodeId) }
            if visibleMembers.count >= 2 {
                items.append(.stack(stack, visible: visibleMembers))
            } else if let only = visibleMembers.first {
                items.append(.row(only))
            }
        }
        return items
    }

    // MARK: - Stack card

    private static let stackSpineWidth: CGFloat = 16

    /// A collapsible stack card.
    ///
    /// COLLAPSED: renders as a single, normal-height PR row for the stack's base PR
    /// (the one you merge first, and the one whose actionability placed the stack in
    /// this section), marked with a stack glyph + count and a disclosure chevron —
    /// so a collapsed stack occupies and reads like one ordinary item.
    ///
    /// EXPANDED: a compact header + each member rendered bottom→top (base at the top
    /// of the card) behind a connector spine.
    @ViewBuilder
    private func stackCard(_ stack: StackEngine.Stack, visibleMembers: [PRSnapshot], indexMap: [String: Int]) -> some View {
        let expansion = stackExpansionBinding(for: stack.id)
        if expansion.wrappedValue {
            stackHeader(stack, expansion: expansion)
            // Iterate only the members present in THIS section; the position chip and
            // spine use each member's true index in the full stack, so a (rare) split
            // stack still labels 1/N correctly and never renders an absent member.
            ForEach(visibleMembers, id: \.nodeId) { pr in
                let position = stack.members.firstIndex { $0.nodeId == pr.nodeId } ?? 0
                HStack(spacing: 0) {
                    stackSpine(position: position, count: stack.count)
                    memoizedDeckRow(pr: pr, index: indexMap[pr.nodeId] ?? 0,
                                    stackBadge: "\(position + 1)/\(stack.count)",
                                    stackMembers: stack.members)
                }
                Divider().padding(.leading, metrics.dividerInset() + Self.stackSpineWidth)
            }
        } else {
            // Collapsed: a normal, fully-aligned row for the base PR (same leading
            // edge as every sibling), marked as a stack and acting as a disclosure —
            // tapping it expands rather than opening the PR. Fall back to the first
            // present member if the base itself isn't in this section.
            let rep = visibleMembers.first { $0.nodeId == stack.bottom.nodeId }
                ?? visibleMembers.first ?? stack.bottom
            deckRow(pr: rep, index: indexMap[rep.nodeId] ?? 0,
                    stackCount: stack.count,
                    stackMembers: stack.members,
                    onRowTap: { expansion.wrappedValue.toggle() })
            Divider().padding(.leading, metrics.dividerInset())
        }
    }

    @ViewBuilder
    private func stackHeader(_ stack: StackEngine.Stack, expansion: Binding<Bool>) -> some View {
        let copyHeading = "Stack #\(stack.bottom.number) → #\(stack.top.number)"
        // Same layering as `sectionView`: the copy button is an overlay (not nested in
        // the toggle's label) so its click doesn't also collapse the stack.
        HoverReveal(onHoverChange: hoverTracker(id: "s:" + stack.id, members: stack.members, isGroup: false)) { hovering in
            Button {
                expansion.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .frame(width: 10)
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("Stack")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                    Text("\(stack.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Text("#\(stack.bottom.number) → #\(stack.top.number)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, RowMetrics.horizontalPadding)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Collapse stack — merges bottom-up (base at top)")
            .overlay(alignment: .trailing) {
                // The whole stack in merge order (bottom → top) — the same members the
                // header counts and that pin / Later act on as a unit.
                copyListButton(heading: copyHeading, prs: stack.members, visible: hovering)
                    .padding(.trailing, RowMetrics.horizontalPadding)
            }
            .contextMenu {
                copyListMenuItem(heading: copyHeading, prs: stack.members)
                Divider()
                promptMenu(for: stack.bottom, members: stack.members, wholeStack: true, title: "Run Prompt on Stack (\(stack.count))")
            }
        }
    }

    /// "Run Prompt on <section> (N)" for a section header's right-click menu.
    @ViewBuilder
    private func groupPromptMenu(heading: String, prs: [PRSnapshot]) -> some View {
        if let first = prs.first {
            Divider()
            promptMenu(for: first, members: prs, wholeStack: true, isGroup: true, title: "Run Prompt on \(heading) (\(prs.count))")
        }
    }

    /// Hover callback recording which header (stack or section) the pointer is over, so
    /// the `runPrompt` key can target its PRs. Cleared only by the header that set it.
    private func hoverTracker(id: String, members: [PRSnapshot], isGroup: Bool) -> (Bool) -> Void {
        // Refresh a still-hovered header's PR list (a poll may have changed the section).
        if hoveredGroup.group?.id == id { hoveredGroup.group = (id, members, isGroup) }
        return { inside in
            if inside {
                hoveredGroup.group = (id, members, isGroup)
            } else if hoveredGroup.group?.id == id {
                hoveredGroup.group = nil
            }
        }
    }

    /// The connector spine drawn to the left of each stack member: a vertical line
    /// (open at the top of the first member and bottom of the last) with a node dot.
    @ViewBuilder
    private func stackSpine(position: Int, count: Int) -> some View {
        let isFirst = position == 0
        let isLast = position == count - 1
        let line = Color.secondary.opacity(0.35)
        ZStack {
            VStack(spacing: 0) {
                Rectangle().fill(isFirst ? Color.clear : line).frame(width: 1.5)
                Rectangle().fill(isLast ? Color.clear : line).frame(width: 1.5)
            }
            Circle()
                .fill(Color.secondary.opacity(0.55))
                .frame(width: 6, height: 6)
        }
        .frame(width: Self.stackSpineWidth)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func rowFor(group: ActionGroup, pr: PRSnapshot, index: Int) -> some View {
        if group == .postponed {
            postponedRow(pr: pr, index: index)
        } else if group == .done {
            doneRow(pr: pr)
        } else {
            memoizedDeckRow(pr: pr, index: index)
        }
    }

    /// Index of a PR within the flat `orderedPRs` array (keyboard index space).
    private func flatIndex(of pr: PRSnapshot) -> Int {
        orderedPRs.firstIndex(where: { $0.nodeId == pr.nodeId }) ?? 0
    }

    /// Precomputed nodeId → keyboard-index map. Callers cache this in a local ONCE
    /// per section render instead of calling `flatIndex(of:)` per row, which
    /// recomputed the entire `orderedPRs` list for every row — O(n²) per render and
    /// a major scroll/highlight cost with a large PR list.
    private var orderedIndexByNodeId: [String: Int] {
        var map: [String: Int] = [:]
        let ordered = orderedPRs
        map.reserveCapacity(ordered.count)
        for (i, pr) in ordered.enumerated() { map[pr.nodeId] = i }
        return map
    }

    /// Wraps `deckRow` in an `.equatable()` memoization shell keyed on the value
    /// inputs that affect a row's appearance. SwiftUI then skips re-rendering rows
    /// whose key is unchanged, so moving the highlight (J/K or hover) re-renders
    /// only the two affected rows instead of the entire non-lazy VStack.
    /// Whether keyboard-focus highlights should render at all right now. Suppressed
    /// while the search field holds focus, so the top result isn't highlighted before
    /// the user presses Down to enter the list. Both the visual (`deckRow`) and the
    /// memoization key (`DeckRowKey`) fold it in, so a focus change re-renders the row.
    private var showsKeyboardFocus: Bool {
        !(searchActive && searchFieldFocused)
    }

    private func memoizedDeckRow(pr: PRSnapshot, index: Int, stackBadge: String = "", stackCount: Int = 0,
                                 stackMembers: [PRSnapshot] = []) -> some View {
        EquatableRow(key: DeckRowKey(
            pr: pr,
            index: index,
            isFocused: index == selectedIndex && showsKeyboardFocus && selectedIssueIndex == nil,
            isSelected: selectedPRs.contains(pr.nodeId),
            isPinned: settings.pinnedNodeIds.contains(pr.nodeId),
            isUnread: manager.unreadPRIds.contains(pr.nodeId),
            reviewSourceVisible: settings.selectedTab == .forMe,
            myLogin: settings.githubUsername,
            writeActionsEnabled: settings.writeActionsEnabled,
            previewEnabled: settings.vercelPreviewEnabled,
            showPeek: showPeek,
            compact: settings.compactRows,
            stackBadge: stackBadge,
            stackCount: stackCount,
            promptRevision: manager.promptStore.revision,
            commentRevision: manager.commentStore.revision,
            stackMembers: stackMembers
        )) {
            deckRow(pr: pr, index: index, stackBadge: stackBadge, stackCount: stackCount, stackMembers: stackMembers)
        }
        .equatable()
    }

    /// Collapse state persisted to MainlineSettings, keyed by `ActionGroup`.
    ///
    /// Every group EXCEPT `.postponed` / `.done` is expanded by default (a group is
    /// collapsed only when present in `collapsedSections`). Those two invert this:
    /// they are COLLAPSED by default and the set instead records that the user
    /// explicitly EXPANDED them — so a first-run user sees Postponed and Done
    /// closed, but the choice still persists once toggled. Reuses the same
    /// `collapsedSections` store (no new key).
    private func expansionBinding(for group: ActionGroup) -> Binding<Bool> {
        // Postponed, Done, and Muted all INVERT the default: they are COLLAPSED by
        // default, and the `collapsedSections` set instead records that the user
        // explicitly EXPANDED them (so the choice persists once toggled). Every other
        // group is expanded by default and the set records collapse.
        if group == .postponed || group == .done || group == .muted {
            return Binding(
                get: { settings.collapsedSections.contains(group) },
                set: { expanded in
                    var set = settings.collapsedSections
                    if expanded { set.insert(group) } else { set.remove(group) }
                    settings.collapsedSections = set
                }
            )
        }
        return Binding(
            get: { !settings.collapsedSections.contains(group) },
            set: { expanded in
                var collapsed = settings.collapsedSections
                if expanded { collapsed.remove(group) } else { collapsed.insert(group) }
                settings.collapsedSections = collapsed
            }
        )
    }

    /// Collapse state for an Inbox action-group section, scoped to its `InboxRole`.
    ///
    /// The Inbox renders the same `ActionGroup` (e.g. `.waiting`) once under "Your
    /// PRs" and once under "Needs your review". Keying purely by `ActionGroup` — as
    /// `expansionBinding(for:)` does — made both collapse together. This scopes the
    /// key by role via a composite `"inbox:<role>:<group>"` string persisted in the
    /// SAME `collapsedSectionsRaw` store (no new UserDefaults key). Those composite
    /// strings don't decode to any `ActionGroup`, so the non-Inbox
    /// `collapsedSections` accessor silently ignores them. Expanded by default; the
    /// store records an explicit collapse — matching the normal-group semantics.
    private func inboxExpansionBinding(for role: InboxRole, group: ActionGroup) -> Binding<Bool> {
        let key = "inbox:\(role.rawValue):\(group.rawValue)"
        return Binding(
            get: { !settings.collapsedSectionsRaw.contains(key) },
            set: { expanded in
                var raw = settings.collapsedSectionsRaw
                if expanded {
                    raw.removeAll { $0 == key }
                } else if !raw.contains(key) {
                    raw.append(key)
                }
                settings.collapsedSectionsRaw = raw
            }
        )
    }

    /// Tiny per-status CI tally for a collapsed stack: "● 3 ● 1" (green / red, plus
    /// orange for pending). Zero counts are omitted so it stays a few characters wide.
    @ViewBuilder
    private func stackCIChips(_ members: [PRSnapshot]) -> some View {
        let green = members.filter { $0.ciStatus == .success }.count
        let red = members.filter { $0.ciStatus == .failure || $0.ciStatus == .error }.count
        let pending = members.filter { $0.ciStatus == .pending }.count
        HStack(spacing: 5) {
            ciTally(green, color: .green, label: "passing")
            ciTally(red, color: .red, label: "failing")
            ciTally(pending, color: .orange, label: "pending")
            ciTally(members.count - green - red - pending, color: .secondary, label: "without CI status")
        }
    }

    @ViewBuilder
    private func ciTally(_ count: Int, color: Color, label: String) -> some View {
        if count > 0 {
            HStack(spacing: 2) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text("\(count)")
                    .font(.caption2)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(count) \(label)")
        }
    }

    private func deckRow(pr: PRSnapshot, index: Int, stackBadge: String = "", stackCount: Int = 0,
                         stackMembers: [PRSnapshot] = [], onRowTap: (() -> Void)? = nil) -> some View {
        let isFocused = index == selectedIndex && showsKeyboardFocus && selectedIssueIndex == nil
        let isSelected = selectedPRs.contains(pr.nodeId)
        let isDraft = pr.isDraft
        // The trailing "Later"/"Merge" cluster reveals on the SELECTED row. Hover and
        // keyboard drive one selection (see `.onHover` below), so the cluster follows
        // whichever row the pointer or the keyboard last landed on.
        let isHovered = isFocused
        let m = metrics
        return Button {
            // A collapsed stack's representative row is a disclosure control: tapping
            // it reveals the stack rather than opening the base PR.
            if let onRowTap { onRowTap() } else { handleRowClick(pr: pr, index: index) }
        } label: {
            HStack(alignment: .top, spacing: m.rowHStackSpacing) {
                // Shared leading structure: [unread-dot slot][status-icon slot].
                // Identical to the Needs-a-Human rows so the CI icon and the title
                // start at the same x in every section.
                LeadingColumn(
                    metrics: m,
                    isUnread: manager.unreadPRIds.contains(pr.nodeId)
                ) {
                    // A collapsed stack's representative row uses the status-icon slot
                    // as its disclosure control — a chevron in place of the CI icon —
                    // so the row reads as "a stack to expand" at the leading edge.
                    // Drafts otherwise show a muted grey draft glyph; non-draft PRs
                    // keep the CI icon exactly as-is.
                    if stackCount > 0 {
                        Image(systemName: "chevron.right")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Collapsed stack — expand")
                    } else if pr.merged || pr.closed {
                        // A finished PR outside the Done section (pinned, search
                        // result) reads as merged (purple) / closed (grey), not as
                        // a green "CI passed" tick.
                        doneStatusIcon(for: pr)
                    } else if isDraft {
                        draftIcon
                    } else {
                        ciIcon(for: pr.ciStatus)
                    }
                }

                VStack(alignment: .leading, spacing: m.titleMetadataSpacing) {
                    HStack(spacing: 4) {
                        if isPinned(pr) {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(Color(nsColor: .systemOrange))
                                .accessibilityLabel("Pinned")
                        }
                        Text(pr.title)
                            .font(.callout)
                            .lineLimit(m.titleLineLimit)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(spacing: 4) {
                        if stackCount > 0 {
                            // Icon only: the CI tally beside it already adds up to the count.
                            Image(systemName: "square.stack.3d.up.fill")
                            .font(.caption2)
                            .fontWeight(.medium)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
                            .accessibilityLabel("Stack of \(stackCount) — expand to see all")
                            stackCIChips(stackMembers)
                        }
                        if !stackBadge.isEmpty {
                            Text(stackBadge)
                                .font(.caption2)
                                .fontWeight(.medium)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 3))
                                .accessibilityLabel("Stack position \(stackBadge)")
                        }
                        Text(verbatim: pr.author.isEmpty
                             ? "\(pr.repoFullName) #\(pr.number)"
                             : "\(pr.repoFullName) #\(pr.number) · \(pr.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        LinesBadge(pr: pr)
                        if isDraft {
                            DraftBadge()
                        }
                        ApprovalBadge(pr: pr)
                        ConflictBadge(pr: pr)
                        QueuedBadge(pr: pr)
                        if settings.selectedTab == .forMe {
                            ReviewSourceBadge(pr: pr, myLogin: settings.githubUsername)
                        }
                        PreviewBadge(pr: pr, settings: settings)
                        FeedbackBadge(pr: pr)
                    }
                }

                Spacer(minLength: 4)

                // Inline Merge — shown only on ready-to-merge rows, and only while
                // NOT hovered. On hover it is hidden here and re-drawn inside the
                // trailing overlay cluster so Later never sits on top of Merge.
                // Separate borderless hit area (never triggers row click-to-open);
                // routes through the SAME confirm + performAction path as the M verb.
                if pr.readyToMerge {
                    MergeButton(
                        writeActionsEnabled: settings.writeActionsEnabled,
                        onMerge: { dispatchVerb(.merge(pr)) }
                    )
                    .opacity(isHovered ? 0 : 1)
                    .allowsHitTesting(!isHovered)
                }
            }
            // Drafts read as lower-priority: mute the row CONTENT only. Applied
            // HERE — before the hover overlay — so the draft dim never reaches the
            // hover action cluster; Later/Merge stay full-opacity on draft rows.
            .opacity(isDraft ? 0.6 : 1.0)
            // On hover, dissolve the trailing edge of the row CONTENT (title +
            // metadata) to transparent with an alpha mask so the text fades out
            // smoothly UNDER the trailing action pill — letting the panel background
            // show through with no colored block or hard seam. Most of the row stays
            // fully visible; only the trailing region (~the pill width) fades. When
            // NOT hovered, no mask is applied and the title stays full-width/opaque.
            .mask(alignment: .center) {
                if isHovered {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.80),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                } else {
                    Rectangle()
                }
            }
            // The title/content extends the FULL row width — no reserved space for
            // the Later button. The hover actions are drawn as a trailing overlay
            // on top of the faded area, vertically CENTERED within the row content
            // and compact so the capsule sits on its OWN row with no vertical bleed
            // into neighbours. Attached to the row content HStack — BEFORE the row's
            // vertical padding and BEFORE the section's trailing Divider — so its
            // bounds equal the visible row content and never include the divider's
            // height. Placed AFTER the draft opacity so the cluster renders fully
            // opaque even on draft rows.
            .overlay(alignment: .trailing) {
                if isHovered {
                    hoverActionsCluster(for: pr)
                        .transition(.opacity)
                }
            }
            // Hover SELECTS the row — mouse and keyboard share one selection
            // (`selectedIndex`), so hover-then-Space/Enter acts on the pointed row.
            // Sticky: selection stays put when the cursor leaves (no revert to a
            // pre-hover row — that would read as a glitch). Frozen while the peek is
            // open so stray movement over the dimmed rows can't shift selection.
            // No animation here on purpose: the highlight + revealed actions switch
            // instantly, which removes the cross-row hover "blink".
            .onHover { hovering in
                guard hovering, !showPeek, !isScrolling else { return }
                selectedIssueIndex = nil
                selectedIndex = index
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.vertical, m.rowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isFocused ? Color.accentColor.opacity(0.22) : .clear)
            // Focus / multi-select indication rendered as a leading accent bar in
            // the row's leading padding, so it never consumes a layout column and
            // the shared LeadingColumn stays aligned with the Needs-a-Human rows.
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isSelected || isFocused ? Color.accentColor : Color.clear)
                    .frame(width: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { rowContextMenu(for: pr, stackMembers: stackMembers) }
    }

    /// Native right-click action menu for a PR row — the discoverable home for
    /// every triage verb (replaces the old ⌘K command palette) AND for GitHub's own
    /// PR actions (close / reopen, draft state, copy link). Write actions are
    /// disabled while `writeActionsEnabled` is off. Dispatches through the same
    /// `handleTriageAction` path as the single-key verbs. Used by the deck rows and
    /// the Postponed rows (where Resume replaces Later); Done rows have their own
    /// smaller menu (`doneRowContextMenu`).
    ///
    /// Grouped into `Group` blocks so each builder stays well under the ViewBuilder
    /// child limit as items are added.
    @ViewBuilder
    private func rowContextMenu(for pr: PRSnapshot, stackMembers: [PRSnapshot] = []) -> some View {
        let writeOff = !settings.writeActionsEnabled
        // `merged` implies `closed` on GitHub; both are checked so a snapshot that
        // somehow carries only one still reads as finished.
        let isOpen = !pr.closed && !pr.merged

        // Review + draft-state write verbs.
        Group {
            Button { handleTriageAction(.approve, on: pr) } label: {
                Label("Approve PR", systemImage: "checkmark.circle")
            }
            .disabled(writeOff)
            // Merge is always LISTED for discoverability, but only ENABLED when the PR
            // can actually be merged (approved, clean, green CI, open) — the same
            // `readyToMerge` gate as the inline Merge button — or when write actions are
            // off. A disabled item can't be clicked, so the reason for an unmergeable PR
            // is surfaced instead via the M-key toast (see `handleKeyDown`).
            Button { handleTriageAction(.merge, on: pr) } label: {
                Label("Merge PR", systemImage: "arrow.triangle.merge")
            }
            .menuShortcut(.merge, settings)
            .disabled(writeOff || !pr.readyToMerge)
            Button { handleTriageAction(.requestChanges, on: pr) } label: {
                Label("Request Changes", systemImage: "text.bubble")
            }
            .disabled(writeOff)
            if pr.isDraft {
                Button { handleTriageAction(.markReady, on: pr) } label: {
                    Label("Mark Ready for Review", systemImage: "paperplane")
                }
                .menuShortcut(.markReady, settings)
                .disabled(writeOff)
            } else if isOpen {
                Button { handleTriageAction(.convertToDraft, on: pr) } label: {
                    Label("Convert to Draft", systemImage: "pencil.circle")
                }
                .disabled(writeOff)
            }
        }

        Divider()

        // Local triage verbs. A postponed PR offers Resume instead of Later — the
        // same flip the snooze key makes on a postponed row.
        Group {
            if manager.snoozeStore.isSnoozed(pr) {
                Button { handleTriageAction(.resume, on: pr) } label: {
                    Label("Resume", systemImage: "play.circle")
                }
                .menuShortcut(.snooze, settings)
            } else {
                Menu {
                    ForEach(SnoozeDuration.allCases) { duration in
                        Button(duration.title) { handleTriageAction(.snooze(duration), on: pr) }
                    }
                } label: {
                    Label("Later", systemImage: "clock")
                }
            }
            Button { handleTriageAction(.markSeen, on: pr) } label: {
                Label("Mark as Seen", systemImage: "eye")
            }
            .menuShortcut(.markSeen, settings)
            Button { handleTriageAction(.dismiss, on: pr) } label: {
                Label("Dismiss", systemImage: "xmark")
            }
            .menuShortcut(.dismiss, settings)
            if inboxMode {
                let muted = manager.isInboxMuted(pr)
                Button { handleTriageAction(.toggleMute, on: pr) } label: {
                    Label(muted ? "Move Up (Un-mute)" : "Mute / Low-priority",
                          systemImage: muted ? "arrow.up.circle" : "arrow.down.circle")
                }
                .menuShortcut(.toggleMute, settings)
            }
        }

        Divider()

        // Viewing and opening.
        Group {
            Button { handleTriageAction(.viewDiff, on: pr) } label: {
                Label("View Details", systemImage: "rectangle.stack")
            }
            .menuShortcut(.peek, settings)
            Button { handleTriageAction(.openInBrowser, on: pr) } label: {
                Label(openActionLabel, systemImage: openActionSymbol)
            }
            .keyboardShortcut(.return, modifiers: [])
            // Under the Linear open target the primary item reads "Open in Linear",
            // so GitHub would otherwise be unreachable from the menu.
            if settings.prOpenTarget == .linear {
                Button { handleTriageAction(.openOnGitHub, on: pr) } label: {
                    Label("Open on GitHub", systemImage: "arrow.up.right.square")
                }
            }
            if pr.vercelPreviewUrl != nil {
                Button { handleTriageAction(.openPreview, on: pr) } label: {
                    Label("Open Preview", systemImage: "globe")
                }
                .menuShortcut(.openPreview, settings)
            }
            let pinned = isPinned(pr)
            Button { handleTriageAction(.togglePin, on: pr) } label: {
                Label(pinned ? "Unpin" : "Pin to Top",
                      systemImage: pinned ? "pin.slash" : "pin")
            }
            .menuShortcut(.togglePin, settings)
        }

        Divider()

        // Copying.
        Group {
            Button { handleTriageAction(.copyLink, on: pr) } label: {
                Label("Copy Link", systemImage: "link")
            }
            .menuShortcut(.copyLink, settings)
            if !pr.headRefName.isEmpty {
                Button { handleTriageAction(.copyBranch, on: pr) } label: {
                    Label("Copy Branch Name", systemImage: "doc.on.doc")
                }
                .menuShortcut(.copyBranch, settings)
            }
        }

        Divider()

        // Agent harnesses. On a stacked PR there are two scopes: the whole stack (the
        // default, matching pin / Later) or just this PR.
        // `stackMembers` comes from the call site (and the row's memo key), never from a
        // per-row `stackIndex` lookup — that property rebuilds every stack on each access.
        if stackMembers.count > 1 {
            promptMenu(for: pr, members: stackMembers, wholeStack: true, title: "Run Prompt on Stack (\(stackMembers.count))")
            promptMenu(for: pr, members: stackMembers, wholeStack: false, title: "Run Prompt on This PR")
        } else {
            promptMenu(for: pr, members: [pr], wholeStack: false, title: "Run Prompt")
        }

        Button { handleTriageAction(.openAgentSession, on: pr) } label: {
            Label("Open Agent Session", systemImage: "bubble.left.and.bubble.right")
        }
        .menuShortcut(.openAgentSession, settings)

        commentMenu(for: pr)

        // Close / reopen sit last and apart from everything else: they end (or
        // revive) the PR on GitHub. A closed-but-unmerged PR can still be on screen
        // here when it is pinned (pins survive a close), so it gets Reopen instead.
        // A merged PR gets neither.
        if isOpen {
            Divider()
            Button(role: .destructive) { handleTriageAction(.close, on: pr) } label: {
                Label("Close PR", systemImage: "xmark.circle")
            }
            .disabled(writeOff)
        } else if pr.closed && !pr.merged {
            Divider()
            Button { handleTriageAction(.reopen, on: pr) } label: {
                Label("Reopen PR", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(writeOff)
        }
    }

    /// Right-click menu for a Done-section row (recently merged / closed PRs). A
    /// finished PR has no triage verb, so this carries only what still applies to
    /// it: opening, copying, and — for a PR closed WITHOUT merging — reopening it on
    /// GitHub (a merged PR can't be reopened).
    @ViewBuilder
    private func doneRowContextMenu(for pr: PRSnapshot) -> some View {
        Button { handleTriageAction(.openInBrowser, on: pr) } label: {
            Label(openActionLabel, systemImage: openActionSymbol)
        }
        if settings.prOpenTarget == .linear {
            Button { handleTriageAction(.openOnGitHub, on: pr) } label: {
                Label("Open on GitHub", systemImage: "arrow.up.right.square")
            }
        }

        Divider()

        Button { handleTriageAction(.copyLink, on: pr) } label: {
            Label("Copy Link", systemImage: "link")
        }
        if !pr.headRefName.isEmpty {
            Button { handleTriageAction(.copyBranch, on: pr) } label: {
                Label("Copy Branch Name", systemImage: "doc.on.doc")
            }
        }

        if pr.closed && !pr.merged {
            Divider()
            Button { handleTriageAction(.reopen, on: pr) } label: {
                Label("Reopen PR", systemImage: "arrow.uturn.backward.circle")
            }
            .disabled(!settings.writeActionsEnabled)
        }
    }

    /// The hover-only trailing action pill drawn as an `.overlay` on top of a
    /// deck row's full-width title. Contains "Later" (always) plus "Merge" (only
    /// on ready-to-merge rows) so the two never overlap — on ready rows the
    /// in-flow Merge is hidden while hovered and re-drawn here beside Later.
    ///
    /// There is NO separate leading gradient block: the row content itself is
    /// alpha-masked to fade to transparent under this pill (see the `.mask` in
    /// `deckRow`), so the title dissolves smoothly beneath the buttons with no
    /// colored seam. The pill keeps a subtle `.regularMaterial` capsule for its
    /// OWN label legibility over whatever title remains behind it.
    @ViewBuilder
    private func hoverActionsCluster(for pr: PRSnapshot) -> some View {
        // Compact fixed height for the pill so it matches the button capsule —
        // NOT the full row+divider height — and stays vertically centered within
        // the row content, never bleeding into neighbours.
        let clusterHeight: CGFloat = 24
        HStack(spacing: 6) {
            LaterButton(onPostpone: { duration in postpone(pr, for: duration) })

            // On ready rows, re-draw Merge here beside Later so both actions
            // share the hover background and Later never covers Merge.
            if pr.readyToMerge {
                MergeButton(
                    writeActionsEnabled: settings.writeActionsEnabled,
                    onMerge: { dispatchVerb(.merge(pr)) }
                )
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 6)
        // Fixed compact height keeps the capsule on its own row; `.center`
        // alignment in the enclosing `.overlay(alignment: .trailing)` then centres
        // it vertically within the row content.
        .frame(height: clusterHeight)
        .background(.regularMaterial, in: Capsule())
        .padding(.trailing, 4)
        .fixedSize()
    }

    /// A row in the collapsed "Postponed" section. Reuses the shared
    /// `LeadingColumn` + `RowMetrics` so it aligns with every other section, shows
    /// a relative "wakes in 3h" / "wakes tomorrow" label derived from the wake
    /// date, and a Resume button that unsnoozes the PR (returning it to its normal
    /// group immediately). Clicking the row body opens the PR in the browser, like
    /// the deck rows. Rendered inside the SAME single scroll region — no nested
    /// ScrollView — preserving the crash-safe height architecture.
    private func postponedRow(pr: PRSnapshot, index: Int) -> some View {
        let m = metrics
        let isFocused = index == selectedIndex
        let wake = manager.snoozeStore.wakeTime(nodeId: pr.nodeId)
        return Button {
            handleRowClick(pr: pr, index: index)
        } label: {
            HStack(alignment: .top, spacing: m.rowHStackSpacing) {
                LeadingColumn(metrics: m, isUnread: false) {
                    Image(systemName: "moon.zzz")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Postponed")
                }

                VStack(alignment: .leading, spacing: m.titleMetadataSpacing) {
                    Text(pr.title)
                        .font(.callout)
                        .lineLimit(m.titleLineLimit)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        Text(verbatim: pr.author.isEmpty
                             ? "\(pr.repoFullName) #\(pr.number)"
                             : "\(pr.repoFullName) #\(pr.number) · \(pr.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let wake {
                            Text(humanizedWake(from: wake))
                                .font(.caption2)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color(nsColor: .systemIndigo).opacity(0.18),
                                            in: RoundedRectangle(cornerRadius: 3))
                                .foregroundStyle(Color(nsColor: .systemIndigo))
                                .accessibilityLabel(humanizedWake(from: wake))
                        }
                    }
                }

                Spacer(minLength: 4)

                ResumeButton(onResume: { resume(pr) })
            }
            .opacity(0.85)
            // Hover selects the row — shared with keyboard focus — so hover-then-S
            // resumes the pointed row, matching the deck rows. Frozen while peeking.
            .onHover { hovering in
                guard hovering, !showPeek, !isScrolling else { return }
                selectedIssueIndex = nil
                selectedIndex = index
            }
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.vertical, m.rowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isFocused ? Color.accentColor.opacity(0.22) : .clear)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isFocused ? Color.accentColor : Color.clear)
                    .frame(width: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Same menu as the deck rows; `rowContextMenu` swaps Later for Resume on a
        // postponed PR.
        .contextMenu { rowContextMenu(for: pr) }
    }

    /// A row in the collapsed "Done" section (recently merged / closed PRs). These
    /// are DISPLAY-ONLY: no keyboard focus (they are not in the `orderedPRs` index
    /// space), no unread dot, and NO hover action cluster — a finished PR has no
    /// Merge / Later action. Reuses the shared `LeadingColumn` + `RowMetrics` so it
    /// aligns with every other section, shows the purple merged / grey closed status
    /// icon in the leading slot, and opens the PR in the browser on click. Its
    /// right-click menu (`doneRowContextMenu`) offers open / copy, plus Reopen for a
    /// PR closed without merging. Rendered inside the SAME single scroll region — no
    /// nested ScrollView.
    private func doneRow(pr: PRSnapshot) -> some View {
        let m = metrics
        return Button {
            manager.openPR(pr)
        } label: {
            HStack(alignment: .top, spacing: m.rowHStackSpacing) {
                LeadingColumn(metrics: m, isUnread: false) {
                    doneStatusIcon(for: pr)
                }

                VStack(alignment: .leading, spacing: m.titleMetadataSpacing) {
                    Text(pr.title)
                        .font(.callout)
                        .lineLimit(m.titleLineLimit)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        Text(verbatim: pr.author.isEmpty
                             ? "\(pr.repoFullName) #\(pr.number)"
                             : "\(pr.repoFullName) #\(pr.number) · \(pr.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        DoneBadge(pr: pr)
                        if settings.selectedTab == .forMe {
                            ReviewSourceBadge(pr: pr, myLogin: settings.githubUsername)
                        }
                    }
                }

                Spacer(minLength: 4)
            }
            // Finished PRs read as lower priority — mute the whole row.
            .opacity(0.7)
            .padding(.horizontal, RowMetrics.horizontalPadding)
            .padding(.vertical, m.rowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { doneRowContextMenu(for: pr) }
    }

    /// A mouse click focuses the row and — unless multi-select is active —
    /// opens the PR in the browser, matching the other row lists. In
    /// multi-select mode a click toggles membership instead of opening.
    /// Keyboard J/K only moves focus (never opens); that path never calls this.
    private func handleRowClick(pr: PRSnapshot, index: Int) {
        selectedIndex = index
        if multiSelectMode {
            if selectedPRs.contains(pr.nodeId) {
                selectedPRs.remove(pr.nodeId)
            } else {
                selectedPRs.insert(pr.nodeId)
            }
        } else {
            manager.openPR(pr)
        }
    }

    // MARK: - Draft icon

    /// Muted grey draft glyph shown in the leading status-icon slot for draft PRs,
    /// in place of the CI-status icon. Framed by `LeadingColumn` to the shared
    /// `leadingIconSize`, so alignment with non-draft rows is unchanged.
    private var draftIcon: some View {
        Image(systemName: "pencil.circle")
            .foregroundStyle(.secondary)
            .accessibilityLabel("Draft")
    }

    // MARK: - Done status icon (merged = purple, closed = grey)

    /// Leading status icon for a completed PR, OVERRIDING the CI icon:
    ///   - merged (`pr.merged == true`)   → purple filled circle with the merge glyph ("Merged")
    ///   - closed-not-merged (`closed && !merged`) → muted grey `xmark.circle`
    ///     ("Closed").
    /// Falls back to the CI icon for anything unexpected (should not occur in the
    /// Done set, which only contains merged/closed PRs).
    @ViewBuilder
    private func doneStatusIcon(for pr: PRSnapshot) -> some View {
        if pr.merged {
            // Same filled-circle silhouette as the CI tick (`checkmark.circle.fill`):
            // SF Symbols has no merge-in-a-circle, so a purple disc carries the glyph.
            Image(systemName: "circle.fill")
                .foregroundStyle(Color(red: 0.51, green: 0.28, blue: 0.80))
                .overlay(
                    Image(systemName: "arrow.triangle.merge")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                )
                .scaleEffect(1.1)
                .accessibilityLabel("Merged")
        } else if pr.closed {
            Image(systemName: "xmark.circle")
                .foregroundStyle(.secondary)
                .accessibilityLabel("Closed")
        } else {
            ciIcon(for: pr.ciStatus)
        }
    }

    // MARK: - CI icon (accessibilityLabel on every state)

    @ViewBuilder
    private func ciIcon(for ciStatus: CIStatus) -> some View {
        switch ciStatus {
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("CI passed")
        case .failure:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel("CI failed")
        case .error:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityLabel("CI error")
        case .pending:
            Image(systemName: "clock.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("CI pending")
        case .unknown:
            Image(systemName: "circle.dashed")
                .foregroundStyle(.secondary)
                .accessibilityLabel("CI status unknown")
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        HStack {
            Spacer()
            VStack(spacing: 6) {
                Image(systemName: "tray")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("Queue clear")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 20)
            Spacer()
        }
    }

    // MARK: - Focused PR

    /// Tells the footer legend what kind of row is focused. Called from selection changes
    /// only (never from `body`), so it costs one `focusedPR` lookup per keypress.
    private func publishKeyFocus() {
        var state = KeyFocusState()
        let pr = focusedPR
        if selectedIssueIndex != nil {
            state.kind = .issue
        } else if let pr {
            state.kind = .pr
            state.prReadyToMerge = pr.readyToMerge
            state.prHasPreview = !(pr.vercelPreviewUrl ?? "").isEmpty
        }
        if manager.keyFocus.deck != state { manager.keyFocus.deck = state }
        manager.prioritizeAmpThread(for: pr)
    }

    private var focusedPR: PRSnapshot? {
        // Focus is on an Inbox issue row: no PR is focused, so every PR verb no-ops.
        guard selectedIssueIndex == nil else { return nil }
        // Merged / Closed rows are display-only: no keyboard stops, so no PR verb may act.
        guard finishedMode == nil else { return nil }
        let ordered = orderedPRs
        guard selectedIndex < ordered.count else { return nil }
        return ordered[selectedIndex]
    }

    // MARK: - Keyboard triage

    /// Returns true when the event matches the user-configured binding for the
    /// given shortcut — both the base key (ignoring modifiers) AND the masked
    /// modifier set must match. A bare binding (empty modifier set) matches
    /// only when no relevant modifiers are held; a modified binding matches
    /// only with exactly those modifiers held.
    private func shortcutMatches(_ shortcut: InAppShortcut, event: NSEvent) -> Bool {
        inAppShortcutMatches(shortcut, event: event, settings: settings)
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Esc closes an active search first — before it would close the popover.
        // (Reached only when focus is on the deck; while the search field itself is
        // focused, its own onExitCommand handles Esc.)
        if event.keyCode == 53, manager.searchActive {   // Esc
            manager.closeSearch()
            return nil
        }

        // Focus is on an Inbox issue row: its own verbs first. Navigation (J/K/arrows)
        // and everything else fall through to the shared handling below; PR verbs then
        // no-op because `focusedPR` is nil.
        if let index = selectedIssueIndex {
            let issues = inboxIssuesShown
            if index < issues.count {
                let issue = issues[index]
                let store = manager.issueStore
                if event.keyCode == 36 { manager.openIssue(issue); return nil }   // Return
                if shortcutMatches(.markSeen, event: event) { manager.markIssueSeen(issue); return nil }
                if shortcutMatches(.dismiss, event: event) { store.archive(issue); return nil }
                if shortcutMatches(.toggleMute, event: event) { store.toggleMute(issue.nodeId); return nil }
                if shortcutMatches(.copyLink, event: event) { IssueRowView.copyLink(issue); return nil }
                if shortcutMatches(.runPrompt, event: event), hoveredGroup.group == nil {
                    manager.promptPickerTarget = PromptTarget(issues: [issue])
                    return nil
                }
            }
        }

        // Return opens the selected PR in the browser — regardless of whether the
        // peek card is open (focusedPR stays in sync with the card as you step).
        // Exception: on a COLLAPSED stack's representative row, Return expands the
        // stack (matching the click-to-disclose behavior) rather than opening the base.
        if event.keyCode == 36 {   // Return
            if let pr = focusedPR {
                if let stack = stackIndex.stack(containing: pr.nodeId),
                   !isStackExpanded(stack.id) {
                    stackExpansionBinding(for: stack.id).wrappedValue = true
                } else {
                    handleTriageAction(.openInBrowser, on: pr)
                }
            }
            return nil
        }

        // While the peek overlay is showing: J/K/arrows step through PRs and update
        // the card in place; Space (the key that opened it) or Esc closes it. Other
        // keys are swallowed so deck verbs don't fire behind the card.
        if showPeek {
            if shortcutMatches(.navigateDown, event: event) || chars == "\u{F701}" {
                moveDown(); manager.peekPR = focusedPR; return nil
            }
            if shortcutMatches(.navigateUp, event: event) || chars == "\u{F700}" {
                moveUp(); manager.peekPR = focusedPR; return nil
            }
            if shortcutMatches(.peek, event: event) {   // configured peek key closes peek
                manager.peekPR = nil; return nil
            }
            if shortcutMatches(.openPreview, event: event) {
                if let pr = focusedPR { openPreview(pr) }
                return nil
            }
            if shortcutMatches(.openAgentSession, event: event) {
                if let pr = focusedPR { handleTriageAction(.openAgentSession, on: pr) }
                return nil
            }
            if event.keyCode == 53 { manager.peekPR = nil; return nil }   // Esc
            return event
        }

        // Navigation (also accepts raw arrow keys).
        // Arrow-key fallbacks apply only when no relevant modifiers are held
        // (e.g. ⌘+Arrow must not trigger navigation).
        let noRelevantMods = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .intersection(ShortcutBinding.relevantModifierMask)
            .isEmpty
        if shortcutMatches(.navigateDown, event: event) || (chars == "\u{F701}" && noRelevantMods) {
            moveDown()
            return nil
        }
        if shortcutMatches(.navigateUp, event: event) || (chars == "\u{F700}" && noRelevantMods) {
            // In search, moving up from the first row returns focus to the search
            // field (it sits directly above the results). Bumping the token makes
            // MenuBarView refocus the field; the Down arrow there brings you back.
            if searchActive, selectedIndex == 0 {
                manager.searchFocusToken &+= 1
                return nil
            }
            moveUp()
            return nil
        }

        // Peek (glance + files). Modifier check is inside shortcutMatches.
        if shortcutMatches(.peek, event: event) {
            if let pr = focusedPR {
                manager.peekPR = pr
                TelemetryService.shared.recordTriageInteraction("diff_preview")
            }
            return nil
        }

        // Undo — default ⌘Z; modifier requirement lives in the stored binding.
        if shortcutMatches(.undo, event: event) {
            undoLast()
            TelemetryService.shared.recordTriageInteraction("undo")
            return nil
        }

        // Write verb (gated by writeActionsEnabled). Approve, Request Changes,
        // Convert to Draft and Close / Reopen are row-context-menu only (no key —
        // Close in particular is too destructive for a bare key). Merge only PERFORMS when
        // the PR is actually mergeable (`readyToMerge` — same condition that shows
        // the inline Merge button); on any other PR, instead of a silent no-op we
        // surface a toast explaining why it can't be merged, so M never feels dead.
        if shortcutMatches(.merge, event: event) {
            if let pr = focusedPR {
                if pr.readyToMerge {
                    dispatchVerb(.merge(pr))
                } else if let reason = pr.mergeBlockReason {
                    manager.showInfoToast("Can't merge: \(reason)", symbol: "arrow.triangle.merge")
                }
            }
            return nil
        }

        // Mark Ready for Review — draft-only; silent no-op on non-draft PRs.
        if shortcutMatches(.markReady, event: event) {
            if let pr = focusedPR, pr.isDraft { handleTriageAction(.markReady, on: pr) }
            return nil
        }

        // Refresh the PR list. Works whether or not a row is focused.
        if shortcutMatches(.refresh, event: event) {
            Task { await manager.triggerSingleRefresh() }
            TelemetryService.shared.recordTriageInteraction("refresh")
            return nil
        }

        // Open the PR's Vercel preview deployment. Silent no-op when no preview
        // was detected for the focused row.
        if shortcutMatches(.openPreview, event: event) {
            if let pr = focusedPR { openPreview(pr) }
            return nil
        }

        // Quick "Later" — postpone with the user's configured default duration.
        // On an already-postponed row, the same key resumes it.
        if shortcutMatches(.snooze, event: event) {
            if let pr = focusedPR {
                if manager.snoozeStore.isSnoozed(pr) {
                    resume(pr)
                } else {
                    postpone(pr, for: settings.defaultSnoozeDuration)
                }
            }
            return nil
        }

        // Mark seen.
        if shortcutMatches(.markSeen, event: event) {
            if let pr = focusedPR {
                TelemetryService.shared.recordTriageInteraction("mark_seen")
                Task { await manager.performAction(.markSeen(pr)) }
                pushUndo(label: "Marked seen: \(pr.title)", pr: pr) {}
            }
            return nil
        }

        // Dismiss.
        if shortcutMatches(.dismiss, event: event) {
            if let pr = focusedPR {
                TelemetryService.shared.recordTriageInteraction("dismiss")
                Task { await manager.performAction(.dismiss(pr)) }
                pushUndo(label: "Dismissed \(pr.title)", pr: pr) {}
            }
            return nil
        }

        // Multi-select toggle.
        if shortcutMatches(.multiSelectToggle, event: event) {
            multiSelectMode.toggle()
            TelemetryService.shared.recordTriageInteraction("multi_select_toggle")
            return nil
        }

        // Toggle draft visibility.
        if shortcutMatches(.toggleDrafts, event: event) {
            settings.showDrafts.toggle()
            TelemetryService.shared.recordTriageInteraction("toggle_drafts")
            return nil
        }

        // Toggle Inbox mute / move-up on the focused PR.
        if shortcutMatches(.toggleMute, event: event) {
            if let pr = focusedPR { handleTriageAction(.toggleMute, on: pr) }
            return nil
        }

        // Copy the focused PR's link (C) or head branch name (⇧C) to the clipboard.
        if shortcutMatches(.copyLink, event: event) {
            if let pr = focusedPR { copyLink(pr) }
            return nil
        }
        if shortcutMatches(.copyBranch, event: event) {
            if let pr = focusedPR { copyBranch(pr) }
            return nil
        }

        // Pin / unpin the focused PR (floats it to the top of its group).
        if shortcutMatches(.togglePin, event: event) {
            if let pr = focusedPR { handleTriageAction(.togglePin, on: pr) }
            return nil
        }

        // Opening is always scoped to the focused PR, even when a group header is hovered.
        if shortcutMatches(.openAgentSession, event: event) {
            if let pr = focusedPR { handleTriageAction(.openAgentSession, on: pr) }
            return nil
        }

        // Open the prompt-template picker for the focused PR (start an agent session).
        if shortcutMatches(.runPrompt, event: event) {
            // Pointer over a stack or section header → run on that whole group, like its right-click menu.
            if let group = hoveredGroup.group, let first = group.members.first {
                manager.promptPickerTarget = promptTarget(for: first, members: group.members, wholeStack: true, isGroup: group.isGroup)
            } else if let pr = focusedPR {
                handleTriageAction(.runPrompt, on: pr)
            }
            return nil
        }

        // Open the comment picker for the focused PR (post a canned comment).
        if shortcutMatches(.addComment, event: event) {
            if let pr = focusedPR { handleTriageAction(.addComment, on: pr) }
            return nil
        }

        // Open the in-app search field. `openSearch` also requests keyboard focus
        // on the field (via a focus token) so pressing it again while search is
        // already open re-focuses the field for editing.
        if shortcutMatches(.search, event: event) {
            manager.openSearch()
            TelemetryService.shared.recordTriageInteraction("search_open")
            return nil
        }

        return event
    }

    /// Display order is: role-section PRs, the Inbox issue rows, then (expanded) Muted PRs.
    /// `orderedPRs` holds the first and last in that order, so the issue rows sit at
    /// `issueBoundary` — the index where the Muted PRs (if any) begin.
    private var issueBoundary: Int {
        guard inboxMode else { return orderedPRs.count }
        let mutedShown = settings.collapsedSections.contains(.muted) ? sortedForDisplay(mutedPRs).count : 0
        return orderedPRs.count - mutedShown
    }

    private func moveDown() {
        let issues = inboxIssuesShown
        if let i = selectedIssueIndex {
            if i + 1 < issues.count {
                selectedIssueIndex = i + 1
            } else if issueBoundary < orderedPRs.count {
                // Past the last issue: continue into the Muted PRs below.
                selectedIssueIndex = nil
                selectedIndex = issueBoundary
            }
            return
        }
        let count = orderedPRs.count
        if !issues.isEmpty, selectedIndex >= issueBoundary - 1, selectedIndex < issueBoundary || count == 0 {
            // Past the last role PR: step onto the first issue row.
            selectedIssueIndex = 0
            return
        }
        guard count > 0 else { return }
        selectedIndex = min(selectedIndex + 1, count - 1)
    }

    private func moveUp() {
        let issues = inboxIssuesShown
        if let i = selectedIssueIndex {
            if i > 0 {
                selectedIssueIndex = i - 1
            } else if issueBoundary > 0 {
                // Above the first issue: back onto the last role PR.
                selectedIssueIndex = nil
                selectedIndex = issueBoundary - 1
            }
            return
        }
        guard !orderedPRs.isEmpty else { return }
        if !issues.isEmpty, selectedIndex == issueBoundary, issueBoundary < orderedPRs.count {
            // First Muted PR: back up onto the last issue row.
            selectedIssueIndex = issues.count - 1
            return
        }
        selectedIndex = max(selectedIndex - 1, 0)
    }

    // MARK: - Verb dispatch

    private func dispatchVerb(_ action: WriteAction) {
        guard settings.writeActionsEnabled else {
            presentWriteActionsDisabledAlert()
            return
        }
        // Require confirmation for write actions via an app-modal NSAlert.
        // A SwiftUI `.confirmationDialog` inside the MenuBarExtra popover dismisses
        // the popover before the action fires, so the merge/approve never happens
        // ("closes instead of merges"). NSAlert is app-modal and independent of the
        // popover's lifecycle, so the action reliably runs.
        let copy = confirmCopy(for: action)
        let alert = NSAlert()
        alert.messageText = copy.message
        alert.informativeText = "This performs the action on GitHub."
        alert.alertStyle = .warning
        alert.addButton(withTitle: copy.button)   // default — Return
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await manager.performAction(action) }
    }

    /// The guidance alert every GitHub write verb shows while write actions are off.
    private func presentWriteActionsDisabledAlert() {
        let alert = NSAlert()
        alert.messageText = "Write Actions Disabled"
        alert.informativeText = "Enable \"Write Actions\" in Settings to approve, merge, request changes, close, reopen, comment, or change a PR's draft state."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Triage action from context menu

    /// Context-menu label for the open action, tracking the configured target so
    /// right-click reads "Open in Linear" instead of "Open in Browser" under Linear.
    private var openActionLabel: String {
        settings.prOpenTarget == .linear ? "Open in Linear" : "Open in Browser"
    }

    /// Matching SF Symbol for the open action's target.
    private var openActionSymbol: String {
        settings.prOpenTarget == .linear ? "arrow.up.forward.app" : "safari"
    }

    private func handleTriageAction(_ action: TriageAction, on pr: PRSnapshot) {
        switch action {
        case .approve:
            dispatchVerb(.approve(pr))
        case .merge:
            dispatchVerb(.merge(pr))
        case .requestChanges:
            dispatchVerb(.requestChanges(pr))
        case .markReady:
            markReady(pr)
        case .convertToDraft:
            convertToDraft(pr)
        case .close:
            dispatchVerb(.close(pr))
        case .reopen:
            dispatchVerb(.reopen(pr))
        case .snooze(let duration):
            postpone(pr, for: duration)
        case .resume:
            resume(pr)
        case .markSeen:
            Task { await manager.performAction(.markSeen(pr)) }
            pushUndo(label: "Marked seen: \(pr.title)", pr: pr) {}
        case .dismiss:
            Task { await manager.performAction(.dismiss(pr)) }
            pushUndo(label: "Dismissed \(pr.title)", pr: pr) {}
        case .viewDiff:
            manager.peekPR = pr
            TelemetryService.shared.recordTriageInteraction("diff_preview")
        case .openInBrowser:
            manager.openPR(pr)
        case .openOnGitHub:
            openOnGitHub(pr)
        case .openPreview:
            openPreview(pr)
        case .copyLink:
            copyLink(pr)
        case .copyBranch:
            copyBranch(pr)
        case .openAgentSession:
            manager.openAgentSession(for: pr)
        case .addComment:
            guard settings.writeActionsEnabled else {
                presentWriteActionsDisabledAlert()
                return
            }
            manager.commentPickerTarget = pr
        case .runPrompt:
            // The focused PR alone, even when stacked; Tab in the picker widens it to the
            // whole stack. Hovering a stack/section header (see `handleKeyDown`) or its
            // menu runs on the whole group instead.
            manager.promptPickerTarget = promptTarget(for: pr, wholeStack: false)
        case .togglePin:
            // Stack-aware: pinning any member pins the WHOLE stack so they stay
            // together and float to Pinned as one unit (and unpin together).
            let members = stackMembers(of: pr)
            // Capture each member's prior pin state so undo restores it exactly — a
            // member that was already pinned before this action (e.g. a freshly-polled
            // child of an already-pinned stack) must stay pinned on undo, not be cleared.
            let priorPinned = Dictionary(uniqueKeysWithValues: members.map { ($0.nodeId, isPinned($0)) })
            let nowPinned = manager.togglePin(pr)
            for member in members where member.nodeId != pr.nodeId {
                manager.setPinned(nowPinned, for: member)
            }
            TelemetryService.shared.recordTriageInteraction(nowPinned ? "pin" : "unpin")
            let label: String = members.count > 1
                ? (nowPinned ? "Pinned stack (\(members.count))" : "Unpinned stack (\(members.count))")
                : (nowPinned ? "Pinned: \(pr.title)" : "Unpinned: \(pr.title)")
            pushUndo(label: label, pr: pr) {
                for member in members { manager.setPinned(priorPinned[member.nodeId] ?? false, for: member) }
            }
        case .toggleMute:
            let prevOverride = manager.inboxMuteOverride(for: pr)
            let nowMuted = manager.toggleInboxMute(pr)
            TelemetryService.shared.recordTriageInteraction(nowMuted ? "inbox_mute" : "inbox_unmute")
            pushUndo(label: nowMuted ? "Muted: \(pr.title)" : "Moved up: \(pr.title)", pr: pr) {
                manager.setInboxMuteOverride(prevOverride, for: pr)
            }
        }
    }

    /// Opens the PR's Vercel preview deployment in the browser. Silent no-op when
    /// the PR has no detected preview URL — matches how M/S no-op when inapplicable.
    private func openPreview(_ pr: PRSnapshot) {
        guard let preview = pr.vercelPreviewUrl, let url = URL(string: preview) else { return }
        TelemetryService.shared.recordTriageInteraction("open_preview")
        NSWorkspace.shared.open(url)
    }

    /// Copies the PR's head branch name to the system clipboard and confirms with a
    /// toast. Silent no-op when the branch name is unknown (empty `headRefName`) —
    /// matches how the other verbs no-op when inapplicable.
    private func copyBranch(_ pr: PRSnapshot) {
        let branch = pr.headRefName
        guard !branch.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(branch, forType: .string)
        TelemetryService.shared.recordTriageInteraction("copy_branch")
        manager.showInfoToast("Copied branch: \(branch)", symbol: "doc.on.doc")
    }

    /// Copies a section's PRs to the clipboard as a Markdown list (`PRListExport`) —
    /// URL, CI, review, draft/conflict/thread flags per PR — ready to paste into an
    /// agent. Includes collapsed stack members, which the section always carries.
    private func copyPRList(heading: String, prs listPRs: [PRSnapshot]) {
        guard !listPRs.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(PRListExport.markdown(prs: listPRs), forType: .string)
        TelemetryService.shared.recordTriageInteraction("copy_pr_list")
        let noun = listPRs.count == 1 ? "PR" : "PRs"
        manager.showInfoToast("Copied \(listPRs.count) \(noun): \(heading)", symbol: "doc.on.doc")
    }

    /// Header copy button, revealed while the header is hovered. Kept in the layout
    /// (opacity, not removal) so hovering doesn't shift the header's contents.
    private func copyListButton(heading: String, prs listPRs: [PRSnapshot], visible: Bool) -> some View {
        Button {
            copyPRList(heading: heading, prs: listPRs)
        } label: {
            Image(systemName: "doc.on.doc")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Copy \(listPRs.count == 1 ? "this PR" : "these \(listPRs.count) PRs") as a Markdown list")
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
    }

    @ViewBuilder
    private func copyListMenuItem(heading: String, prs listPRs: [PRSnapshot]) -> some View {
        Button("Copy PR List (\(listPRs.count))") {
            copyPRList(heading: heading, prs: listPRs)
        }
    }

    /// Copies the PR's GitHub URL to the system clipboard and confirms with a toast.
    /// Always the GitHub page (`htmlUrl`), whatever the configured open target, so
    /// the copied link works for anyone it is pasted to. Silent no-op when empty.
    private func copyLink(_ pr: PRSnapshot) {
        let link = pr.htmlUrl
        guard !link.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
        TelemetryService.shared.recordTriageInteraction("copy_link")
        manager.showInfoToast("Copied link: \(pr.repoFullName) #\(pr.number)", symbol: "link")
    }

    /// Opens the PR's GitHub page directly, bypassing the configured open target —
    /// the way back to GitHub when the primary open action is "Open in Linear".
    private func openOnGitHub(_ pr: PRSnapshot) {
        guard let url = URL(string: pr.htmlUrl) else { return }
        TelemetryService.shared.recordTriageInteraction("open_in_browser")
        NSWorkspace.shared.open(url)
    }

    /// Marks a draft PR as ready for review — fires immediately (no NSAlert confirm),
    /// gated by `settings.writeActionsEnabled` and `pr.isDraft`.
    /// Shows the write-actions disabled guidance alert when write actions are off.
    /// Shows a plain confirmation toast — non-undoable, since an undo would be a
    /// second GitHub write (Convert to Draft is offered in the row menu instead).
    private func markReady(_ pr: PRSnapshot) {
        guard pr.isDraft else { return }
        guard settings.writeActionsEnabled else {
            presentWriteActionsDisabledAlert()
            return
        }
        TelemetryService.shared.recordTriageInteraction("mark_ready")
        Task { await manager.performAction(.markReady(pr)) }
        // Plain confirmation toast — empty undo closure (see doc comment).
        pushUndo(label: "Marked ready: \(pr.title)", pr: pr) {}
    }

    /// Converts an open, non-draft PR back to a draft — the inverse of `markReady`,
    /// and like it fires immediately (no NSAlert confirm: Mark Ready reverses it),
    /// gated by `settings.writeActionsEnabled`. Plain confirmation toast,
    /// non-undoable for the same reason as `markReady`.
    private func convertToDraft(_ pr: PRSnapshot) {
        guard !pr.isDraft, !pr.closed, !pr.merged else { return }
        guard settings.writeActionsEnabled else {
            presentWriteActionsDisabledAlert()
            return
        }
        TelemetryService.shared.recordTriageInteraction("convert_to_draft")
        Task { await manager.performAction(.convertToDraft(pr)) }
        pushUndo(label: "Converted to draft: \(pr.title)", pr: pr) {}
    }

    // MARK: - Undo

    private func pushUndo(label: String, pr: PRSnapshot, undoFn: @escaping () -> Void) {
        let entry = UndoEntry(label: label, pr: pr, undo: undoFn)
        withAnimation { manager.undoEntries.append(entry) }
        // Auto-dismiss after 8s
        let id = entry.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            withAnimation { manager.undoEntries.removeAll { $0.id == id } }
        }
    }

    private func undoLast() {
        guard let last = manager.undoEntries.last else { return }
        last.undo()
        withAnimation { manager.undoEntries.removeLast() }
    }

    // MARK: - Postpone / Resume

    /// Postpones (snoozes) a PR for the given duration. The PR immediately leaves
    /// its actionability group (excluded from `currentViewPRs`) and moves to the
    /// collapsed "Postponed" section. Pushes an undoable toast that resumes it.
    private func postpone(_ pr: PRSnapshot, for duration: SnoozeDuration) {
        TelemetryService.shared.recordTriageInteraction("snooze")
        // Stack-aware: postponing any member postpones the WHOLE stack — an upper PR
        // can't move forward until the ones below it do, so they park together.
        let members = stackMembers(of: pr)
        // Capture each member's prior wake time so undo restores it exactly: a member
        // already snoozed before this action returns to its own wake time, not woken.
        let priorWake = Dictionary(uniqueKeysWithValues: members.compactMap { member in
            manager.snoozeStore.wakeTime(nodeId: member.nodeId).map { (member.nodeId, $0) }
        })
        let until = Date().addingTimeInterval(duration.interval)
        for member in members {
            Task { await manager.performAction(.snooze(member, until: until)) }
        }
        let label: String = members.count > 1
            ? "Postponed stack (\(members.count)) · \(duration.title)"
            : "Postponed \(pr.title) · \(duration.title)"
        pushUndo(label: label, pr: pr) {
            for member in members {
                if let wake = priorWake[member.nodeId] {
                    Task { await manager.performAction(.snooze(member, until: wake)) }
                } else {
                    Task { await manager.performAction(.unsnooze(member)) }
                }
            }
        }
    }

    /// Resumes (unsnoozes) a postponed PR — it returns to its normal group
    /// immediately. Stack-aware: resuming any member resumes the whole stack.
    private func resume(_ pr: PRSnapshot) {
        TelemetryService.shared.recordTriageInteraction("unsnooze")
        for member in stackMembers(of: pr) {
            Task { await manager.performAction(.unsnooze(member)) }
        }
    }

    /// The full member set of the stack this PR belongs to, or just `[pr]` when it is
    /// standalone. Group actions (pin, postpone) act on the whole stack so members
    /// move together.
    private func stackMembers(of pr: PRSnapshot) -> [PRSnapshot] {
        stackIndex.stack(containing: pr.nodeId)?.members ?? [pr]
    }

    // MARK: - Prompt templates

    /// What a prompt would run on for `pr`: its whole stack, or just the PR. The stack is
    /// resolved at call time, so a menu item always uses the current members.
    private func promptTarget(for pr: PRSnapshot, wholeStack: Bool) -> PromptTarget {
        promptTarget(for: pr, members: stackMembers(of: pr), wholeStack: wholeStack)
    }

    private func promptTarget(for pr: PRSnapshot, members: [PRSnapshot], wholeStack: Bool, isGroup: Bool = false) -> PromptTarget {
        PromptTarget(anchor: pr, members: members.count > 1 ? members : [pr], wholeStack: wholeStack, isGroup: isGroup)
    }

    /// One template in the prompt menu: a button, or a submenu with one entry per harness
    /// when the template runs on several.
    @ViewBuilder
    private func promptTemplateItem(_ template: PromptTemplate, on target: PromptTarget, starred: Bool) -> some View {
        let config = manager.promptStore.config
        let harnesses = PromptEngine.runnableHarnesses(template, config: config)
        if harnesses.count > 1 {
            Menu {
                ForEach(harnesses, id: \.self) { key in
                    Button(config.harnesses[key]?.label ?? key) {
                        manager.runPromptTemplate(template.resolved(for: key), on: target)
                    }
                }
            } label: {
                if starred { Label(template.name, systemImage: "star.fill") } else { Text(template.name) }
            }
        } else {
            Button {
                manager.runPromptTemplate(template, on: target)
            } label: {
                if starred { Label(template.name, systemImage: "star.fill") } else { Text(template.name) }
            }
        }
    }

    /// Submenu of prompt templates for `pr` at one scope: templates whose `when:` fits the
    /// target's state first (starred), then the rest, then the picker for a free prompt.
    @ViewBuilder
    private func promptMenu(for pr: PRSnapshot, members: [PRSnapshot], wholeStack: Bool, isGroup: Bool = false, title: String) -> some View {
        let target = promptTarget(for: pr, members: members, wholeStack: wholeStack, isGroup: isGroup)
        let config = manager.promptStore.config
        let ranked = PromptState.ordered(manager.promptStore.templates.filter { $0.subject.covers(.prs) },
                                         active: target.state(myLogin: settings.githubUsername),
                                         canRun: { PromptEngine.blockingErrors($0, config: config).isEmpty })
        let suggested = ranked.filter { $0.reason != nil }
        let others = ranked.filter { $0.reason == nil }
        Menu {
            ForEach(suggested, id: \.template.fileName) { entry in
                promptTemplateItem(entry.template, on: target, starred: true)
            }
            if !suggested.isEmpty && !others.isEmpty { Divider() }
            ForEach(others, id: \.template.fileName) { entry in
                promptTemplateItem(entry.template, on: target, starred: false)
            }
            if !ranked.isEmpty { Divider() }
            Button("Search / Custom Prompt…") {
                manager.promptPickerTarget = target
            }
        } label: {
            Label(title, systemImage: "terminal")
        }
    }

    // MARK: - Comment templates

    /// Submenu of canned comments scoped to `pr`'s repo (suggested ones starred first), then
    /// the picker for a free-typed comment. Disabled while write actions are off, like the
    /// other GitHub write verbs.
    @ViewBuilder
    private func commentMenu(for pr: PRSnapshot) -> some View {
        let ranked = CommentEngine.ordered(manager.commentStore.templates, repo: pr.repoFullName,
                                           active: PromptState.active(pr: pr, myLogin: settings.githubUsername))
        Menu {
            ForEach(ranked, id: \.template.fileName) { entry in
                Button {
                    confirmAndPostComment(entry.template, on: pr)
                } label: {
                    if entry.reason != nil { Label(entry.template.name, systemImage: "star.fill") } else { Text(entry.template.name) }
                }
            }
            if !ranked.isEmpty { Divider() }
            Button("Search / Custom Comment…") { handleTriageAction(.addComment, on: pr) }
        } label: {
            Label("Comment", systemImage: "text.bubble")
        }
        .disabled(!settings.writeActionsEnabled)
    }

    /// The Comment submenu skips the picker's preview, so confirm the exact rendered text
    /// first: one mis-click must not publish a comment that can start an agent run.
    private func confirmAndPostComment(_ template: CommentTemplate, on pr: PRSnapshot) {
        let text: String
        do { text = try CommentEngine.render(template, for: pr) } catch {
            manager.showInfoToast(error.localizedDescription, symbol: "exclamationmark.triangle", seconds: 8)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Post “\(template.name)” on #\(pr.number)?"
        alert.informativeText = text
        alert.addButton(withTitle: "Post Comment")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manager.postComment(text, label: template.name, on: pr)
    }

    // MARK: - Confirmation copy

    private func confirmCopy(for action: WriteAction) -> (message: String, button: String) {
        switch action {
        case .approve(let pr):        return ("Approve \"\(pr.title)\"?", "Approve")
        case .merge(let pr):          return ("Merge \"\(pr.title)\"?", "Merge")
        case .requestChanges(let pr): return ("Request changes on \"\(pr.title)\"?", "Request Changes")
        case .close(let pr):          return ("Close \"\(pr.title)\" without merging?", "Close PR")
        case .reopen(let pr):         return ("Reopen \"\(pr.title)\"?", "Reopen PR")
        default:                      return ("Perform this action?", "Confirm")
        }
    }

    // MARK: - Multi-select bulk verbs

    /// Returns the PRs currently in the multi-select set, in display order.
    private var selectedPRList: [PRSnapshot] {
        prs.filter { selectedPRs.contains($0.nodeId) }
    }
}

// MARK: - MergeButton

/// Compact inline "Merge" button rendered on the trailing side of a
/// ready-to-merge PR row. It has its own borderless hit area so a tap never
/// triggers the row's click-to-open; the
/// `onMerge` closure routes through the SAME write-action confirm path used by
/// the `M` keyboard verb / row context menu (`dispatchVerb(.merge)` →
/// confirmation dialog → `performAction(.merge)`).
///
/// When write actions are disabled the button stays visible (discoverable) and
/// tapping it surfaces the "enable write actions" guidance via the shared
/// dispatch path; a `.help` tooltip states the same up front.
struct MergeButton: View {
    let writeActionsEnabled: Bool
    let onMerge: () -> Void

    var body: some View {
        Button(action: onMerge) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.merge")
                    .font(.caption2)
                Text("Merge")
                    .font(.caption)
                    .fontWeight(.medium)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Color(nsColor: .systemGreen).opacity(writeActionsEnabled ? 0.18 : 0.10),
                in: Capsule()
            )
            .foregroundStyle(
                writeActionsEnabled ? Color(nsColor: .systemGreen) : Color.secondary
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .help(writeActionsEnabled
              ? "Merge this PR"
              : "Enable write actions in Settings to merge")
        .accessibilityLabel("Merge")
    }
}

// MARK: - LaterButton

/// Compact inline "Later" (postpone) control rendered on the trailing side of a
/// deck row. It is a SwiftUI `Menu` styled as a small clock capsule with its OWN
/// borderless hit area, so opening it or picking a duration never triggers the
/// row's click-to-open (same isolation pattern as `MergeButton`). Picking a
/// duration calls `onPostpone`, which snoozes the PR and moves it to the
/// "Postponed" section.
struct LaterButton: View {
    let onPostpone: (SnoozeDuration) -> Void

    var body: some View {
        Menu {
            ForEach(SnoozeDuration.allCases) { duration in
                Button(duration.title) { onPostpone(duration) }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption2)
                Text("Later")
                    .font(.caption)
                    .fontWeight(.medium)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(nsColor: .systemIndigo).opacity(0.15), in: Capsule())
            .foregroundStyle(Color(nsColor: .systemIndigo))
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Postpone this PR for later")
        .accessibilityLabel("Later")
    }
}

// MARK: - ResumeButton

/// Compact inline "Resume" control on a Postponed row. Its own borderless hit
/// area so tapping it never opens the PR; calls `onResume` to unsnooze the PR,
/// returning it to its normal actionability group immediately.
struct ResumeButton: View {
    let onResume: () -> Void

    var body: some View {
        Button(action: onResume) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.caption2)
                Text("Resume")
                    .font(.caption)
                    .fontWeight(.medium)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(nsColor: .systemBlue).opacity(0.15), in: Capsule())
            .foregroundStyle(Color(nsColor: .systemBlue))
            .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .help("Resume now — return this PR to its group")
        .accessibilityLabel("Resume")
    }
}

// MARK: - DraftBadge

/// Compact gray/secondary pill marking a PR as a draft. Rendered on the
/// repo/#number metadata line alongside the trust/feedback/trigger tags, using
/// the same visual style so drafts are obvious while scrolling.
struct DraftBadge: View {
    var body: some View {
        Text("Draft")
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color(nsColor: .secondaryLabelColor).opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.secondary)
            .accessibilityLabel("Draft")
    }
}

// MARK: - ApprovalBadge / ConflictBadge

/// Green approval icon; hover shows "Approved" (or "You approved" when only your own review is in). It
/// answers "has this been approved?" on its own; the row's CI icon, the
/// `ConflictBadge`, and the unresolved-threads count (`FeedbackBadge`) say what is
/// still blocking it — so approved+green, approved+failing CI, approved+conflicts
/// and approved+open threads are all distinguishable at a glance.
struct ApprovalBadge: View {
    let pr: PRSnapshot

    var body: some View {
        switch pr.approvalBadge {
        case .approved:
            IconBadge(icon: "checkmark.seal.fill", label: "Approved", color: Color(nsColor: .systemGreen))
        case .approvedByYou:
            IconBadge(icon: "checkmark.seal", label: "You approved", color: Color(nsColor: .systemGreen))
        case nil:
            EmptyView()
        }
    }
}

/// Orange conflict icon for an open PR GitHub reports as unmergeable. Shown for
/// every role on open PRs (never merged or closed) — a conflict is the reason an
/// approved PR has no Merge button, and it needs a rebase from the author.
struct ConflictBadge: View {
    let pr: PRSnapshot

    var body: some View {
        if pr.hasMergeConflict {
            IconBadge(icon: "exclamationmark.triangle.fill", label: "Merge conflicts",
                      color: Color(nsColor: .systemOrange))
        }
    }
}

/// Text pill for a PR sitting in GitHub's merge queue ("Queued", with the position
/// when known). Auto-merge alone does not count. Such a PR is not
/// `readyToMerge`, so this is what explains why it sits in Waiting with no Merge button.
struct QueuedBadge: View {
    let pr: PRSnapshot

    private var label: String? {
        guard pr.isQueuedForMerge else { return nil }
        if let p = pr.mergeQueuePosition { return "Queued #\(p)" }
        return "Queued"
    }

    var body: some View {
        if let label {
            Text(label)
                .font(.caption2)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color(nsColor: .systemOrange).opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
                .foregroundStyle(Color(nsColor: .systemOrange))
                .help("In the merge queue")
                .accessibilityLabel(label)
        }
    }
}

/// Icon-only tinted pill whose name appears as a hover tooltip (and is the
/// VoiceOver label). Keeps the row's metadata line short — the text pills crowded
/// out the repo name — while the colour + glyph still carry the state.
private struct IconBadge: View {
    let icon: String
    let label: String
    let color: Color

    var body: some View {
        Image(systemName: icon)
            .font(.caption2)
            .fixedSize()
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
            .help(label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

// MARK: - DoneBadge

/// Compact pill marking a completed PR as Merged (purple) or Closed (grey),
/// rendered on the repo/#number metadata line of a Done-section row. Mirrors the
/// leading status icon's color so the row's "merged vs. closed" state reads at a
/// glance without the icon.
struct DoneBadge: View {
    let pr: PRSnapshot

    var body: some View {
        if pr.merged {
            badge(text: "Merged", color: Color(nsColor: .systemPurple))
        } else if pr.closed {
            badge(text: "Closed", color: Color(nsColor: .secondaryLabelColor))
        }
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
            .accessibilityLabel(text)
    }
}

// MARK: - Deck row memoization

/// Value bundle of everything that changes a deck row's rendered appearance.
/// Used as the Equatable key for `EquatableRow` so unchanged rows skip
/// re-rendering when the highlight moves. Settings-derived values are captured
/// as plain values (not read live inside the row) so a change to any of them
/// flips the key and re-renders the row.
private struct DeckRowKey: Equatable {
    let pr: PRSnapshot
    /// The row's position in the flattened `orderedPRs` index space. Part of the
    /// key so a row whose position SHIFTS (poll reorder, section expand/collapse,
    /// snooze/dismiss above it) re-renders and its `.onHover { selectedIndex = index }`
    /// closure recaptures the fresh index. Omitting it let a memoized row keep a
    /// stale captured index, so hovering it highlighted a DIFFERENT row. During pure
    /// hover / J-K nav the composition is stable, so this never triggers extra
    /// re-renders — only real reorders (which must re-render anyway) do.
    let index: Int
    let isFocused: Bool
    let isSelected: Bool
    /// Part of the key so pinning/unpinning re-renders the row (pin glyph + reorder).
    let isPinned: Bool
    let isUnread: Bool
    let reviewSourceVisible: Bool
    let myLogin: String
    let writeActionsEnabled: Bool
    let previewEnabled: Bool
    let showPeek: Bool
    let compact: Bool
    /// The "N/M" stack-position label, or "" when the row isn't a stack member. Part
    /// of the key so a row re-renders when its stack position changes.
    let stackBadge: String
    /// > 0 when this row is the collapsed representative of a stack of that size —
    /// draws the stack glyph + count chip. Part of the key so it re-renders on change.
    let stackCount: Int
    /// `PromptTemplateStore.revision` — the row's context menu lists the templates, so
    /// editing one must re-render rows that are otherwise unchanged.
    let promptRevision: Int
    /// `CommentTemplateStore.revision` — same reason as `promptRevision`, for the Comment menu.
    let commentRevision: Int
    /// The row's whole stack (empty when not stacked). The menu's "Run Prompt on Stack"
    /// puts these snapshots in the prompt and ranks templates on their state, so a change
    /// to ANY member must re-render a memoized row — `pr` alone only covers the anchor.
    let stackMembers: [PRSnapshot]
}

/// Memoizing wrapper: re-evaluates `content()` only when `key` changes. Paired
/// with `.equatable()` at the call site so SwiftUI uses `==` to skip stable rows.
private struct EquatableRow<Content: View>: View, Equatable {
    let key: DeckRowKey
    @ViewBuilder var content: () -> Content
    static func == (lhs: EquatableRow, rhs: EquatableRow) -> Bool { lhs.key == rhs.key }
    var body: some View { content() }
}

// MARK: - FeedbackBadge

/// Compact per-row badge flagging review feedback on a PR. Rendered on the
/// repo/#number metadata line alongside the trust and review-source badges.
///
/// Priority:
///   1. `reviewDecision == .changesRequested` → red "changes" tag (a reviewer
///      formally requested changes — needs your attention).
///   2. else if `unresolvedThreadCount > 0` → an amber "N unresolved" pending tag
///      (open conversations still need a reply/resolution — this PR still needs
///      you). Chosen over the neutral comment badge so open threads stand out
///      within a group.
///   3. else if review activity exists — `reviewState == .changesRequested`
///      (reviews present but no aggregate decision) OR `commentCount > 0` →
///      a subtle secondary comment badge (bubble icon + count, count omitted
///      when 0).
///   4. else → nothing.
struct FeedbackBadge: View {
    let pr: PRSnapshot

    var body: some View {
        if pr.reviewDecision == .changesRequested {
            Text("changes")
                .font(.caption2)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color(nsColor: .systemRed).opacity(0.2), in: RoundedRectangle(cornerRadius: 3))
                .foregroundStyle(Color(nsColor: .systemRed))
                .accessibilityLabel("Changes requested")
        } else if pr.unresolvedThreadCount > 0 {
            // De-emphasized: just the icon + count (no "unresolved" word, no amber
            // pill) so open threads read as a quiet comment indicator.
            HStack(spacing: 2) {
                Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                    .font(.caption2)
                Text("\(pr.unresolvedThreadCount)")
                    .font(.caption2)
            }
            .lineLimit(1)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(pr.unresolvedThreadCount) unresolved conversation\(pr.unresolvedThreadCount == 1 ? "" : "s")")
        } else if pr.reviewState == .changesRequested || pr.commentCount > 0 {
            HStack(spacing: 2) {
                Image(systemName: "bubble.left")
                    .font(.caption2)
                if pr.commentCount > 0 {
                    Text("\(pr.commentCount)")
                        .font(.caption2)
                }
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel(
                pr.commentCount > 0
                    ? "\(pr.commentCount) comment\(pr.commentCount == 1 ? "" : "s")"
                    : "Has review feedback"
            )
        }
    }
}

// MARK: - LinesBadge

/// Compact `+adds −dels` diff-size indicator on the repo/#number metadata line.
/// Green additions and red deletions in monospaced digits let you eyeball which
/// PRs are quick reviews at a glance. Hidden when both counts are zero — that's
/// the "not yet fetched" state (or a genuinely empty diff), and a `+0 −0` badge
/// would be noise either way.
struct LinesBadge: View {
    let pr: PRSnapshot

    var body: some View {
        if pr.linesAdded > 0 || pr.linesDeleted > 0 {
            HStack(spacing: 3) {
                Text("+\(pr.linesAdded)")
                    .foregroundStyle(Color(nsColor: .systemGreen))
                Text("−\(pr.linesDeleted)")
                    .foregroundStyle(Color(nsColor: .systemRed))
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(pr.linesAdded) added, \(pr.linesDeleted) deleted")
        }
    }
}

// MARK: - PreviewBadge

/// Compact indicator shown on the repo/#number metadata line when a Vercel
/// preview deployment was detected for the PR. Cyan globe + "Preview" label,
/// styled like the other row badges. Its presence is the affordance for the
/// open-preview verb; the tooltip renders the live binding glyph so it stays
/// accurate when the user rebinds the shortcut. Hidden entirely when no preview
/// exists.
struct PreviewBadge: View {
    let pr: PRSnapshot
    @ObservedObject var settings: MainlineSettings

    var body: some View {
        if pr.vercelPreviewUrl != nil {
            let glyph = MainlineSettings.glyph(for: settings.shortcutBindings.binding(for: .openPreview))
            Image(systemName: "globe")
                .font(.caption2)
                .foregroundStyle(Color(nsColor: .systemTeal))
                .help("Preview available — press \(glyph) to open")
                .accessibilityLabel("Preview deployment available")
        }
    }
}

// MARK: - ReviewSourceBadge

/// Small badge distinguishing a DIRECT ("you", accent) review request from a
/// TEAM one (team slug, secondary). Rendered on For-me rows next to the
/// repo/#number line. Hidden when the PR is not review-requested.
struct ReviewSourceBadge: View {
    let pr: PRSnapshot
    let myLogin: String

    var body: some View {
        switch pr.reviewRequestSource(myLogin: myLogin) {
        case .direct:
            badge(text: "you", color: Color.accentColor)
        case .team:
            // Prefer showing the team slug; fall back to a generic "team" label.
            badge(text: pr.requestedTeams.first ?? "team", color: Color(nsColor: .secondaryLabelColor))
        case .none:
            EmptyView()
        }
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color)
            .accessibilityLabel(text == "you" ? "Directly requested" : "Team requested: \(text)")
    }
}

// MARK: - KeyCaptureView

/// A zero-size `NSView` that takes first responder and handles `keyDown` directly,
/// giving the triage deck reliable keyboard capture inside the MenuBarExtra popover.
///
/// Why not an `NSEvent` local monitor: a local monitor only fires while the app is
/// active, and clicking the menu bar icon does not activate an accessory app — so
/// J/K/arrows silently did nothing on click-open. A first-responder view receives
/// `keyDown` whenever its window is key (which the popover is, since it hosts
/// interactive controls), independent of app-active state.
///
/// `handler` returns nil when it consumed the key (so it is not passed to `super`).
/// It is refreshed every SwiftUI update via `updateNSView`, so it never captures
/// stale `@State`.
struct KeyCaptureView: NSViewRepresentable {
    let handler: (NSEvent) -> NSEvent?
    /// Called when the popover window resigns key — i.e. the menu bar popover was
    /// closed. Used to dismiss transient overlays (the peek card) so they aren't
    /// still open when the popover is reopened.
    var onDismiss: (() -> Void)? = nil
    /// Search bar open/closed. When it flips to closed the search TextField (and the
    /// field editor holding first responder) is torn down, so the key view must
    /// explicitly reclaim focus or the next keypress (e.g. F) goes nowhere → beep.
    var searchActive: Bool = false

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.handler = handler
        view.onDismiss = onDismiss
        return view
    }

    func updateNSView(_ nsView: KeyView, context: Context) {
        nsView.handler = handler
        nsView.onDismiss = onDismiss
        if nsView.lastSearchActive && !searchActive {
            // Defer: the field is still in the tree during this update pass.
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView, let window = nsView.window else { return }
                window.makeFirstResponder(nsView)
            }
        }
        nsView.lastSearchActive = searchActive
        nsView.reassertFocusIfIdle()
    }

    final class KeyView: NSView {
        var handler: ((NSEvent) -> NSEvent?)?
        var onDismiss: (() -> Void)?
        var lastSearchActive = false
        private var resignObserver: NSObjectProtocol?
        private var becomeKeyObserver: NSObjectProtocol?
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeKeyState()
            guard window != nil else { return }
            takeFocus(attempt: 0)
        }

        /// Fire `onDismiss` when this view's window resigns key (popover closed), and
        /// reclaim first responder when it becomes key again.
        private func observeKeyState() {
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
            if let becomeKeyObserver {
                NotificationCenter.default.removeObserver(becomeKeyObserver)
                self.becomeKeyObserver = nil
            }
            guard let window else { return }
            // Running a prompt / opening a PR hands focus to another app or window
            // (terminal, browser). When the popover window becomes key again, nothing
            // re-ran `viewDidMoveToWindow`, so the first responder stayed stale and
            // J/K/A went nowhere. Reclaim it (only if no real control holds it).
            becomeKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.reclaimOnBecomeKey(attempt: 0)
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.onDismiss?()
            }
        }

        deinit {
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            if let becomeKeyObserver { NotificationCenter.default.removeObserver(becomeKeyObserver) }
        }

        /// Reclaim focus after the window becomes key. SwiftUI may still be tearing
        /// down the picker's field editor on this tick, so retry briefly. A live text
        /// field (search) is left alone: the loop stops when an `NSText` holds focus.
        private func reclaimOnBecomeKey(attempt: Int) {
            guard let window else { return }
            reassertFocusIfIdle()
            if window.firstResponder !== self, attempt < 6,
               !(window.firstResponder is NSText) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.reclaimOnBecomeKey(attempt: attempt + 1)
                }
            }
        }

        /// Reclaim first responder only when nothing meaningful holds it (the window
        /// or its contentView) — so we don't steal focus from a real control, but we
        /// do recover if SwiftUI reset the responder chain on a re-render.
        ///
        /// The search `TextField` shares this popover window, but focusing it makes
        /// the window's field editor (an `NSText`/`NSTextView`) the first responder —
        /// which is none of `nil` / `window` / `contentView`, so the guard below skips
        /// and the field keeps focus. The safety is by the guard's condition, not by
        /// an absence of text fields.
        func reassertFocusIfIdle() {
            guard let window else { return }
            let fr = window.firstResponder
            if fr !== self && (fr == nil || fr === window || fr === window.contentView) {
                window.makeFirstResponder(self)
            }
        }

        /// Claim first responder so keyDown routes here. Retry briefly because the
        /// popover window may not be key in the first runloop tick after it opens.
        private func takeFocus(attempt: Int) {
            guard let window else { return }
            window.makeFirstResponder(self)
            if window.firstResponder !== self, attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    self?.takeFocus(attempt: attempt + 1)
                }
            }
        }

        override func keyDown(with event: NSEvent) {
            // handler returns nil == consumed (e.g. an overlay handled it); non-nil
            // == not consumed.
            if let handler, handler(event) == nil { return }
            // Esc that no overlay consumed dismisses the popover. This view is the
            // popover's first responder (so it can capture J/K/etc.), which otherwise
            // swallows the popover's built-in Esc-to-close — a plain NSView's keyDown
            // doesn't route Esc to cancelOperation, so handle it explicitly here.
            if event.keyCode == 53 {   // Esc
                window?.close()
                return
            }
            super.keyDown(with: event)
        }
    }
}

/// Tracks hover for one header in its own `@State`, so hovering a section header
/// re-renders just that header rather than the whole deck.
struct HoverReveal<Content: View>: View {
    var onHoverChange: ((Bool) -> Void)? = nil
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering)
            .onHover {
                hovering = $0
                onHoverChange?($0)
            }
            // A header removed while hovered (e.g. a stack collapsed by clicking it) never
            // gets a hover-exit; clear the tracker so it can't go stale.
            .onDisappear { if hovering { hovering = false; onHoverChange?(false) } }
    }
}

/// Reference holder for the stack or section header under the pointer (no view invalidation).
private final class HoveredGroupBox {
    var group: (id: String, members: [PRSnapshot], isGroup: Bool)?
}
