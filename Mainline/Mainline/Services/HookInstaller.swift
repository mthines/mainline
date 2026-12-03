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
    case io(String, Error)

    var errorDescription: String? {
        switch self {
        case .bundledResourceMissing(let name):
            return "Mainline isn't carrying its own copy of \(name) — reinstall the app."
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
    /// `install-claude-hook.sh`'s jq filter (`index($cmd)`).
    private static func claudeCommand() -> String {
        "python3 \"\(claudeHookDestination.path)\""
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
        let entryPresent = HookSettingsMerge.hasEntry(readClaudeSettings(), command: claudeCommand())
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
            try writeExecutable(bundled, to: claudeHookDestination)
            let merged = HookSettingsMerge.installing(readClaudeSettings(), command: claudeCommand())
            try writeJSON(merged, to: claudeSettingsURL)
            return .success(())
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
            let removed = HookSettingsMerge.uninstalling(readClaudeSettings(), command: claudeCommand())
            try writeJSON(removed, to: claudeSettingsURL)
            if FileManager.default.fileExists(atPath: claudeHookDestination.path) {
                try FileManager.default.removeItem(at: claudeHookDestination)
            }
            return .success(())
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

    /// `~/.claude/settings.json` as a JSON object, or `[:]` when it doesn't exist, is empty,
    /// or isn't a JSON object (callers merge into `[:]` rather than fail, same as the shell
    /// installer's `[[ ! -f ]] → echo '{}'`). A genuinely malformed existing file is left
    /// alone on write only if parsing it is also what callers do before writing — which it
    /// is: every write here goes through `HookSettingsMerge`, which operates on this same
    /// best-effort snapshot, so a malformed file is replaced with a fresh one carrying just
    /// our entry rather than aborting the install.
    private static func readClaudeSettings() -> [String: Any] {
        guard let data = try? Data(contentsOf: claudeSettingsURL),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return [:] }
        return dict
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
