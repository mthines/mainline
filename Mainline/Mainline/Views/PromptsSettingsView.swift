import SwiftUI
import AppKit

/// Settings → Prompts. The files in `~/.config/mainline` are the source of truth;
/// this pane is a convenient editor over them (and the buttons to open them).
struct PromptsSettingsView: View {
    @ObservedObject var settings: MainlineSettings
    @ObservedObject var store: PromptTemplateStore

    /// The hook editor sheet: the template being edited and where it was opened from.
    @State private var sheet: SheetTarget?

    /// Session-reuse capture-hook installer (`HookInstaller.swift`): current status, and the
    /// error or follow-up note from the last Install/Uninstall click, per agent.
    @State private var hookStatuses: [HookAgent: HookInstallStatus] = [:]
    @State private var hookErrors: [HookAgent: String] = [:]
    @State private var hookNotes: [HookAgent: String] = [:]

    private struct SheetTarget: Identifiable {
        let template: PromptTemplate
        let isNew: Bool
        let isHookMode: Bool
        var id: String { template.fileName + (isNew ? "#new" : "") }
    }

    private var sessionReuse: Bool { FeatureFlagRegistry.sessionReuseEnabled }

    var body: some View {
        Section("How it works") {
            Label("Right-click a PR → Run Prompt, or \(runPromptKeyHint), to start an agent session from a template. In the picker, type to filter, ↑/↓ to choose, ↵ to run — or just write a prompt and pick a harness to ask it directly.",
                  systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        Section("Templates") {
            if store.templates.isEmpty {
                Text("No templates yet.").foregroundStyle(.secondary)
            }
            ForEach(store.templates) { template in
                templateRow(template)
            }
            HStack {
                Button { openEditor(store.newTemplate(), isNew: true, hookMode: false) } label: {
                    Label("New Template", systemImage: "plus")
                }
                Spacer()
                Button("Open Folder") { store.revealPromptsFolder() }
                Button("Reload") { store.reload() }
            }
            Text(store.promptsDirectory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }

        hooksSection

        Section("Harnesses & repositories") {
            let ordered = store.config.orderedHarnesses
            ForEach(Array(ordered.enumerated()), id: \.element.key) { index, entry in
                harnessRow(key: entry.key, harness: entry.value, index: index, count: ordered.count)
            }
            Label("The first enabled harness is the default — a free-typed prompt that matches no template asks it first. Disabled harnesses are hidden from the picker and won't run.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = store.configError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let bad = store.config.brokenRepoUrls.first {
                Label("repoUrls “\(bad.pattern)” for “\(bad.harness)” has no {{prompt}} — launches for matching repos will fail.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Text("\(store.config.repos.count) repo path\(store.config.repos.count == 1 ? "" : "s") mapped"
                     + (store.config.repoUrls.isEmpty ? "" : " · \(store.config.repoUrls.count) repo URL override\(store.config.repoUrls.count == 1 ? "" : "s")"))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open config.json") { store.openConfig() }
            }
            Label("config.json holds harness commands/URLs (each must contain {{prompt}}), the owner/repo → local path map CLI harnesses start in, and the checkout step. See README.txt in the prompts folder.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            store.reload()
            refreshHookStatuses()
        }

        Section("Terminal") {
            Picker("Open CLI harnesses in", selection: $settings.promptTerminal) {
                ForEach(PromptTerminal.allCases) { terminal in
                    Text(terminal.displayName + (terminal.isInstalled ? "" : " — not installed"))
                        .tag(terminal)
                }
            }
            Label("Web harnesses always open in your browser.", systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
        }

        if sessionReuse { sessionReuseSection }
    }

    /// "press “A” in the deck" — or, when an upgrade left the key unbound because its
    /// default was already taken, a pointer to where to assign one.
    private var runPromptKeyHint: String {
        let key = settings.shortcutBindings.runPrompt.key
        return key.isEmpty
            ? "assign a key under Settings → Keyboard (“Run Prompt Template” is unbound)"
            : "press “\(key.uppercased())” in the deck"
    }

    // MARK: Rows

    private func templateRow(_ template: PromptTemplate) -> some View {
        let problem = PromptEngine.validate(template, config: store.config).first
        return HStack {
            Image(systemName: problem == nil ? "text.quote" : "exclamationmark.triangle")
                .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text(template.name)
                Text(problem?.localizedDescription
                     ?? (template.harnessKeys.map { store.config.harnesses[$0]?.label ?? $0 }.joined(separator: " · ")
                         + (template.when.isEmpty ? "" : " · suggested when \(template.when)")))
                    .font(.caption)
                    .foregroundStyle(problem == nil ? Color.secondary : Color.orange)
            }
            Spacer()
            Button("Edit") { openEditor(template, isNew: false, hookMode: false) }
        }
    }

    private func harnessRow(key: String, harness: HarnessConfig, index: Int, count: Int) -> some View {
        let isDefault = store.config.enabledHarnesses.first?.key == key
        // A disabled harness is not a problem — only a broken enabled one is.
        let problem: PromptError? = harness.isEnabled
            ? PromptEngine.validate(harnessKey: key, config: store.config).first : nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle("", isOn: Binding(
                get: { harness.isEnabled },
                set: { store.setHarnessEnabled(key, $0) }
            ))
            .labelsHidden()
            .help(harness.isEnabled ? "Enabled — click to disable" : "Disabled — click to enable")
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text("\(harness.label)  ·  \(key)")
                    if problem != nil { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                    if isDefault { Text("default").font(.caption2).foregroundStyle(.secondary) }
                }
                Text(harness.target).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                if let problem {
                    Text(problem.localizedDescription).font(.caption).foregroundStyle(.orange)
                }
            }
            .opacity(harness.isEnabled ? 1 : 0.5)
            Spacer(minLength: 0)
            Button { store.moveHarness(key, by: -1) } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0).help("Higher priority")
            Button { store.moveHarness(key, by: 1) } label: { Image(systemName: "chevron.down") }
                .disabled(index == count - 1).help("Lower priority")
        }
        .buttonStyle(.borderless)
    }

    // MARK: Hooks

    private var hooks: [PromptTemplate] {
        store.templates.filter(PRHookEngine.isListedHook)
    }

    /// Flag `session-reuse`: whether a PR with a recorded Claude Code / Amp session offers
    /// "Continue session" in the Run Prompt picker, preselected over a fresh session.
    private var sessionReuseSection: some View {
        Section("Session reuse") {
            Toggle("Offer \"Continue session\" when one was recorded", isOn: $settings.offerSessionContinuation)
            Label("When a PR was opened from a Claude Code or Amp session, the Run Prompt picker offers resuming it, preselected. For Amp this asks Amp directly which thread opened the PR — works for cloud orbs too, no hook needed. For Claude Code, and as an Amp fallback, it reads a local capture hook's record (see docs/agents.md). Off behaves as if no session were ever recorded.",
                  systemImage: "info.circle")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // No Divider() here: a Section already draws its own separators between rows, so a
            // bare Divider() as a direct Section child renders as its own near-empty row (a
            // blank row with just the divider line at its left edge) between this label and the
            // first HookAgent row below.
            ForEach(HookAgent.allCases) { agent in
                hookInstallRow(agent)
            }
        }
        .buttonStyle(.borderless)
    }

    /// One row per capture-hook agent: its install status, an Install/Uninstall button, and
    /// any error or follow-up note from the last click.
    private func hookInstallRow(_ agent: HookAgent) -> some View {
        let status = hookStatuses[agent] ?? .notInstalled
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(agent.displayName)
                hookStatusChip(status)
                Spacer()
                if status != .installed {
                    Button(status == .outdated ? "Update" : "Install") { installHook(agent) }
                }
                if status != .notInstalled {
                    Button("Uninstall", role: .destructive) { uninstallHook(agent) }
                }
            }
            Text(hookInstallCaption(agent, status: status))
                .font(.caption).foregroundStyle(.secondary)
            if let error = hookErrors[agent] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let note = hookNotes[agent] {
                Label(note, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func hookStatusChip(_ status: HookInstallStatus) -> some View {
        let color: Color = {
            switch status {
            case .notInstalled: return .secondary
            case .installed: return .green
            case .outdated: return .orange
            }
        }()
        return Text(status.label).font(.caption2)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.2)))
            .foregroundStyle(color)
    }

    private func hookInstallCaption(_ agent: HookAgent, status: HookInstallStatus) -> String {
        switch agent {
        case .claude:
            let path = HookInstaller.claudeHookDestination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            switch status {
            case .notInstalled: return "Records which Claude Code session opened a PR, via a PostToolUse hook on Bash. Installs to \(path)."
            case .installed: return "Installed at \(path), registered in ~/.claude/settings.json."
            case .outdated: return "\(path) is out of date, or its settings.json entry is missing — Update brings it current."
            }
        case .amp:
            let path = HookInstaller.ampPluginDestination.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
            switch status {
            case .notInstalled: return "Optional fallback — Mainline already asks Amp which thread opened a PR, wherever it ran. Install this only if that lookup can't answer here (offline, amp not installed). Installs to \(path)."
            case .installed: return "Installed at \(path) — used only when the live Amp thread lookup finds nothing."
            case .outdated: return "\(path) is out of date — Update brings it current."
            }
        }
    }

    private func refreshHookStatuses() {
        for agent in HookAgent.allCases { hookStatuses[agent] = HookInstaller.status(for: agent) }
    }

    private func installHook(_ agent: HookAgent) {
        hookErrors[agent] = nil
        hookNotes[agent] = nil
        switch HookInstaller.install(agent) {
        case .success:
            hookStatuses[agent] = HookInstaller.status(for: agent)
            if agent == .amp {
                hookNotes[agent] = "Run \"plugins: reload\" in Amp's command palette (or restart Amp) to pick it up."
            }
        case .failure(let error):
            hookErrors[agent] = error.localizedDescription
        }
    }

    private func uninstallHook(_ agent: HookAgent) {
        hookErrors[agent] = nil
        hookNotes[agent] = nil
        switch HookInstaller.uninstall(agent) {
        case .success:
            hookStatuses[agent] = HookInstaller.status(for: agent)
        case .failure(let error):
            hookErrors[agent] = error.localizedDescription
        }
    }

    /// A switch and a sentence per hook, an Edit… sheet, no read-only trigger captions.
    private var hooksSection: some View {
        Section("Hooks") {
            Text("Hooks start an agent without you asking. A notification counts down before each launch; cancel it there (with notifications off, hooks are held unless the countdown is 0).")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Pause all hooks", isOn: $settings.hooksPaused)
            Stepper(value: $settings.hookCountdownSeconds, in: 0...120, step: 5) {
                Text(settings.hookCountdownSeconds == 0
                     ? "Start immediately (no countdown)"
                     : "Wait \(settings.hookCountdownSeconds)s before starting")
            }
            if hooks.isEmpty { Text("No hooks yet.").foregroundStyle(.secondary) }
            ForEach(hooks) { hook in
                let unknown = PRHookEngine.unknownTriggers(hook)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Toggle("\(hook.name) enabled", isOn: Binding(
                        get: { hook.hookEnabled },
                        set: { on in var t = hook; t.hookEnabled = on; store.save(t) }))
                        .labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hook.name).foregroundStyle(hook.hookEnabled ? Color.primary : Color.secondary)
                        Text((hook.hookEnabled ? "" : "Off · ") + PRHookEngine.describe(hook))
                            .font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            chip(store.config.harnesses[hook.harness]?.label ?? hook.harness)
                            if hook.hookScope.trimmingCharacters(in: .whitespaces).isEmpty { chip("all repos", warn: true) }
                            if hook.hookSelf { chip(hook.hookMaxRuns > 0 ? "own comments · max \(hook.hookMaxRuns)" : "own comments · no cap", warn: hook.hookMaxRuns == 0) }
                            else if hook.hookMaxRuns > 0 { chip("max \(hook.hookMaxRuns) runs") }
                        }
                        if !unknown.isEmpty {
                            Label("Can't run: unknown trigger \(unknown.joined(separator: ", "))", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        if PRHookEngine.checkHookMissingName(hook) {
                            Label("A check trigger needs the check's name, or it never fires", systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    Spacer()
                    Button(unknown.isEmpty ? "Edit…" : "Fix…") { openEditor(hook, isNew: false, hookMode: true) }
                }
            }
            HStack {
                Button {
                    let first = store.config.enabledHarnesses.first?.key ?? "claude"
                    openEditor(PRHookEngine.newHook(existingFiles: Set(store.templates.map(\.fileName)), harness: first),
                               isNew: true, hookMode: true)
                } label: { Label("New Hook…", systemImage: "plus") }
                    .sheet(item: $sheet) { target in
                        HookEditorSheet(settings: settings, store: store, draft: target.template, isNew: target.isNew,
                                        isHookMode: target.isHookMode) { sheet = nil }
                    }
                Spacer()
                Button("Open Folder") { store.revealHooksFolder() }
            }
            Text("Hooks are files in \(store.hooksDirectory.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")). Edits from either side show up within 2 seconds.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
    }

    private func chip(_ text: String, warn: Bool = false) -> some View {
        Text(text).font(.caption2)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(Capsule().fill(warn ? Color.orange.opacity(0.2) : Color.gray.opacity(0.2)))
            .foregroundStyle(warn ? Color.orange : Color.secondary)
    }

    private func openEditor(_ template: PromptTemplate, isNew: Bool, hookMode: Bool) {
        sheet = SheetTarget(template: template, isNew: isNew, isHookMode: hookMode)
    }
}

