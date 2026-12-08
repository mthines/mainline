import SwiftUI
import AppKit

/// Type-to-filter picker for prompt templates, shown over the deck for one PR.
///
/// ↑/↓ move, ←/→ pick the harness of a template that offers several (only while the query
/// is empty or the caret is at the matching edge, so the arrows still move the cursor in typed text), ↵ runs, Esc closes. Once
/// something is typed, one "Ask" row (with a chip per configured harness) sends the typed
/// text itself as the prompt (about this PR) — so an arbitrary one-off session needs no template.
struct PromptPickerView: View {
    /// What the picker opened for. When it is a stacked PR, Tab switches between the whole
    /// stack and just that PR (`scopeOverride`).
    let initialTarget: PromptTarget
    @ObservedObject var store: PromptTemplateStore
    /// Reads `offerSessionContinuation` and the `session-reuse` flag for the "Continue
    /// session" chip.
    @ObservedObject var settings: MainlineSettings
    /// Drives which templates are suggested first (`PromptTarget.state`).
    let myLogin: String
    /// Asked, async and cached, for the Amp thread linked to this PR — the primary source
    /// for "Continue session" on Amp; see `continueSession` below.
    @ObservedObject private var ampThreadLookup = AmpThreadLookupCache.shared
    /// The Agent0 thread named in the PR description, read ahead by `PRManager` and refreshed on open.
    @ObservedObject private var agent0Threads = Agent0ThreadCache.shared
    /// The item to run, the target as scoped when ↵ was pressed, and the recorded session
    /// id when "Continue session" was chosen (nil runs fresh, as before).
    let onRun: (Item, PromptTarget, String?) -> Void
    let onClose: () -> Void

    enum Item: Identifiable {
        /// `reason` is why it is suggested for this PR (nil = not suggested).
        case template(PromptTemplate, reason: String?)
        case custom(harnessKey: String, label: String, text: String)

        var id: String {
            switch self {
            case .template(let t, _): return "t:\(t.fileName)"
            case .custom: return "c:ask"   // one row; ←/→ pick which harness it asks
            }
        }
    }

    @State private var query = ""
    @State private var scopeOverride: Bool?
    @State private var selected = 0
    /// The harness picked with ←/→, per template file; absent = the template's first runnable one.
    @State private var harnessChoice: [String: String] = [:]
    @State private var keyMonitor: Any?
    @FocusState private var fieldFocused: Bool

    private var target: PromptTarget {
        var t = initialTarget
        if let scopeOverride { t.wholeStack = scopeOverride }
        return t
    }

    private typealias ResumableSession = (agent: String, sessionId: String)

    private func items(session: ResumableSession?) -> [Item] {
        // Filter by the query, then keep suggested-first order (so ↵ on an empty query
        // runs the best fit for this PR's state).
        let applicable = store.templates.filter { $0.subject.covers(target.subject) }
        let matching = Set(PromptEngine.filter(applicable, query: query, config: store.config).map(\.fileName))
        let config = store.config
        let templates = PromptState.ordered(applicable, active: target.state(myLogin: myLogin),
                                            canRun: { PromptEngine.blockingErrors($0, config: config).isEmpty })
            .filter { matching.contains($0.template.fileName) }
            .map { Item.template($0.template, reason: $0.reason) }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let key = chosenAskHarness(in: askChoices(session: session)) else { return templates }
        return templates + [.custom(harnessKey: key, label: harnessLabel(key), text: typed)]
    }

    private var ampRequest: AmpThreadLookup.Request? {
        guard FeatureFlagRegistry.sessionReuseEnabled, settings.offerSessionContinuation,
              store.config.harnesses["amp"]?.canResumeSession == true,
              let (repo, number) = target.resumableRepoNumber else { return nil }
        return AmpThreadLookup.Request(repo: repo, number: number)
    }

    /// The session this PR can resume, when the `session-reuse` flag and
    /// `offerSessionContinuation` both allow it: the cached Amp thread when one was found, else the
    /// local capture-hook registry — Claude Code's only source, and Amp's fallback. The
    /// registry read is a small file a capture hook outside Mainline may have just written,
    /// and this picker is short-lived, so there is nothing to cache that part against.
    private var continueSession: ResumableSession? {
        let ampThreadId = ampRequest.flatMap { ampThreadLookup.match($0)?.id }
        return PromptEngine.continueSession(
            for: target,
            enabled: FeatureFlagRegistry.sessionReuseEnabled && settings.offerSessionContinuation,
            registry: SessionRegistry.load(), config: store.config, ampThreadId: ampThreadId,
            agent0ThreadId: agent0Pr.flatMap { agent0Threads.threadId(for: $0) })
    }

    /// The one PR whose description may name an Agent0 thread, when that can be offered at all.
    private var agent0Pr: PRSnapshot? {
        guard FeatureFlagRegistry.sessionReuseEnabled, settings.offerSessionContinuation,
              store.config.harnesses["agent0"]?.canResumeSession == true,
              target.resumableRepoNumber != nil, let pr = target.prs.first else { return nil }
        return pr
    }

    /// A one-line status for the Amp thread lookup, or nil when there's nothing to say: the
    /// feature is off, there's no single PR to ask about, or a session was already found
    /// (the "Continue session" chip speaks for itself then). Otherwise this always has
    /// something to say — "still checking" while in flight, then the settled diagnostic
    /// ("no thread linked to this PR", "amp exited 1: not logged in", "amp not found on
    /// this Mac", …) once it's done — so a user whose lookup never offers "Continue
    /// session" can tell WHY instead of a picker that silently looks the same as with the
    /// flag off.
    private func ampLookupStatus(session: ResumableSession?) -> String? {
        guard session == nil, let ampRequest else { return nil }
        if ampThreadLookup.isLoading(ampRequest) { return "Checking Amp for a session to continue…" }
        return ampThreadLookup.diagnostic(ampRequest).map { "Amp session: \($0)" }
    }

    /// Harnesses the free-typed "Ask" row can use, in priority order. "Continue session"
    /// leads when a recorded session is available, so it is the default pick.
    private func askChoices(session: ResumableSession?) -> [String] {
        let keys = store.config.enabledHarnesses.map(\.key)
        return session != nil ? [PromptEngine.continueSessionHarnessKey] + keys : keys
    }

    /// The one ←/→ picked for the "Ask" row; the default (first enabled, i.e. "Continue
    /// session" when present) until then.
    private func chosenAskHarness(in choices: [String]) -> String? {
        if let key = harnessChoice[Self.askChoiceKey], choices.contains(key) { return key }
        return choices.first
    }

    private static let askChoiceKey = "\u{0}ask"

    /// Harnesses ←/→ can pick for a template row (never empty: a broken template shows its
    /// one). "Continue session" leads, as the default pick, only when the recorded agent is
    /// one of THIS template's own harnesses — offering it for an unrelated agent would run
    /// a prompt body the template never wrote for that harness (`harnessBodies`).
    private func choices(_ t: PromptTemplate, session: ResumableSession?) -> [String] {
        let runnable = PromptEngine.runnableHarnesses(t, config: store.config)
        let base = runnable.isEmpty ? [t.harness] : runnable
        guard let session, base.contains(session.agent) else { return base }
        return [PromptEngine.continueSessionHarnessKey] + base
    }

    private func chosenHarness(_ t: PromptTemplate, in all: [String]) -> String {
        if let key = harnessChoice[t.fileName], all.contains(key) { return key }
        return all[0]
    }

    /// The item as it will run, and the session id to resume (nil runs fresh, as always).
    /// Both kinds read the harness from the live ←/→ choice, never from the row value: the
    /// `rows` a ↵ handler captured can predate the keypress that changed it. Session
    /// availability comes from the displayed rows so a refresh cannot turn a visible
    /// "Continue" into a fresh launch before the picker redraws.
    private func resolve(_ item: Item, session: ResumableSession?) -> (Item, resumeSessionId: String?) {
        switch item {
        case .template(let t, let reason):
            let chosen = chosenHarness(t, in: choices(t, session: session))
            if chosen == PromptEngine.continueSessionHarnessKey, let session {
                return (.template(t.resolved(for: session.agent), reason: reason), session.sessionId)
            }
            return (.template(t.resolved(for: chosen), reason: reason), nil)
        case .custom(let key, _, let text):
            let choices = askChoices(session: session)
            let live = PromptEngine.askHarnessKey(picked: chosenAskHarness(in: choices), row: key, enabled: choices)
            if live == PromptEngine.continueSessionHarnessKey, let session,
               let harness = store.config.harnesses[session.agent] {
                return (.custom(harnessKey: session.agent, label: harness.label, text: text), session.sessionId)
            }
            guard live != key, let harness = store.config.harnesses[live] else { return (item, nil) }
            return (.custom(harnessKey: live, label: harness.label, text: text), nil)
        }
    }

    var body: some View {
        let scopedTarget = target
        let session = continueSession
        let rows = items(session: session)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                TextField("Run a prompt on \(target.title) — type to filter, or write your own",
                          text: $query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .onSubmit {
                        guard rows.indices.contains(selected) else { return }
                        run(rows[selected], on: scopedTarget, session: session)
                    }
                    .onExitCommand(perform: onClose)
                if initialTarget.isStacked && !initialTarget.isGroup {
                    Button(action: toggleScope) {
                        Text(target.isStack ? "Stack ×\(target.prs.count)  ⇥" : "This PR  ⇥")
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Tab: run on the whole stack or just this PR")
                }
                Button(action: onClose) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Close (Esc)")
            }
            .padding(10)
            Divider()

            if rows.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                                row(item, isSelected: index == selected, session: session)
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        run(item, on: scopedTarget, session: session)
                                    }
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    .onChange(of: selected) { index in
                        guard rows.indices.contains(index) else { return }
                        proxy.scrollTo(rows[index].id)
                    }
                }
            }

            if let status = ampLookupStatus(session: session) {
                Divider()
                Label(status, systemImage: "ellipsis.circle")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
                    .lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            keyHints(rows, session: session)

            if let error = store.configError {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.12)))
        .shadow(radius: 12)
        .onAppear {
            store.reload()
            installKeyMonitor()
            // The field is created in this same pass; focus it on the next tick.
            DispatchQueue.main.async { fieldFocused = true }
            ampThreadLookup.refresh(ampRequest)
            if let pr = agent0Pr { agent0Threads.load([pr]) }
        }
        .onDisappear {
            removeKeyMonitor()
            ampThreadLookup.refresh(nil)
        }
        .onChange(of: ampRequest) { ampThreadLookup.refresh($0) }
        .onChange(of: query) { _ in selected = 0 }
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ item: Item, isSelected: Bool, session: ResumableSession?) -> some View {
        HStack(spacing: 8) {
            switch item {
            case .template(let t, let reason):
                let problem = PromptEngine.validate(t, config: store.config).first
                let choices = choices(t, session: session)
                let chosen = chosenHarness(t, in: choices)
                Image(systemName: problem != nil ? "exclamationmark.triangle" : (reason != nil ? "star.fill" : "text.quote"))
                    .foregroundStyle(problem != nil ? Color.orange : (reason != nil ? Color.accentColor : Color.secondary))
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(t.name).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if problem == nil { chips(choices, chosen: chosen) }
                    }
                    Text(problem?.localizedDescription ?? subtitle(t, reason: reason, chosen: chosen))
                        .font(.caption)
                        .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
                        .lineLimit(1).truncationMode(.tail)
                }
            case .custom(let key, _, let text):
                Image(systemName: "pencil.line").foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("Ask").lineLimit(1)
                        Spacer(minLength: 4)
                        chips(askChoices(session: session), chosen: key)
                    }
                    Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    /// "Suggested: authored + ready · checks out the PR branch" — what is left once the chips
    /// have their own place on the title line.
    private func subtitle(_ t: PromptTemplate, reason: String?, chosen: String) -> String {
        var parts: [String] = []
        if let reason { parts.append("Suggested: \(reason)") }
        if t.checkout { parts.append("checks out the PR branch") }
        guard parts.isEmpty else { return parts.joined(separator: " · ") }
        return chosen == PromptEngine.continueSessionHarnessKey
            ? "Continues the recorded session" : "Runs on \(harnessLabel(chosen))"
    }

    private func chips(_ all: [String], chosen: String) -> some View {
        HarnessChipStrip(keys: all, chosen: chosen, label: harnessLabel)
    }

    /// Footer: the keys that work right now. ←/→ only appear while the highlighted row
    /// is a template that offers more than one harness.
    private func keyHints(_ rows: [Item], session: ResumableSession?) -> some View {
        var hints = ["↑↓ move"]
        if rows.indices.contains(selected), cycleOptions(rows[selected], session: session) != nil {
            hints.append("←→ harness")
        }
        hints += ["↵ run"]
        if initialTarget.isStacked && !initialTarget.isGroup { hints.append("⇥ stack / PR") }
        hints.append("esc close")
        return Text(hints.joined(separator: "  ·  "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Text("No templates yet").font(.callout)
            Text("Add Markdown files to ~/.config/mainline/prompts, or create one in Settings → Prompts.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
    }

    private func harnessLabel(_ key: String) -> String {
        if key == PromptEngine.continueSessionHarnessKey { return "Continue session" }
        return store.config.harnesses[key]?.label ?? "\(key) (not configured)"
    }

    // MARK: Actions + keys

    private func run(_ item: Item, on scopedTarget: PromptTarget, session: ResumableSession?) {
        // Tab can change the scope before SwiftUI has rendered the corresponding choices.
        guard scopedTarget.wholeStack == target.wholeStack else { return }
        let (resolved, sessionId) = resolve(item, session: session)
        onRun(resolved, scopedTarget, sessionId)
    }

    /// What ←/→ cycle for `item`: its harness choices, the chosen one, and where the choice is
    /// stored. nil when there is only one harness (the key then passes through to the field).
    private func cycleOptions(_ item: Item, session: ResumableSession?) -> (keys: [String], chosen: String, slot: String)? {
        switch item {
        case .template(let t, _):
            let all = choices(t, session: session)
            return all.count > 1 ? (all, chosenHarness(t, in: all), t.fileName) : nil
        case .custom:
            let choices = askChoices(session: session)
            guard choices.count > 1, let chosen = chosenAskHarness(in: choices) else { return nil }
            return (choices, chosen, Self.askChoiceKey)
        }
    }

    /// ←/→ on a row that offers several harnesses: cycle which one ↵ runs.
    private func cycleHarness(_ delta: Int) -> Bool {
        let session = continueSession
        let rows = items(session: session)
        guard rows.indices.contains(selected), let o = cycleOptions(rows[selected], session: session),
              let index = o.keys.firstIndex(of: o.chosen) else { return false }
        harnessChoice[o.slot] = o.keys[(index + delta + o.keys.count) % o.keys.count]
        return true
    }

    private func toggleScope() {
        guard initialTarget.isStacked, !initialTarget.isGroup else { return }
        scopeOverride = !target.wholeStack
        selected = 0
    }

    /// ↑/↓ must be intercepted: in a single-line `NSTextField` they move the cursor to
    /// the line's ends instead of reaching SwiftUI. Same technique as the search bar's
    /// Down handoff; installed only while the picker is on screen.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch event.keyCode {
            case 125: move(1);  return nil   // Down
            case 126: move(-1); return nil   // Up
            // Plain ←/→ cycle the harness only when the caret has nowhere to go (see
            // plainArrowCyclesHarness); otherwise they fall through to the field.
            case 123 where plainArrowCyclesHarness(event) && cycleHarness(-1): return nil   // Left
            case 124 where plainArrowCyclesHarness(event) && cycleHarness(1):  return nil   // Right
            case 48 where initialTarget.isStacked:   // Tab: whole stack ↔ this PR
                toggleScope(); return nil
            default:  return event
            }
        }
    }

    /// Plain ←/→ cycle the harness when the field has nothing to move: an empty query, or a
    /// caret already at the edge the arrow points to (→ at the end, ← at the start) with no
    /// selection. Anywhere else the arrow stays a cursor move.
    private func plainArrowCyclesHarness(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        if query.isEmpty { return true }
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        let range = editor.selectedRange()
        guard range.length == 0 else { return false }
        return event.keyCode == 124 ? range.location >= (editor.string as NSString).length : range.location == 0
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func move(_ delta: Int) {
        let count = items(session: continueSession).count
        guard count > 0 else { return }
        selected = min(max(selected + delta, 0), count - 1)
    }
}

private struct HarnessChipStrip: View {
    let keys: [String]
    let chosen: String
    let label: (String) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var contentFrame = CGRect.zero

    private let viewportWidth: CGFloat = 140
    private let fadeWidth: CGFloat = 12

    var body: some View {
        if keys.count == 1 {
            Text(label(chosen)).font(.caption).foregroundStyle(.secondary).fixedSize()
        } else if keys.count == 2 {
            chipRow.fixedSize()
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    chipRow
                        .frame(minWidth: viewportWidth, alignment: .trailing)
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .named("harnessChipViewport"))
                        } action: { frame in
                            let firstLayout = contentFrame.isEmpty
                            contentFrame = frame
                            if firstLayout, chosen != keys.first {
                                proxy.scrollTo(chosen, anchor: .center)
                            }
                        }
                }
                .coordinateSpace(name: "harnessChipViewport")
                .scrollIndicators(.never, axes: .horizontal)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: viewportWidth)
                .mask { edgeMask }
                .onDisappear { contentFrame = .zero }
                .onChange(of: keys) { _ in
                    proxy.scrollTo(chosen, anchor: .center)
                }
                .onChange(of: chosen) { key in
                    withAnimation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 1)) {
                        proxy.scrollTo(key, anchor: .center)
                    }
                }
            }
        }
    }

    private var chipRow: some View {
        HStack(spacing: 8) {
            ForEach(keys, id: \.self) { key in
                let fullLabel = label(key)
                Text(key == PromptEngine.continueSessionHarnessKey ? "Continue" : fullLabel)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: keys.count > 2 ? viewportWidth - 2 * fadeWidth - 12 : nil)
                    .foregroundStyle(key == chosen ? Color.primary : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(key == chosen ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.08), in: Capsule())
                    .help(fullLabel)
                    .accessibilityLabel(Text(fullLabel))
                    .accessibilityAddTraits(key == chosen ? .isSelected : [])
                    .id(key)
            }
        }
    }

    private var edgeMask: some View {
        HStack(spacing: 0) {
            if contentFrame.minX < -0.5 {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: fadeWidth)
            }
            Color.black
            if contentFrame.maxX > viewportWidth + 0.5 {
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: fadeWidth)
            }
        }
    }
}

// MARK: - Menu for issue targets

/// A "Run Prompt" submenu for a target that is not a deck PR (an issue or an Issues-tab
/// section): the templates that cover the target's subject, then the picker for a free prompt.
struct PromptSubmenu: View {
    @ObservedObject var manager: PRManager
    let myLogin: String
    let target: PromptTarget
    let title: String

    var body: some View {
        let config = manager.promptStore.config
        let templates = manager.promptStore.templates.filter { $0.subject.covers(target.subject) }
        let ranked = PromptState.ordered(templates, active: target.state(myLogin: myLogin),
                                         canRun: { PromptEngine.blockingErrors($0, config: config).isEmpty })
        Menu {
            ForEach(ranked, id: \.template.fileName) { entry in
                templateItem(entry.template, config: config)
            }
            if !ranked.isEmpty { Divider() }
            Button("Search / Custom Prompt…") { manager.promptPickerTarget = target }
        } label: {
            Label(title, systemImage: "terminal")
        }
    }

    /// A button, or a submenu with one entry per harness when the template runs on several.
    @ViewBuilder
    private func templateItem(_ template: PromptTemplate, config: PromptConfig) -> some View {
        let harnesses = PromptEngine.runnableHarnesses(template, config: config)
        if harnesses.count > 1 {
            Menu(template.name) {
                ForEach(harnesses, id: \.self) { key in
                    Button(config.harnesses[key]?.label ?? key) {
                        manager.runPromptTemplate(template.resolved(for: key), on: target)
                    }
                }
            }
        } else {
            Button(template.name) { manager.runPromptTemplate(template, on: target) }
        }
    }
}
