import AppKit
import Foundation

// MARK: - Terminal choice

/// Which terminal app CLI harnesses open in. `.auto` hands the generated `.command`
/// script to macOS, which uses whatever app the user has set for that file type.
enum PromptTerminal: String, CaseIterable, Identifiable {
    case auto
    case terminal
    case iterm
    case ghostty
    case warp
    case kitty

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:     return "Automatic (system default)"
        case .terminal: return "Terminal"
        case .iterm:    return "iTerm"
        case .ghostty:  return "Ghostty"
        case .warp:     return "Warp"
        case .kitty:    return "kitty (new tab)"
        }
    }

    var bundleIdentifier: String? {
        switch self {
        case .auto:     return nil
        case .terminal: return "com.apple.Terminal"
        case .iterm:    return "com.googlecode.iterm2"
        case .ghostty:  return "com.mitchellh.ghostty"
        case .warp:     return "dev.warp.Warp-Stable"
        case .kitty:    return "net.kovidgoyal.kitty"
        }
    }

    var appURL: URL? {
        bundleIdentifier.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    var isInstalled: Bool { self == .auto || appURL != nil }
}

// MARK: - Store

/// Owns `~/.config/mainline/`: `config.json` (harnesses, repo paths, checkout step)
/// `prompts/*.md` and `hooks/*.md` (one template or hook per file). The files are the single source of
/// truth — Settings edits them through `save`/`delete`, and edits made in an editor
/// are picked up by a cheap 2-second signature check.
@MainActor
final class PromptTemplateStore: ObservableObject {
    @Published private(set) var templates: [PromptTemplate] = []
    @Published private(set) var config: PromptConfig = .default
    /// Why `config.json` could not be used (the last good config stays active).
    @Published private(set) var configError: String?
    /// Bumped whenever the loaded templates or config change. Folded into the deck's
    /// memoized row key so a row's right-click "Run Prompt" menu never goes stale.
    @Published private(set) var revision = 0

    let directory: URL
    var promptsDirectory: URL { directory.appendingPathComponent("prompts", isDirectory: true) }
    /// Hooks live here; a template without `on:` stays in `prompts/`. Both folders load as one list.
    var hooksDirectory: URL { directory.appendingPathComponent("hooks", isDirectory: true) }
    var configURL: URL { directory.appendingPathComponent("config.json") }

    private var watchTask: Task<Void, Never>?
    private var lastSignature = ""

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mainline", isDirectory: true)) {
        self.directory = directory
    }

    deinit { watchTask?.cancel() }

    /// Seeds missing files, loads, and starts watching. Idempotent.
    func start() {
        guard watchTask == nil else { return }
        seedIfNeeded()
        migrateHooksIfNeeded()
        reload()
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                self.reloadIfChanged()
            }
        }
    }

    // MARK: Seeding

    /// Writes `config.json` when absent, and the starter templates + README only when
    /// the prompts folder doesn't exist — so deleting a starter sticks.
    private func seedIfNeeded() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: configURL.path) { writeConfig(.default) }
        if !fm.fileExists(atPath: promptsDirectory.path) {
            try? fm.createDirectory(at: promptsDirectory, withIntermediateDirectories: true)
            for t in PromptStarters.templates {
                try? PromptStarters.fileContents(for: t).write(to: promptsDirectory.appendingPathComponent(t.fileName),
                                                               atomically: true, encoding: .utf8)
            }
            try? PromptStarters.readme.write(to: promptsDirectory.appendingPathComponent("README.txt"),
                                             atomically: true, encoding: .utf8)
        }
    }

    /// One-time move of the hook files that already sit in `prompts/` into `hooks/`. It runs only while
    /// `hooks/` does not exist, so a hook the user later drops back into `prompts/` stays where they put it
    /// (both folders load either way).
    private func migrateHooksIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: hooksDirectory.path) else { return }
        try? fm.createDirectory(at: hooksDirectory, withIntermediateDirectories: true)
        let files = (try? fm.contentsOfDirectory(at: promptsDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in files where url.pathExtension.lowercased() == "md" {
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let t = PromptEngine.parse(fileName: url.lastPathComponent, text: text),
                  PRHookEngine.isListedHook(t) else { continue }
            try? fm.moveItem(at: url, to: hooksDirectory.appendingPathComponent(url.lastPathComponent))
        }
    }

    /// The file a template is stored in, whichever folder holds it.
    private func fileURL(for fileName: String) -> URL? {
        let fm = FileManager.default
        return [promptsDirectory, hooksDirectory]
            .map { $0.appendingPathComponent(fileName) }
            .first { fm.fileExists(atPath: $0.path) }
    }

    private func markdownFiles(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func writeConfig(_ config: PromptConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(config) { try? data.write(to: configURL, options: .atomic) }
    }

    // MARK: Loading

    private func signature() -> String {
        let fm = FileManager.default
        var parts: [String] = []
        let urls = [configURL]
            + ((try? fm.contentsOfDirectory(at: promptsDirectory, includingPropertiesForKeys: nil)) ?? [])
            + ((try? fm.contentsOfDirectory(at: hooksDirectory, includingPropertiesForKeys: nil)) ?? [])
        for url in urls.sorted(by: { $0.path < $1.path }) {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            parts.append("\(url.lastPathComponent)@\(date?.timeIntervalSince1970 ?? 0)")
        }
        return parts.joined(separator: "|")
    }

    private func reloadIfChanged() {
        if signature() != lastSignature { reload() }
    }

    func reload() {
        lastSignature = signature()

        if let data = try? Data(contentsOf: configURL) {
            do {
                let decoded = try JSONDecoder().decode(PromptConfig.self, from: data)
                if decoded != config { config = decoded; revision &+= 1 }
                configError = nil
            } catch {
                configError = "config.json: \(error.localizedDescription)"
            }
        }

        // A file name is a template's identity, so one that exists in both folders loads once (`prompts/` wins).
        var seen = Set<String>()
        let files = (markdownFiles(in: promptsDirectory) + markdownFiles(in: hooksDirectory))
            .filter { seen.insert($0.lastPathComponent).inserted }
        let loaded = files.compactMap { url -> PromptTemplate? in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return PromptEngine.parse(fileName: url.lastPathComponent, text: text)
        }.sorted { $0.fileName < $1.fileName }
        if loaded != templates { templates = loaded; revision &+= 1 }
    }

    // MARK: Editing (Settings)

    /// A new, unsaved template pointing at the first available harness.
    func newTemplate() -> PromptTemplate {
        let name = "New template"
        return PromptTemplate(
            fileName: PromptEngine.fileName(forName: name, existing: Set(templates.map(\.fileName))),
            name: name,
            harness: config.enabledHarnesses.first?.key ?? "claude",
            checkout: false,
            body: "Review {{pr.url}}"
        )
    }

    /// Saves `template` and returns it with the file name it ended up under: a new template or hook still
    /// named `new-hook.md` / `new-template.md` moves to a file named after what the user called it.
    @discardableResult
    func save(_ template: PromptTemplate) -> PromptTemplate {
        var t = template
        let existingURL = fileURL(for: t.fileName)
        // New files: a hook goes to `hooks/`, everything else to `prompts/`. An existing file stays where it is.
        let dir = existingURL?.deletingLastPathComponent()
            ?? (PRHookEngine.isListedHook(t) ? hooksDirectory : promptsDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // An existing file is PATCHED, not regenerated: hand-written `#` comments and keys this app does
        // not edit survive a save from Settings. A new file is written whole.
        let text: String
        if let existingURL, let existing = try? String(contentsOf: existingURL, encoding: .utf8) {
            text = PromptEngine.patch(existing: existing, with: t)
        } else {
            text = PromptEngine.serialize(t)
        }
        var target = dir.appendingPathComponent(t.fileName)
        if let renamed = PromptEngine.renamedFileName(current: t.fileName, name: t.name,
                                                      existing: Set(templates.map(\.fileName)).subtracting([t.fileName])) {
            target = dir.appendingPathComponent(renamed)
            t.fileName = renamed
        }
        guard (try? text.write(to: target, atomically: true, encoding: .utf8)) != nil else { reload(); return template }
        if let existingURL, existingURL != target { try? FileManager.default.removeItem(at: existingURL) }
        reload()
        return t
    }

    func delete(_ template: PromptTemplate) {
        if let url = fileURL(for: template.fileName) { try? FileManager.default.removeItem(at: url) }
        reload()
    }

    /// Enables/disables a harness by rewriting `config.json`. Refuses while the file
    /// can't be parsed — rewriting then would overwrite the user's hand edits.
    func setHarnessEnabled(_ key: String, _ on: Bool) {
        patchConfigFile { raw, _ in
            var harnesses = raw["harnesses"] as? [String: Any] ?? [:]
            guard var harness = harnesses[key] as? [String: Any] else { return false }
            if on { harness.removeValue(forKey: "enabled") } else { harness["enabled"] = false }
            harnesses[key] = harness
            raw["harnesses"] = harnesses
            return true
        }
    }

    /// Moves a harness up (`-1`) or down (`+1`) in priority.
    func moveHarness(_ key: String, by delta: Int) {
        patchConfigFile { raw, current in
            let moved = current.moving(key, by: delta)
            guard moved.order != current.order else { return false }
            raw["order"] = moved.order
            return true
        }
    }

    /// Changes ONLY the fields a Settings control owns, in the file's own JSON: keys
    /// this app doesn't know (notes, per-harness extras) survive, and the file is re-read
    /// first so a hand edit saved a moment ago isn't overwritten from a stale copy.
    /// Refuses while the file can't be parsed. `mutate` returns false for "nothing to do".
    private func patchConfigFile(_ mutate: (inout [String: Any], PromptConfig) -> Bool) {
        reloadIfChanged()
        guard configError == nil,
              let data = try? Data(contentsOf: configURL),
              var raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        // A file that omits a section (lenient decode) still needs it written out in full
        // before one of its entries can be edited.
        if raw["harnesses"] == nil,
           let encoded = try? JSONEncoder().encode(config),
           let obj = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] {
            raw["harnesses"] = obj["harnesses"]
        }
        guard mutate(&raw, config),
              let out = try? JSONSerialization.data(
                withJSONObject: raw, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? out.write(to: configURL, options: .atomic)
        reload()
    }

    func revealHooksFolder() {
        try? FileManager.default.createDirectory(at: hooksDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(hooksDirectory)
    }

    func revealPromptsFolder() {
        try? FileManager.default.createDirectory(at: promptsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(promptsDirectory)
    }

    /// Opens a template's file in the user's default editor for `.md`.
    func openInEditor(_ template: PromptTemplate) {
        if let url = fileURL(for: template.fileName) { NSWorkspace.shared.open(url) }
    }

    /// An INACTIVE starter hook (its `on:` line is commented out), saved and returned so the caller can open it.
    func newHook() -> PromptTemplate {
        var t = newTemplate()
        t.name = "New hook"
        t.fileName = PromptEngine.fileName(forName: t.name, existing: Set(templates.map(\.fileName)))
        t.body = "In a new git worktree of {{pr.branch}}, investigate the failing checks on {{pr.url}} and push a fix."
        // Inert until activated: a live `on:` with no scope would run on every repo at once.
        let text = PromptEngine.serialize(t).replacingOccurrences(
            of: "checkout: false\n",
            with: "checkout: false\n" + PRHookEngine.starterFrontmatter)
        try? FileManager.default.createDirectory(at: hooksDirectory, withIntermediateDirectories: true)
        try? text.write(to: hooksDirectory.appendingPathComponent(t.fileName), atomically: true, encoding: .utf8)
        reload()
        return t
    }

    func openConfig() {
        seedIfNeeded()
        NSWorkspace.shared.open(configURL)
    }
}

// MARK: - Launcher

enum PromptLaunchError: Error, LocalizedError {
    case pathMissing(String)
    case couldNotOpen(String)

    var errorDescription: String? {
        switch self {
        case .pathMissing(let p): return "Local path for this repo doesn't exist: \(p)"
        case .couldNotOpen(let what): return "Couldn't open \(what)."
        }
    }
}

/// Impure shell: writes the script + prompt to a temp dir and hands it to the
/// terminal (CLI harnesses) or the browser (web harnesses).
@MainActor
enum PromptLauncher {
    /// Runs `prompt` on `pr` with the harness. Returns a one-line summary for a toast.
    static func run(prompt: String, harnessKey: String, checkout: Bool, pr: PRSnapshot,
                    context: PromptContext? = nil, config: PromptConfig,
                    terminal: PromptTerminal, resumeSessionId: String? = nil, model: String? = nil) throws -> String {
        try run(prompt: prompt, harnessKey: harnessKey, checkout: checkout, repo: pr.repoFullName,
                context: context ?? PromptContext(pr: pr), config: config, terminal: terminal,
                resumeSessionId: resumeSessionId, model: model)
    }

    /// Runs `prompt` for something in `repo` (a PR or an issue): the repo picks the local clone
    /// and the `repoUrls` override. `context` is required here, since there is no PR to derive it from.
    /// - Parameter resumeSessionId: continues a recorded session on `harnessKey` instead of
    ///   starting fresh (see `PromptEngine.launch`); nil for every caller except a picker
    ///   launch that resolved "Continue session".
    static func run(prompt: String, harnessKey: String, checkout: Bool, repo: String,
                    context: PromptContext, config: PromptConfig,
                    terminal: PromptTerminal, resumeSessionId: String? = nil, model: String? = nil) throws -> String {
        // Only the entry that WINS for this harness (most specific, non-blank) can break the launch.
        let winner = config.matchingRepoUrls(forRepo: repo).last {
            !($0.overrides[harnessKey]?.trimmingCharacters(in: .whitespaces) ?? "").isEmpty
        }
        if let winner, config.brokenRepoUrls.contains(where: { $0.pattern == winner.pattern && $0.harness == harnessKey }) {
            throw PromptError.repoUrlMissingPrompt(pattern: winner.pattern, harness: harnessKey)
        }
        let config = config.resolved(forRepo: repo)
        let harness = config.harnesses[harnessKey]
        let label = harness?.label ?? harnessKey
        let localPath = config.localPath(forRepo: repo)

        if let localPath, harness?.isWeb == false {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: localPath, isDirectory: &isDir), isDir.boolValue else {
                throw PromptLaunchError.pathMissing(localPath)
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mainline-prompts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        pruneOldFiles(in: dir)
        let stem = UUID().uuidString
        let promptFile = dir.appendingPathComponent("\(stem).txt")

        let launch = try PromptEngine.launch(
            prompt: prompt, harnessKey: harnessKey, config: config, context: context,
            checkout: checkout, workingDirectory: localPath, promptFile: promptFile.path,
            resumeSessionId: resumeSessionId, model: model)
        // Name the model only when the launch really used it, so a harness that ignores it never claims it.
        let modelNote = PromptEngine.appliedModel(model, harness: harness, resumeSessionId: resumeSessionId)
            .map { " (\($0))" } ?? ""

        switch launch {
        case .web(let url):
            guard NSWorkspace.shared.open(url) else { throw PromptLaunchError.couldNotOpen(label) }
            return "Opened \(label)\(modelNote)"

        case .terminal(let script, let text):
            try text.write(to: promptFile, atomically: true, encoding: .utf8)
            let scriptURL = dir.appendingPathComponent("\(stem).command")
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
            try open(scriptURL, in: terminal)

            var summary = "Started \(label)\(modelNote)"
            if let localPath { summary += " in \((localPath as NSString).abbreviatingWithTildeInPath)" }
            else if checkout { summary += " in ~ (no path for \(repo) in config.json — checkout skipped)" }
            return summary
        }
    }

    private static func open(_ script: URL, in terminal: PromptTerminal) throws {
        switch terminal {
        case .auto:
            guard NSWorkspace.shared.open(script) else { throw PromptLaunchError.couldNotOpen("a terminal") }
        case .ghostty:
            // Ghostty doesn't take `.command` files as documents; `-e` runs the script.
            guard let app = terminal.appURL else { throw PromptLaunchError.couldNotOpen(terminal.displayName) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", app.path, "--args", "-e", script.path]
            try process.run()
            // `open` hands off and exits at once, so waiting is brief; a non-zero status
            // means the app never started, which must not read as "Started …".
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw PromptLaunchError.couldNotOpen(terminal.displayName) }
        case .kitty:
            guard let app = terminal.appURL else { throw PromptLaunchError.couldNotOpen(terminal.displayName) }
            // A running kitty with remote control gets a new tab. Needs, in kitty.conf:
            //   allow_remote_control socket-only
            //   listen_on unix:/tmp/mainline-kitty
            // (kitty appends its pid, so the socket is /tmp/mainline-kitty-<pid>.)
            // Without one, `open -n` starts kitty running the script in a new window.
            if case .opened(let pid) = openKittyTab(script, app: app) {
                // The remote launch doesn't raise kitty the way `NSWorkspace.open` does for the
                // others. Raise the kitty that took the tab; with several running, `.first` could
                // be another one. No parsable pid falls back to any kitty.
                let target = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
                    ?? NSRunningApplication.runningApplications(withBundleIdentifier: terminal.bundleIdentifier ?? "").first
                target?.activate()
                return
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            // `--hold` keeps the window after the script exits, like Terminal does, so a
            // failed checkout's message stays readable.
            process.arguments = ["-n", app.path, "--args", "--hold", script.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw PromptLaunchError.couldNotOpen(terminal.displayName) }
        case .terminal, .iterm, .warp:
            guard let app = terminal.appURL else { throw PromptLaunchError.couldNotOpen(terminal.displayName) }
            // The result arrives asynchronously, after `run` has returned its summary, so a
            // failure can't change the toast — fall back to the system's `.command` handler
            // instead of silently starting nothing.
            NSWorkspace.shared.open([script], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if error != nil { NSWorkspace.shared.open(script) }
            }
        }
    }

    private enum KittyTabResult {
        case notOpened                 // no socket answered; the caller opens a window instead
        case opened(pid: pid_t?)       // pid is nil when the socket name doesn't end in one
    }

    /// Asks a running kitty (via its `/tmp/mainline-kitty-<pid>` socket) to run `script` in a new tab.
    private static func openKittyTab(_ script: URL, app: URL) -> KittyTabResult {
        let kitten = app.appendingPathComponent("Contents/MacOS/kitten").path
        guard FileManager.default.isExecutableFile(atPath: kitten) else { return .notOpened }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/tmp")) ?? []
        for name in names where name.hasPrefix("mainline-kitty") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: kitten)
            process.arguments = ["@", "--to", "unix:/tmp/\(name)", "launch", "--type=tab", "--hold", script.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { continue }
            process.waitUntilExit()
            if process.terminationStatus == 0 {   // stale sockets just fail; try the next
                return .opened(pid: name.split(separator: "-").last.flatMap { pid_t($0) })
            }
        }
        return .notOpened
    }

    /// Scripts and prompt files are single-use; drop anything older than a day.
    private static func pruneOldFiles(in dir: URL) {
        let cutoff = Date().addingTimeInterval(-86_400)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for url in files {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }
}
