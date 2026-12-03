import Foundation

/// One-click install/uninstall for the session-capture hooks described in
/// `docs/agents.md` § Session reuse and `hooks/README.md`: today users run
/// `hooks/claude/install-claude-hook.sh` / `hooks/amp/install-amp-plugin.sh` from a repo
/// checkout. This does the same two things from the app itself, with the hook files
/// bundled in it (the `hooks` folder reference in the Xcode project — see
/// `PBXResourcesBuildPhase`), so it works without a checkout:
///
/// - **Claude Code**: copies the bundled `pr-capture-hook.py` to
///   `~/.claude/hooks/mainline-pr-capture-hook.py` and merges a `PostToolUse` entry into
///   `~/.claude/settings.json` (via the pure `HookSettingsMerge`, which never touches any
///   other hook and never duplicates).
/// - **Amp**: copies the bundled `mainline-session-capture.ts` to
///   `~/.config/amp/plugins/mainline-session-capture.ts`. Amp has no settings file to
///   merge — dropping the file in is the whole install, same as the shell installer.
///
/// Every file write goes through `Data.write(options: .atomic)` (temp file + rename in the
/// same directory), matching the shell installers' and `SessionRegistry`'s own atomicity.
///
/// Mainline carries **no app sandbox** (see `Mainline.entitlements`), so writing to
/// `~/.claude` and `~/.config/amp` needs no special entitlement or workaround — plain
/// `FileManager` access works exactly as it does for a shell script.
enum HookAgent: String, CaseIterable, Identifiable {
    case claude
    case amp

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .amp: return "Amp"
        }
    }
}

enum HookInstallStatus: Equatable {
    case notInstalled
    case installed
    /// Something is there (a script/plugin file, or for Claude Code a settings.json entry)
    /// but it doesn't fully match what this build of Mainline would install — an older
    /// Mainline installed it, a file was hand-edited, or only half the Claude Code install
    /// (script file or settings.json entry) is present. Installing again brings it current.
    case outdated

    var label: String {
        switch self {
        case .notInstalled: return "Not installed"
        case .installed: return "Installed"
        case .outdated: return "Outdated"
        }
    }
}

enum HookInstallError: LocalizedError {
    case bundledResourceMissing(String)
    case malformedSettingsFile
    case io(String, Error)

    var errorDescription: String? {
        switch self {
        case .bundledResourceMissing(let name):
            return "Mainline isn't carrying its own copy of \(name) — reinstall the app."
        case .malformedSettingsFile:
            return "~/.claude/settings.json isn't valid JSON, so it wasn't touched — fix it by hand, then try again."
        case .io(let action, let error):
            return "Couldn't \(action): \(error.localizedDescription)"
        }
    }
}

enum HookInstaller {

    // MARK: Paths

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    static var claudeHookDestination: URL {
        home.appendingPathComponent(".claude/hooks/mainline-pr-capture-hook.py")
    }
    static var claudeSettingsURL: URL {
        home.appendingPathComponent(".claude/settings.json")
    }
    static var ampPluginDestination: URL {
        home.appendingPathComponent(".config/amp/plugins/mainline-session-capture.ts")
    }

    /// The exact command string the Claude Code `PostToolUse` entry carries, and how an
    /// existing entry (ours, from any earlier install) is found — same rule as
    /// `install-claude-hook.sh`'s jq filter (`index($cmd)`). Resolved through
    /// `resolvingSymlinksInPath()`, matching the shell installer's own `cd "$HOOKS_DIR" &&
    /// pwd` canonicalization: `~` can be reached through a symlinked or firmlinked path that
    /// differs from `FileManager.homeDirectoryForCurrentUser`'s raw string, and an
    /// unresolved mismatch here would make this installer never recognize an entry the shell
    /// script already wrote, duplicating the PostToolUse entry instead of replacing it.
    private static func claudeCommand() -> String {
        "python3 \"\(claudeHookDestination.resolvingSymlinksInPath().path)\""
    }

    // MARK: Bundled resources

    /// The copy of the hook bundled into this build of Mainline — `Bundle.main`'s
    /// `hooks/claude/pr-capture-hook.py` / `hooks/amp/mainline-session-capture.ts`.
    private static func bundledURL(for agent: HookAgent) -> URL? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let subpath: String
        switch agent {
        case .claude: subpath = "hooks/claude/pr-capture-hook.py"
        case .amp: subpath = "hooks/amp/mainline-session-capture.ts"
        }
        let url = resources.appendingPathComponent(subpath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private static func bundledData(for agent: HookAgent) -> Data? {
        bundledURL(for: agent).flatMap { try? Data(contentsOf: $0) }
    }

    private static func bundledResourceName(for agent: HookAgent) -> String {
        switch agent {
        case .claude: return "pr-capture-hook.py"
        case .amp: return "mainline-session-capture.ts"
        }
    }

    // MARK: Status

    static func status(for agent: HookAgent) -> HookInstallStatus {
        switch agent {
        case .claude: return claudeStatus()
        case .amp: return ampStatus()
        }
    }

    private static func claudeStatus() -> HookInstallStatus {
        let fm = FileManager.default
        let scriptExists = fm.fileExists(atPath: claudeHookDestination.path)
        // A settings.json that exists but won't parse means the entry can't be confirmed
        // either way; `.outdated` is the honest answer (not `.installed`, which would hide
        // the problem, and not `.notInstalled`, which would offer to merge into it — see
        // `readClaudeSettings`'s doc comment for why that merge must never happen silently).
        guard let settings = readClaudeSettingsForStatus() else { return .outdated }
        let entryPresent = HookSettingsMerge.hasEntry(settings, command: claudeCommand())
        guard scriptExists || entryPresent else { return .notInstalled }
        guard scriptExists, entryPresent else { return .outdated }
        guard let bundled = bundledData(for: .claude),
              let installed = try? Data(contentsOf: claudeHookDestination),
              installed == bundled else { return .outdated }
        return .installed
    }

    private static func ampStatus() -> HookInstallStatus {
        guard FileManager.default.fileExists(atPath: ampPluginDestination.path) else { return .notInstalled }
        guard let bundled = bundledData(for: .amp),
              let installed = try? Data(contentsOf: ampPluginDestination),
              installed == bundled else { return .outdated }
        return .installed
    }

    // MARK: Install

    static func install(_ agent: HookAgent) -> Result<Void, HookInstallError> {
        switch agent {
        case .claude: return installClaude()
        case .amp: return installAmp()
        }
    }

    private static func installClaude() -> Result<Void, HookInstallError> {
        guard let bundled = bundledData(for: .claude) else {
            return .failure(.bundledResourceMissing(bundledResourceName(for: .claude)))
        }
        do {
            let current = try readClaudeSettings()
            try writeExecutable(bundled, to: claudeHookDestination)
            let merged = HookSettingsMerge.installing(current, command: claudeCommand())
            try writeJSON(merged, to: claudeSettingsURL)
            return .success(())
        } catch let error as HookInstallError {
            return .failure(error)
        } catch {
            return .failure(.io("install the Claude Code hook", error))
        }
    }

    private static func installAmp() -> Result<Void, HookInstallError> {
        guard let bundled = bundledData(for: .amp) else {
            return .failure(.bundledResourceMissing(bundledResourceName(for: .amp)))
        }
        do {
            try writeFile(bundled, to: ampPluginDestination)
            return .success(())
        } catch {
            return .failure(.io("install the Amp plugin", error))
        }
    }

    // MARK: Uninstall

    static func uninstall(_ agent: HookAgent) -> Result<Void, HookInstallError> {
        switch agent {
        case .claude: return uninstallClaude()
        case .amp: return uninstallAmp()
        }
    }

    private static func uninstallClaude() -> Result<Void, HookInstallError> {
        do {
            let removed = HookSettingsMerge.uninstalling(try readClaudeSettings(), command: claudeCommand())
            try writeJSON(removed, to: claudeSettingsURL)
            if FileManager.default.fileExists(atPath: claudeHookDestination.path) {
                try FileManager.default.removeItem(at: claudeHookDestination)
            }
            return .success(())
        } catch let error as HookInstallError {
            return .failure(error)
        } catch {
            return .failure(.io("uninstall the Claude Code hook", error))
        }
    }

    private static func uninstallAmp() -> Result<Void, HookInstallError> {
        do {
            if FileManager.default.fileExists(atPath: ampPluginDestination.path) {
                try FileManager.default.removeItem(at: ampPluginDestination)
            }
            return .success(())
        } catch {
            return .failure(.io("uninstall the Amp plugin", error))
        }
    }

    // MARK: File I/O

    /// `~/.claude/settings.json` as a JSON object: `[:]` when the file doesn't exist (the
    /// shell installer's own `[[ ! -f ]] → echo '{}'`), its parsed contents otherwise.
    /// Throws `.malformedSettingsFile` when the file EXISTS but fails to parse as a JSON
    /// object, rather than silently substituting `[:]` — a hand-edited settings.json with a
    /// typo is common, and every write here goes through `HookSettingsMerge`, which operates
    /// on whatever this returns, so treating "can't parse" the same as "empty" would merge
    /// our entry into `[:]` and write THAT over the user's file, discarding every other key
    /// (model, env, permissions, unrelated hooks…) they had — reported as a successful
    /// install. Throwing here instead means install/uninstall surfaces that as an error and
    /// never touches the file.
    private static func readClaudeSettings() throws -> [String: Any] {
        guard let data = try? Data(contentsOf: claudeSettingsURL) else { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { throw HookInstallError.malformedSettingsFile }
        return dict
    }

    /// Best-effort read for `status(for:)`, which must return one of the three
    /// `HookInstallStatus` cases and never throw: a `nil` here (the file exists but is
    /// unparsable) is treated as "can't confirm the settings.json entry", which folds into
    /// `.outdated` in `claudeStatus()` so Settings surfaces it as needing attention rather
    /// than silently reporting `.installed` or `.notInstalled`.
    private static func readClaudeSettingsForStatus() -> [String: Any]? {
        try? readClaudeSettings()
    }

    private static func writeJSON(_ object: [String: Any], to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func writeFile(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func writeExecutable(_ data: Data, to url: URL) throws {
        try writeFile(data, to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
