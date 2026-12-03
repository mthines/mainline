import Foundation

/// Pure JSON-merge logic for `~/.claude/settings.json`'s `hooks.PostToolUse` array — the
/// part of the one-click installer (`HookInstaller.swift`) that can be tested without
/// touching the filesystem. Mirrors `hooks/claude/install-claude-hook.sh`'s jq filter
/// exactly: every OTHER `PostToolUse` matcher/hook is left alone, an earlier entry for the
/// SAME command is replaced rather than duplicated (found by exact command match, the same
/// rule the shell installer's jq uses), and the file's other top-level keys are untouched.
///
/// Operates on `[String: Any]` (the shape `JSONSerialization` already produces/consumes)
/// so `HookInstaller` only needs to read the file, call these, and write the result back —
/// no custom Codable model for a user's arbitrary `settings.json`.
///
/// `PostToolUse` is handled element-by-element as `[Any]`, never downcast in one shot to
/// `[[String: Any]]`: Swift's conditional array downcast is all-or-nothing, so a single
/// entry in an unexpected shape (anything this code doesn't recognize — a future hook kind,
/// a hand-edited entry) would make `as? [[String: Any]]` fail for the WHOLE array, silently
/// discarding every sibling entry alongside it on the next install/uninstall. Walking the
/// array as `[Any]` and testing each element on its own means an entry this code can't read
/// is simply never recognized as "ours" (so it is never matched or removed) and is passed
/// through untouched in the result, exactly like every other entry it doesn't own.
enum HookSettingsMerge {
    /// Adds (or replaces) the `PostToolUse` entry that runs `command` on the `Bash` tool.
    /// `root` may be `[:]` when `settings.json` doesn't exist yet or holds `{}`.
    static func installing(_ root: [String: Any], command: String) -> [String: Any] {
        var root = root
        var hooks = (root["hooks"] as? [String: Any]) ?? [:]
        var postToolUse = (hooks["PostToolUse"] as? [Any]) ?? []
        postToolUse = withoutEntry(postToolUse, command: command)
        postToolUse.append(["matcher": "Bash", "hooks": [["type": "command", "command": command]]])
        hooks["PostToolUse"] = postToolUse
        root["hooks"] = hooks
        return root
    }

    /// Removes the `PostToolUse` entry for `command`, leaving every other key and entry as is.
    /// A no-op when `root` has no `hooks.PostToolUse` or no matching entry.
    static func uninstalling(_ root: [String: Any], command: String) -> [String: Any] {
        var root = root
        guard var hooks = root["hooks"] as? [String: Any],
              let postToolUse = hooks["PostToolUse"] as? [Any] else { return root }
        hooks["PostToolUse"] = withoutEntry(postToolUse, command: command)
        root["hooks"] = hooks
        return root
    }

    /// Whether `root` already carries a `PostToolUse` entry running exactly `command`.
    static func hasEntry(_ root: [String: Any], command: String) -> Bool {
        guard let hooks = root["hooks"] as? [String: Any],
              let postToolUse = hooks["PostToolUse"] as? [Any] else { return false }
        return postToolUse.contains { matches($0, command: command) }
    }

    private static func withoutEntry(_ postToolUse: [Any], command: String) -> [Any] {
        postToolUse.filter { !matches($0, command: command) }
    }

    /// `entry` is untyped on purpose (see the type's doc comment): anything that isn't the
    /// `{matcher, hooks: [{type, command}]}` shape this installer writes is never "ours", so
    /// it never matches and is left exactly as found.
    private static func matches(_ entry: Any, command: String) -> Bool {
        guard let dict = entry as? [String: Any],
              let subHooks = dict["hooks"] as? [Any] else { return false }
        return subHooks.contains { ($0 as? [String: Any])?["command"] as? String == command }
    }
}

#if DEBUG
enum HookSettingsMergeChecks {
    static func run() {
        let cmd = "python3 \"/Users/alice/.claude/hooks/mainline-pr-capture-hook.py\""

        // Installing into an empty file.
        let fromEmpty = HookSettingsMerge.installing([:], command: cmd)
        assert(HookSettingsMerge.hasEntry(fromEmpty, command: cmd), "installing into {} adds the entry")
        let postToolUse = (fromEmpty["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(postToolUse?.count == 1, "exactly one entry from an empty file")

        // Installing beside an unrelated PostToolUse matcher and an unrelated top-level key:
        // both must survive untouched. Built step by step (not as one nested literal) so
        // every value's type is unambiguous to the compiler.
        let echoHook: [String: Any] = ["type": "command", "command": "echo hi"]
        let writeEntry: [String: Any] = ["matcher": "Write", "hooks": [echoHook]]
        let preHook: [String: Any] = ["type": "command", "command": "echo pre"]
        let preEntry: [String: Any] = ["matcher": "Bash", "hooks": [preHook]]
        var otherHooks: [String: Any] = [:]
        otherHooks["PostToolUse"] = [writeEntry]
        otherHooks["PreToolUse"] = [preEntry]
        var other: [String: Any] = [:]
        other["model"] = "opus"
        other["hooks"] = otherHooks
        let merged = HookSettingsMerge.installing(other, command: cmd)
        assert(merged["model"] as? String == "opus", "an unrelated top-level key is untouched")
        let mergedHooks = merged["hooks"] as? [String: Any]
        assert((mergedHooks?["PreToolUse"] as? [Any])?.count == 1, "a different hook type is untouched")
        let mergedPTU = mergedHooks?["PostToolUse"] as? [Any]
        assert(mergedPTU?.count == 2, "the unrelated Write matcher survives alongside the new entry")
        assert(mergedPTU?.contains { ($0 as? [String: Any])?["matcher"] as? String == "Write" } == true,
               "the unrelated matcher's own entry is unchanged")

        // Re-installing never duplicates.
        let installedTwice = HookSettingsMerge.installing(merged, command: cmd)
        let twicePTU = (installedTwice["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(twicePTU?.count == 2, "re-running install never adds a duplicate entry")

        // A different command (e.g. after the user's home directory changed) is a separate entry,
        // not a replacement — HookInstaller always recomputes `command` from the live home
        // directory, so this only matters if a stale entry from elsewhere exists; still must not collide.
        let otherCmd = "python3 \"/Users/bob/.claude/hooks/mainline-pr-capture-hook.py\""
        let withBoth = HookSettingsMerge.installing(merged, command: otherCmd)
        let bothPTU = (withBoth["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(bothPTU?.count == 3, "a different command is a distinct entry")
        assert(HookSettingsMerge.hasEntry(withBoth, command: cmd), "the original command's entry is still present")
        assert(HookSettingsMerge.hasEntry(withBoth, command: otherCmd), "the new command's entry is present")

        // Uninstalling removes only our entry.
        let uninstalled = HookSettingsMerge.uninstalling(merged, command: cmd)
        assert(!HookSettingsMerge.hasEntry(uninstalled, command: cmd), "uninstall removes the entry")
        let afterUninstallPTU = (uninstalled["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(afterUninstallPTU?.count == 1, "the unrelated Write matcher survives uninstall")
        assert(uninstalled["model"] as? String == "opus", "uninstall never touches unrelated top-level keys")

        // Uninstalling from a file with no hooks at all is a no-op, not a crash.
        let noop = HookSettingsMerge.uninstalling([:], command: cmd)
        assert((noop as NSDictionary) == ([:] as NSDictionary), "uninstalling from an empty file changes nothing")

        // An entry in a shape this installer doesn't recognize (a future hook kind, or a
        // hand-edited one) is never "ours": it must never match, and it must survive both
        // install and uninstall untouched instead of silently vanishing with its siblings —
        // this is the regression the array-of-Any walk (not a one-shot [[String: Any]] cast)
        // exists to prevent.
        let weirdEntry: Any = ["matcher": "Bash", "hooks": "not-an-array"]  // hooks is a String, not [Any]
        var weirdHooks: [String: Any] = [:]
        weirdHooks["PostToolUse"] = [weirdEntry]
        var weirdRoot: [String: Any] = [:]
        weirdRoot["hooks"] = weirdHooks
        let afterInstallWithWeird = HookSettingsMerge.installing(weirdRoot, command: cmd)
        let weirdPTU = (afterInstallWithWeird["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(weirdPTU?.count == 2, "an unrecognized entry survives install alongside the new one, got \(weirdPTU?.count ?? -1)")
        let afterUninstallWithWeird = HookSettingsMerge.uninstalling(afterInstallWithWeird, command: cmd)
        let weirdPTU2 = (afterUninstallWithWeird["hooks"] as? [String: Any])?["PostToolUse"] as? [Any]
        assert(weirdPTU2?.count == 1, "the unrecognized entry survives uninstall too, got \(weirdPTU2?.count ?? -1)")

        print("HOOK SETTINGS MERGE CHECKS OK")
    }
}
#endif
