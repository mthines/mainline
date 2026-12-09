import Foundation
import Combine
import AppKit
import Carbon.HIToolbox

// MARK: - MenuBarMetric

/// What the menu-bar badge counts. User-configurable in Settings.
enum MenuBarMetric: String, CaseIterable, Identifiable {
    case needsAHuman        // PRs in the "Needs a Human" bucket
    case failingCI          // open PRs with failing/errored CI
    case reviewRequests     // PRs where the user is a requested reviewer
    case unread             // PRs the user hasn't looked at yet
    case totalOpen          // all open (non-merged, non-closed) PRs (default)

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .needsAHuman:    return "Needs attention"
        case .failingCI:      return "Failing CI"
        case .reviewRequests: return "Review Requests"
        case .unread:         return "Unread"
        case .totalOpen:      return "Total Open"
        }
    }
}

// MARK: - ForMeReviewFilter

/// Which lifecycle state the deck lists. `open` is the live triage deck; `merged` /
/// `closed` (closed WITHOUT merging) are on-demand, display-only lists fetched when
/// chosen (`PRManager.refreshFinished`) and never enter the diff baseline.
enum PRStateFilter: String, CaseIterable, Identifiable {
    case open, merged, closed
    var id: String { rawValue }
    var label: String {
        switch self {
        case .open:   return "Open"
        case .merged: return "Merged"
        case .closed: return "Closed"
        }
    }
}

/// Sub-filter for the "For me" tab: narrow the visible PRs by how the review
/// was requested. Default `.all` shows both direct and team requests.
enum ForMeReviewFilter: String, CaseIterable, Identifiable {
    case all
    case direct
    case team

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .all:    return "All"
        case .direct: return "Direct"
        case .team:   return "Team"
        }
    }
}

// MARK: - InAppShortcut

/// All configurable in-popover keyboard shortcuts. Each case maps to one deck
/// action. The default key assignments are baked into `InAppShortcutBindings`.
enum InAppShortcut: String, CaseIterable, Identifiable, Codable {
    case navigateDown
    case navigateUp
    case peek
    case merge
    case markReady
    case refresh
    case openPreview
    case snooze
    case markSeen
    case dismiss
    case multiSelectToggle
    case toggleDrafts
    case toggleMute
    case copyLink
    case copyBranch
    case togglePin
    case search
    case runPrompt
    case openAgentSession
    case addComment
    case undo

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .navigateDown:     return "Navigate Down"
        case .navigateUp:       return "Navigate Up"
        case .peek:             return "Peek (Space)"
        case .merge:            return "Merge PR"
        case .markReady:        return "Mark Ready for Review"
        case .refresh:          return "Refresh"
        case .openPreview:      return "Open Preview"
        case .snooze:           return "Postpone"
        case .markSeen:         return "Mark Seen"
        case .dismiss:          return "Dismiss"
        case .multiSelectToggle: return "Toggle Multi-Select"
        case .toggleDrafts:     return "Toggle Drafts"
        case .toggleMute:       return "Mute / Move Up (Inbox)"
        case .copyLink:         return "Copy Link"
        case .copyBranch:       return "Copy Branch Name"
        case .togglePin:        return "Pin / Unpin"
        case .search:           return "Find / Search"
        case .runPrompt:        return "Run Prompt Template"
        case .openAgentSession: return "Open Agent Session"
        case .addComment:       return "Post Comment Template"
        case .undo:             return "Undo (⌘+key)"
        }
    }

    var defaultKey: String {
        switch self {
        case .navigateDown:     return "j"
        case .navigateUp:       return "k"
        case .peek:             return " "
        case .merge:            return "m"
        case .markReady:        return "t"   // moved off "f" (now Search); "t" is a free left-hand key
        case .refresh:          return "r"
        case .openPreview:      return "e"   // NEW default (was "p")
        case .snooze:           return "s"
        case .markSeen:         return "n"   // NEW default (was "e")
        case .dismiss:          return "x"
        case .multiSelectToggle: return "v"
        case .toggleDrafts:     return "d"
        case .toggleMute:       return "q"   // "quiet" — left-hand key (see left-hand default policy)
        case .copyLink:         return "c"   // "copy" — left-hand key (see left-hand default policy)
        case .copyBranch:       return "c"   // ⇧C (see `InAppShortcutBindings.defaults`)
        case .togglePin:        return "p"   // "pin" — mnemonic (right-hand exception, like M/N)
        case .search:           return "f"   // "find" — mnemonic (freed by moving Mark Ready to "t")
        case .runPrompt:        return "a"   // "agent" — left-hand key (see left-hand default policy)
        case .openAgentSession: return "d"
        case .addComment:       return "w"   // "write" — left-hand key (see left-hand default policy)
        case .undo:             return "z"
        }
    }

    var symbolName: String {
        switch self {
        case .navigateDown:     return "arrow.down"
        case .navigateUp:       return "arrow.up"
        case .peek:             return "rectangle.stack"
        case .merge:            return "arrow.triangle.merge"
        case .markReady:        return "paperplane"
        case .refresh:          return "arrow.clockwise"
        case .openPreview:      return "globe"
        case .snooze:           return "clock"
        case .markSeen:         return "eye"
        case .dismiss:          return "xmark"
        case .multiSelectToggle: return "checkmark.circle"
        case .toggleDrafts:     return "pencil.circle"
        case .toggleMute:       return "arrow.down.circle"
        case .copyLink:         return "link"
        case .copyBranch:       return "doc.on.doc"
        case .togglePin:        return "pin"
        case .search:           return "magnifyingglass"
        case .runPrompt:        return "terminal"
        case .openAgentSession: return "bubble.left.and.bubble.right"
        case .addComment:       return "text.bubble"
        case .undo:             return "arrow.uturn.backward"
        }
    }
}

// MARK: - Key hints (the footer legend)

/// What the keyboard is acting on right now. The legend lists only the keys that apply.
struct KeyFocusState: Equatable {
    enum Kind: Equatable { case none, pr, issue }
    var kind: Kind = .none
    var prReadyToMerge = false
    var prHasPreview = false
    var issueArchived = false
}

struct KeyHint: Equatable {
    let glyph: String
    let label: String
    var text: String { "\(glyph) \(label)" }
}

/// The single place that decides which keys the legend shows. Pure: glyphs come from the
/// LIVE bindings (never stale), unbound shortcuts are skipped, and a verb that cannot act
/// on the focused row (merge on an unmergeable PR, preview on a PR with none, PR verbs on
/// an issue) is not offered.
enum KeyHints {
    static func hints(for focus: KeyFocusState, tab: ReviewTab, writeActionsEnabled: Bool,
                      bindings b: InAppShortcutBindings) -> [KeyHint] {
        func glyph(_ shortcut: InAppShortcut) -> String? {
            let binding = b.binding(for: shortcut)
            return binding.key.isEmpty ? nil : MainlineSettings.glyph(for: binding)
        }
        var out: [KeyHint] = []
        func add(_ shortcut: InAppShortcut, _ label: String) {
            if let g = glyph(shortcut) { out.append(KeyHint(glyph: g, label: label)) }
        }
        if let down = glyph(.navigateDown), let up = glyph(.navigateUp) {
            out.append(KeyHint(glyph: "\(down)/\(up)", label: "move"))
        }
        switch focus.kind {
        case .issue:
            out.append(KeyHint(glyph: "↵", label: "open"))
            add(.markSeen, "seen")
            add(.dismiss, focus.issueArchived ? "restore" : "archive")
            add(.toggleMute, "mute")
            add(.runPrompt, "agent")
            add(.copyLink, "copy link")
        case .pr:
            add(.peek, "peek")
            out.append(KeyHint(glyph: "↵", label: "open"))
            add(.search, "find")
            add(.togglePin, "pin")
            add(.runPrompt, "agent")
            if writeActionsEnabled { add(.addComment, "comment") }
            if focus.prHasPreview { add(.openPreview, "preview") }
            if focus.prReadyToMerge { add(.merge, "merge") }
            add(.snooze, "later")
            if tab == .inbox { add(.toggleMute, "mute") }
            add(.undo, "undo")
        case .none:
            add(.search, "find")
        }
        out.append(KeyHint(glyph: "right-click ▸", label: "all"))
        return out
    }
}

/// Where the focused row publishes its kind. Its own object (not `PRManager`) so a J/K
/// press re-renders only the legend, never the deck.
@MainActor
final class KeyFocusStore: ObservableObject {
    @Published var deck = KeyFocusState()
    @Published var issues = KeyFocusState()
}

#if DEBUG
enum KeyHintChecks {
    static func run() {
        ShortcutBindingChecks.run()
        let b = InAppShortcutBindings.defaults
        func labels(_ f: KeyFocusState, tab: ReviewTab = .inbox, write: Bool = false) -> [String] {
            KeyHints.hints(for: f, tab: tab, writeActionsEnabled: write, bindings: b).map(\.label)
        }
        let issue = labels(KeyFocusState(kind: .issue))
        assert(issue == ["move", "open", "seen", "archive", "mute", "agent", "copy link", "all"], "issue legend: \(issue)")
        assert(labels(KeyFocusState(kind: .issue, issueArchived: true)).contains("restore"), "archived issue offers restore")
        let plain = labels(KeyFocusState(kind: .pr))
        assert(!plain.contains("merge") && !plain.contains("preview") && !plain.contains("comment"),
               "merge/preview/comment are offered only when they can act: \(plain)")
        let full = labels(KeyFocusState(kind: .pr, prReadyToMerge: true, prHasPreview: true), write: true)
        assert(full.contains("merge") && full.contains("preview") && full.contains("comment"), "state-gated verbs appear")
        assert(!labels(KeyFocusState(kind: .pr), tab: .forMe).contains("mute"), "mute is an Inbox verb")
        assert(!plain.contains("archive") && !issue.contains("merge"), "verbs never cross row kinds")
        assert(KeyHints.hints(for: KeyFocusState(kind: .issue), tab: .issues, writeActionsEnabled: false, bindings: b)
                .first?.glyph == "\(MainlineSettings.glyph(for: b.binding(for: .navigateDown)))/\(MainlineSettings.glyph(for: b.binding(for: .navigateUp)))",
               "move glyph follows the bindings")
    }
}
#endif

// MARK: - ShortcutBinding

/// A per-action binding: one base key character plus an optional modifier set.
/// Mirrors the global-hotkey storage pattern (`NSEvent.ModifierFlags.rawValue` as
/// `UInt`). Defaults to bare (no modifiers). Hashable so clash detection can key
/// on the composite (key + modifiers) instead of the bare key alone.
struct ShortcutBinding: Equatable, Hashable {
    var key: String
    /// Stored as `NSEvent.ModifierFlags.rawValue`, mirroring the global shortcut.
    var modifiers: UInt = 0

    /// Modifier flags relevant to in-app shortcuts: ⌘⇧⌃⌥ only.
    /// Caps-lock, numeric-pad, and function keys are ignored.
    static let relevantModifierMask: NSEvent.ModifierFlags = [.command, .shift, .control, .option]

    /// Reconstructs `NSEvent.ModifierFlags` from the stored raw value,
    /// masked to device-independent then to the relevant subset.
    var modifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiers)
            .intersection(.deviceIndependentFlagsMask)
            .intersection(Self.relevantModifierMask)
    }
}

// Codable conformance: encode as { "key": "z", "modifiers": 256 }.
// Decode supports both the new object shape and the legacy v1.25.0 bare-string
// shape (where only the key was stored); the caller applies undo migration.
extension ShortcutBinding: Codable {
    enum CodingKeys: String, CodingKey { case key, modifiers }

    init(from decoder: Decoder) throws {
        // New-shape: {"key":"z","modifiers":256}
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        modifiers = try container.decodeIfPresent(UInt.self, forKey: .modifiers) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(key, forKey: .key)
        try container.encode(modifiers, forKey: .modifiers)
    }
}

// MARK: - InAppShortcutBindings

/// Codable struct holding one `ShortcutBinding` (key + modifier set) per
/// configurable in-app shortcut. Persisted as JSON in UserDefaults under
/// `shortcutBindings`. Custom `Codable` decodes BOTH the new object shape and
/// the v1.25.0 legacy bare-string shape for backward compatibility. Defaults
/// match factory assignments; undo defaults to ⌘Z (modifiers = .command).
struct InAppShortcutBindings: Equatable {
    var navigateDown:    ShortcutBinding
    var navigateUp:      ShortcutBinding
    var peek:            ShortcutBinding
    var merge:           ShortcutBinding
    var markReady:       ShortcutBinding
    var refresh:         ShortcutBinding
    var openPreview:     ShortcutBinding
    var snooze:          ShortcutBinding
    var markSeen:        ShortcutBinding
    var dismiss:         ShortcutBinding
    var multiSelectToggle: ShortcutBinding
    var toggleDrafts:    ShortcutBinding
    var toggleMute:      ShortcutBinding
    var copyLink:        ShortcutBinding
    var copyBranch:      ShortcutBinding
    var togglePin:       ShortcutBinding
    var search:          ShortcutBinding
    var runPrompt:       ShortcutBinding
    var openAgentSession: ShortcutBinding
    var addComment:      ShortcutBinding
    var undo:            ShortcutBinding

    /// Factory defaults include ⇧D for drafts, ⇧C for branch, and ⌘Z for undo.
    static let defaults: InAppShortcutBindings = {
        let cmdRaw = NSEvent.ModifierFlags.command.rawValue
        return InAppShortcutBindings(
            navigateDown:    ShortcutBinding(key: "j"),
            navigateUp:      ShortcutBinding(key: "k"),
            peek:            ShortcutBinding(key: " "),
            merge:           ShortcutBinding(key: "m"),
            markReady:       ShortcutBinding(key: "t"),   // moved off "f" (now Search)
            refresh:         ShortcutBinding(key: "r"),
            openPreview:     ShortcutBinding(key: "e"),
            snooze:          ShortcutBinding(key: "s"),
            markSeen:        ShortcutBinding(key: "n"),
            dismiss:         ShortcutBinding(key: "x"),
            multiSelectToggle: ShortcutBinding(key: "v"),
            toggleDrafts:    ShortcutBinding(key: "d", modifiers: NSEvent.ModifierFlags.shift.rawValue),
            toggleMute:      ShortcutBinding(key: "q"),
            copyLink:        ShortcutBinding(key: "c"),
            copyBranch:      ShortcutBinding(key: "c", modifiers: NSEvent.ModifierFlags.shift.rawValue),
            togglePin:       ShortcutBinding(key: "p"),
            search:          ShortcutBinding(key: "f"),
            runPrompt:       ShortcutBinding(key: "a"),
            openAgentSession: ShortcutBinding(key: "d"),
            addComment:      ShortcutBinding(key: "w"),
            undo:            ShortcutBinding(key: "z", modifiers: cmdRaw)
        )
    }()

    /// Returns the binding for a given shortcut.
    func binding(for shortcut: InAppShortcut) -> ShortcutBinding {
        switch shortcut {
        case .navigateDown:      return navigateDown
        case .navigateUp:        return navigateUp
        case .peek:              return peek
        case .merge:             return merge
        case .markReady:         return markReady
        case .refresh:           return refresh
        case .openPreview:       return openPreview
        case .snooze:            return snooze
        case .markSeen:          return markSeen
        case .dismiss:           return dismiss
        case .multiSelectToggle: return multiSelectToggle
        case .toggleDrafts:      return toggleDrafts
        case .toggleMute:        return toggleMute
        case .copyLink:          return copyLink
        case .copyBranch:        return copyBranch
        case .togglePin:         return togglePin
        case .search:            return search
        case .runPrompt:         return runPrompt
        case .openAgentSession:  return openAgentSession
        case .addComment:        return addComment
        case .undo:              return undo
        }
    }

    /// Mutates the binding for a given shortcut.
    mutating func setBinding(_ binding: ShortcutBinding, for shortcut: InAppShortcut) {
        switch shortcut {
        case .navigateDown:      navigateDown    = binding
        case .navigateUp:        navigateUp      = binding
        case .peek:              peek            = binding
        case .merge:             merge           = binding
        case .markReady:         markReady       = binding
        case .refresh:           refresh         = binding
        case .openPreview:       openPreview     = binding
        case .snooze:            snooze          = binding
        case .markSeen:          markSeen        = binding
        case .dismiss:           dismiss         = binding
        case .multiSelectToggle: multiSelectToggle = binding
        case .toggleDrafts:      toggleDrafts    = binding
        case .toggleMute:        toggleMute      = binding
        case .copyLink:          copyLink        = binding
        case .copyBranch:        copyBranch      = binding
        case .togglePin:         togglePin       = binding
        case .search:            search          = binding
        case .runPrompt:         runPrompt       = binding
        case .openAgentSession:  openAgentSession = binding
        case .addComment:        addComment      = binding
        case .undo:              undo            = binding
        }
    }

    /// Convenience shim: returns the bound key character for a shortcut.
    /// Kept for existing call sites; equivalent to `binding(for:).key`.
    func key(for shortcut: InAppShortcut) -> String {
        binding(for: shortcut).key
    }

    /// Convenience shim: updates only the key character, preserving modifiers.
    mutating func setKey(_ key: String, for shortcut: InAppShortcut) {
        var b = binding(for: shortcut)
        b.key = key
        setBinding(b, for: shortcut)
    }

    /// Returns the set of shortcuts involved in a clash. A clash is equality of
    /// BOTH the base key AND the modifier set — `E` and `⌘E` are NOT a clash;
    /// two `⌘E` bindings ARE. Shortcuts with an empty key are skipped.
    var clashingShortcuts: Set<InAppShortcut> {
        var bindingToShortcuts: [ShortcutBinding: [InAppShortcut]] = [:]
        for shortcut in InAppShortcut.allCases {
            let b = binding(for: shortcut)
            guard !b.key.isEmpty else { continue }
            bindingToShortcuts[b, default: []].append(shortcut)
        }
        var clashing = Set<InAppShortcut>()
        for (_, shortcuts) in bindingToShortcuts where shortcuts.count > 1 {
            shortcuts.forEach { clashing.insert($0) }
        }
        return clashing
    }

    /// True when no two shortcuts share the same (key + modifiers) pair.
    var isValid: Bool { clashingShortcuts.isEmpty }
}

// MARK: - InAppShortcutBindings Codable

extension InAppShortcutBindings: Codable {
    /// CodingKeys match the persisted JSON field names (unchanged from v1.25.0
    /// so existing stored data continues to decode).
    enum CodingKeys: String, CodingKey {
        case navigateDown, navigateUp, peek, merge, markReady, refresh, openPreview,
             snooze, markSeen, dismiss, multiSelectToggle, toggleDrafts,
             toggleMute, copyLink, copyBranch, togglePin, search, runPrompt, openAgentSession, addComment, undo
    }

    /// Decode either the new `ShortcutBinding` object shape or the v1.25.0
    /// legacy bare-string shape.  Missing fields fall back to the factory
    /// default for that action.
    ///
    /// Migration rule for `undo`:
    ///   - Legacy bare-string (e.g. `"undo":"z"`) → modifiers set to `.command`
    ///     so ⌘Z behavior is preserved for v1.25.0 users.
    ///   - New object shape with explicit `modifiers` → used as-is.
    ///   - Absent entirely → factory default ⌘Z.
    init(from decoder: Decoder) throws {
        let d = InAppShortcutBindings.defaults
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let cmdRaw = NSEvent.ModifierFlags.command.rawValue

        // Helper: try to decode as ShortcutBinding first; on failure try bare String.
        func decodeBinding(_ key: CodingKeys, default def: ShortcutBinding) throws -> ShortcutBinding {
            if let b = try? container.decodeIfPresent(ShortcutBinding.self, forKey: key) {
                return b
            }
            if let s = try? container.decodeIfPresent(String.self, forKey: key) {
                return ShortcutBinding(key: s.lowercased(), modifiers: 0)
            }
            return def
        }

        navigateDown    = try decodeBinding(.navigateDown,    default: d.navigateDown)
        navigateUp      = try decodeBinding(.navigateUp,      default: d.navigateUp)
        peek            = try decodeBinding(.peek,            default: d.peek)
        merge           = try decodeBinding(.merge,           default: d.merge)
        markReady       = try decodeBinding(.markReady,       default: d.markReady)
        refresh         = try decodeBinding(.refresh,         default: d.refresh)
        openPreview     = try decodeBinding(.openPreview,     default: d.openPreview)
        snooze          = try decodeBinding(.snooze,          default: d.snooze)
        markSeen        = try decodeBinding(.markSeen,        default: d.markSeen)
        dismiss         = try decodeBinding(.dismiss,         default: d.dismiss)
        multiSelectToggle = try decodeBinding(.multiSelectToggle, default: d.multiSelectToggle)
        toggleDrafts    = try decodeBinding(.toggleDrafts,    default: d.toggleDrafts)
        toggleMute      = try decodeBinding(.toggleMute,      default: d.toggleMute)
        copyBranch      = try decodeBinding(.copyBranch,      default: d.copyBranch)

        // `copyLink` is new (C copies the link; the branch name moved to ⇧C). On upgrade
        // the stored JSON has no `.copyLink` key and `copyBranch` is still the old bare
        // "c", which would clash with copyLink's "c" default — relocate copyBranch to ⇧C.
        // A copyBranch the user deliberately rebound is left alone. copyLink itself is
        // decoded last (below), once every other binding is known, so its clash check
        // sees them all.
        if !container.contains(.copyLink), copyBranch == ShortcutBinding(key: "c") {
            copyBranch = d.copyBranch
        }

        // Search + pin migration. `search` and `togglePin` were introduced together;
        // `search`'s default key is "f", which was `markReady`'s default before this
        // version. An existing user's stored JSON has no `.search` key AND still has
        // markReady = bare "f" — so decoding `search` to its "f" default would CLASH
        // with markReady. Detect the upgrade (search key absent) and, only when
        // markReady is still the old bare "f", relocate it to the new "t" default so
        // "f" is free for Search. A user who deliberately rebound markReady to
        // something else keeps their choice; a user who already has a `.search` key
        // (re-save on this version) skips the migration entirely.
        let isUpgrade = !container.contains(.search)
        if isUpgrade, markReady == ShortcutBinding(key: "f") {
            markReady = d.markReady   // "t"
        }
        togglePin = try decodeBinding(.togglePin, default: d.togglePin)
        search    = try decodeBinding(.search,    default: d.search)

        // `runPrompt` is new: an upgrading user's stored JSON has no key for it. Its
        // default ("a") must not silently clash with a binding they already chose, so
        // when the key is absent AND "a" is taken, leave it unbound (empty key — skipped
        // by clash detection) and let them assign one in Settings → Keyboard.
        if container.contains(.runPrompt) {
            runPrompt = try decodeBinding(.runPrompt, default: d.runPrompt)
        } else {
            let taken = [navigateDown, navigateUp, peek, merge, markReady, refresh, openPreview, snooze,
                         markSeen, dismiss, multiSelectToggle, toggleDrafts, toggleMute, copyBranch,
                         togglePin, search].contains(d.runPrompt)
            runPrompt = taken ? ShortcutBinding(key: "") : d.runPrompt
        }

        // `addComment` is new the same way: absent + default "w" already taken → unbound.
        if container.contains(.addComment) {
            addComment = try decodeBinding(.addComment, default: d.addComment)
        } else {
            let taken = [navigateDown, navigateUp, peek, merge, markReady, refresh, openPreview, snooze,
                         markSeen, dismiss, multiSelectToggle, toggleDrafts, toggleMute, copyBranch,
                         togglePin, search, runPrompt].contains(d.addComment)
            addComment = taken ? ShortcutBinding(key: "") : d.addComment
        }

        // Undo migration: bare-string or absent → apply .command modifier.
        if let newShape = try? container.decodeIfPresent(ShortcutBinding.self, forKey: .undo) {
            // New-shape object — use modifiers as stored (trusts the encoder).
            undo = newShape
        } else if let legacyKey = try? container.decodeIfPresent(String.self, forKey: .undo) {
            // Legacy bare string (v1.25.0) → preserve the key but restore ⌘ modifier.
            undo = ShortcutBinding(key: legacyKey.lowercased(), modifiers: cmdRaw)
        } else {
            // Absent → factory default ⌘Z.
            undo = d.undo
        }

        // `copyLink` (see above): absent + default "c" already taken → unbound rather than clashing.
        if container.contains(.copyLink) {
            copyLink = try decodeBinding(.copyLink, default: d.copyLink)
        } else {
            let taken = [navigateDown, navigateUp, peek, merge, markReady, refresh, openPreview, snooze,
                         markSeen, dismiss, multiSelectToggle, toggleDrafts, toggleMute, copyBranch,
                         togglePin, search, runPrompt, addComment, undo].contains(d.copyLink)
            copyLink = taken ? ShortcutBinding(key: "") : d.copyLink
        }

        if container.contains(.openAgentSession) {
            openAgentSession = try decodeBinding(.openAgentSession, default: d.openAgentSession)
        } else {
            let others = [navigateDown, navigateUp, peek, merge, markReady, refresh, openPreview,
                          snooze, markSeen, dismiss, multiSelectToggle, toggleMute, copyLink,
                          copyBranch, togglePin, search, runPrompt, addComment, undo]
            // Free the old factory D only on upgrade. Never collide with a custom ⇧D.
            if toggleDrafts == ShortcutBinding(key: "d") {
                toggleDrafts = others.contains(d.toggleDrafts) ? ShortcutBinding(key: "") : d.toggleDrafts
            }
            openAgentSession = (others + [toggleDrafts]).contains(d.openAgentSession)
                ? ShortcutBinding(key: "") : d.openAgentSession
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(navigateDown,     forKey: .navigateDown)
        try container.encode(navigateUp,       forKey: .navigateUp)
        try container.encode(peek,             forKey: .peek)
        try container.encode(merge,            forKey: .merge)
        try container.encode(markReady,        forKey: .markReady)
        try container.encode(refresh,          forKey: .refresh)
        try container.encode(openPreview,      forKey: .openPreview)
        try container.encode(snooze,           forKey: .snooze)
        try container.encode(markSeen,         forKey: .markSeen)
        try container.encode(dismiss,          forKey: .dismiss)
        try container.encode(multiSelectToggle, forKey: .multiSelectToggle)
        try container.encode(toggleDrafts,     forKey: .toggleDrafts)
        try container.encode(toggleMute,       forKey: .toggleMute)
        try container.encode(copyLink,         forKey: .copyLink)
        try container.encode(copyBranch,       forKey: .copyBranch)
        try container.encode(togglePin,        forKey: .togglePin)
        try container.encode(search,           forKey: .search)
        try container.encode(runPrompt,        forKey: .runPrompt)
        try container.encode(openAgentSession, forKey: .openAgentSession)
        try container.encode(addComment,       forKey: .addComment)
        try container.encode(undo,             forKey: .undo)
    }
}

#if DEBUG
enum ShortcutBindingChecks {
    static func run() {
        func decode(_ json: String) -> InAppShortcutBindings {
            try! JSONDecoder().decode(InAppShortcutBindings.self, from: Data(json.utf8))
        }
        let defaults = InAppShortcutBindings.defaults
        assert(defaults.openAgentSession == ShortcutBinding(key: "d"))
        assert(defaults.toggleDrafts == ShortcutBinding(key: "d", modifiers: NSEvent.ModifierFlags.shift.rawValue))
        assert(defaults.isValid)
        for json in [#"{"toggleDrafts":"d"}"#, #"{"toggleDrafts":{"key":"d","modifiers":0}}"#] {
            let migrated = decode(json)
            assert(migrated.openAgentSession == defaults.openAgentSession && migrated.toggleDrafts == defaults.toggleDrafts)
            assert(migrated.isValid)
        }
        let custom = decode(#"{"toggleDrafts":"g","openPreview":"d"}"#)
        assert(custom.toggleDrafts.key == "g" && custom.openPreview.key == "d" && custom.openAgentSession.key.isEmpty)
        let shiftTaken = decode("{\"toggleDrafts\":\"d\",\"openPreview\":{\"key\":\"d\",\"modifiers\":\(NSEvent.ModifierFlags.shift.rawValue)}}")
        assert(shiftTaken.toggleDrafts.key.isEmpty && shiftTaken.openAgentSession == defaults.openAgentSession && shiftTaken.isValid)
        let explicit = decode(#"{"toggleDrafts":"d","openAgentSession":"g"}"#)
        assert(explicit.toggleDrafts == ShortcutBinding(key: "d") && explicit.openAgentSession == ShortcutBinding(key: "g"))
        let roundTrip = try! JSONDecoder().decode(InAppShortcutBindings.self, from: JSONEncoder().encode(explicit))
        assert(roundTrip == explicit)
        var rebound = defaults
        rebound.setBinding(ShortcutBinding(key: "b"), for: .openAgentSession)
        assert(rebound.binding(for: .openAgentSession) == ShortcutBinding(key: "b"))
    }
}
#endif

// MARK: - MergeMethodPreference

/// The user's preferred merge method for in-app merges. `.auto` (default) picks
/// the repo's allowed method (squash → rebase → merge); the explicit cases request
/// that method when the repo allows it, otherwise fall back to the auto order.
enum MergeMethodPreference: String, CaseIterable, Identifiable {
    case auto
    case merge
    case squash
    case rebase

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto:   return "Auto"
        case .merge:  return "Merge commit"
        case .squash: return "Squash"
        case .rebase: return "Rebase"
        }
    }
}

/// Where the primary "open PR" action (click / ↵ / open verb) sends the user:
/// the GitHub PR page (default) or the same PR's review view in Linear.
///
/// Linear exposes any GitHub PR at `linear.review/<owner>/<repo>/pull/<n>` (a host
/// swap of the PR URL — Linear's documented feature), which redirects to
/// `linear.app/review/<owner>/<repo>/pull/<n>`. That review route is NOT one of
/// Linear's universal-link paths, so an `https://` form only ever opens the
/// browser. The desktop app is reached instead via the `linear://` custom scheme
/// (`linear://linear.app/<path>`). Neither form needs a Linear API key or a
/// workspace slug — the workspace is inferred from the user's Linear session.
enum PROpenTarget: String, CaseIterable, Identifiable {
    case github
    case linear

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .github: return "GitHub"
        case .linear: return "Linear"
        }
    }

    /// The `linear://` deep link that opens a GitHub PR's review view in the Linear
    /// **desktop app**. `nil` for non-GitHub PR URLs. Pure (no I/O), testable.
    static func linearDesktopURL(fromPRURL prURL: String) -> URL? {
        guard let path = githubPRPath(fromPRURL: prURL) else { return nil }
        return URL(string: "linear://linear.app/review\(path)")
    }

    /// The `linear.review` **web** URL — browser fallback when the desktop app
    /// isn't installed (Linear redirects it to the PR review page). `nil` for
    /// non-GitHub PR URLs.
    static func linearWebURL(fromPRURL prURL: String) -> URL? {
        guard let path = githubPRPath(fromPRURL: prURL) else { return nil }
        return URL(string: "https://linear.review\(path)")
    }

    /// Extracts the leading path (`/owner/repo/pull/123`) from a `github.com` PR
    /// URL, or `nil` when the URL isn't a GitHub URL.
    private static func githubPRPath(fromPRURL prURL: String) -> String? {
        guard let comps = URLComponents(string: prURL),
              comps.host == "github.com",
              !comps.path.isEmpty else { return nil }
        return comps.path
    }

    /// Whether a repo should open in Linear given the user's repo filter, when the
    /// target is Linear. An EMPTY filter means "all repos" (Linear everywhere).
    /// A non-empty filter is an allowlist: a repo opens in Linear only if it matches
    /// an entry — either an org (`owner`, matching every repo under it) or an exact
    /// repo (`owner/repo`). Comparison is case-insensitive. Repos not on the list
    /// fall back to GitHub. Pure (no I/O), testable — mirrors `SensitivePathMatcher`.
    static func repoUsesLinear(repoFullName: String, filter: [String]) -> Bool {
        guard !filter.isEmpty else { return true }
        let name = repoFullName.lowercased()
        return filter.contains { entry in
            let e = entry.trimmingCharacters(in: .whitespaces).lowercased()
            guard !e.isEmpty else { return false }
            return name == e || name.hasPrefix(e + "/")
        }
    }
}

// MARK: - PanelBackdrop

/// Pure helpers for the popover's **backdrop** — the solid layer `MenuBarView`
/// paints between the system material (translucent/"liquid glass" on recent
/// macOS) and the panel's own content.
///
/// The system material samples whatever is behind the panel, so opening Mainline
/// over a window full of text or a busy wallpaper leaves the deck hard to read
/// (issue #41). Rather than fight the material — its implementation differs per
/// OS version and is not ours to configure — the panel simply draws an opaque
/// `windowBackgroundColor` layer over it at a user-chosen strength: `0` keeps the
/// stock translucency, `1` is fully solid like a native AppKit menu.
///
/// Pure (no I/O, no AppKit state) so `PanelBackdropChecks` can assert it.
enum PanelBackdrop {
    /// Fully translucent — the stock system material, unchanged. Also the default.
    static let minOpacity: Double = 0
    /// Fully solid — nothing of the desktop behind shows through.
    static let maxOpacity: Double = 1
    /// Slider granularity; also the step the +/- controls move by.
    static let opacityStep: Double = 0.05

    /// Clamps a stored or user-supplied opacity into `minOpacity...maxOpacity`.
    /// A non-finite value (a corrupted `UserDefaults` double) degrades to the
    /// default rather than propagating a NaN into the render tree.
    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return minOpacity }
        return min(max(value, minOpacity), maxOpacity)
    }

    /// Whether any backdrop should be drawn at all. At `0` the view skips the
    /// layer entirely so the stock panel renders exactly as it does today.
    static func isOpaqueEnough(_ value: Double) -> Bool { clamped(value) > 0 }

    /// Short label for the settings slider's readout.
    static func label(for value: Double) -> String {
        let percent = Int((clamped(value) * 100).rounded())
        switch percent {
        case 0:   return "Translucent"
        case 100: return "Solid"
        default:  return "\(percent)% solid"
        }
    }
}

#if DEBUG
/// Launch-time assertions for the pure `PanelBackdrop` helpers. Invoked from
/// `AppDelegate.applicationDidFinishLaunching`; no-op in Release.
enum PanelBackdropChecks {
    static func run() {
        // Clamping keeps stored values inside the slider's range.
        assert(PanelBackdrop.clamped(-1) == 0, "negative opacity clamps to 0")
        assert(PanelBackdrop.clamped(2) == 1, "above-range opacity clamps to 1")
        assert(PanelBackdrop.clamped(0.4) == 0.4, "in-range opacity passes through")
        assert(PanelBackdrop.clamped(.nan) == 0, "NaN degrades to the default")
        assert(PanelBackdrop.clamped(.infinity) == 0, "infinity degrades to the default")

        // Only a positive value draws a backdrop — 0 must stay the stock panel.
        assert(!PanelBackdrop.isOpaqueEnough(0), "0 draws no backdrop")
        assert(!PanelBackdrop.isOpaqueEnough(-0.5), "clamped-to-0 draws no backdrop")
        assert(PanelBackdrop.isOpaqueEnough(0.05), "the smallest step draws a backdrop")

        // Labels.
        assert(PanelBackdrop.label(for: 0) == "Translucent", "0 reads as Translucent")
        assert(PanelBackdrop.label(for: 1) == "Solid", "1 reads as Solid")
        assert(PanelBackdrop.label(for: 0.5) == "50% solid", "intermediate reads as a percentage")
    }
}
#endif

/// All non-secret app settings backed by UserDefaults.
final class MainlineSettings: ObservableObject {
    static let shared = MainlineSettings()

    private let defaults = UserDefaults.standard

    // MARK: - Keys

    private enum Keys {
        static let pollIntervalSeconds  = "pollIntervalSeconds"
        static let searchQueryAuthor    = "searchQueryAuthor"
        static let searchQueryReviewer  = "searchQueryReviewer"
        static let notifyNewPR          = "notifyNewPR"
        static let notifyReadyForReview = "notifyReadyForReview"
        static let notifyCIChange       = "notifyCIChange"
        static let notifyReviewComment  = "notifyReviewComment"
        static let notifyOnlyHumanComments = "notifyOnlyHumanComments"
        static let githubUsername       = "githubUsername"
        static let selectedTab          = "selectedTab"
        // Triage Cockpit additions
        static let writeActionsEnabled  = "writeActionsEnabled"
        static let mergeMethodPreference = "mergeMethodPreference"
        static let promptTerminal        = "promptTerminal"
        static let hooksPaused           = "hooksPaused"
        static let hookCountdownSeconds  = "hookCountdownSeconds"
        static let prOpenTarget         = "prOpenTarget"
        static let linearRepoFilter     = "linearRepoFilter"
        static let defaultSnoozeDuration = "defaultSnoozeDuration"
        static let collapsedSectionsRaw = "collapsedSectionsRaw"
        static let snoozeMapData        = "snoozeMapData"
        static let attentionPolicy      = "attentionPolicy"
        /// Last-applied version of the persisted `attentionPolicy` shape. Absent
        /// (== 0) means no migration has run yet. Compared against
        /// `PREvent.policyMigrationVersion` in `init()`.
        static let attentionPolicyMigrationVersion = "attentionPolicyMigrationVersion"
        static let unreadPRIds          = "unreadPRIds"
        static let notifMutedNodeIds    = "notifMutedNodeIds"
        static let pinnedNodeIds        = "pinnedNodeIds"
        static let featureFlagOverrides = "featureFlagOverrides"
        static let panelHeight          = "panelHeight"
        static let panelMinHeight       = "panelMinHeight"
        static let panelBackgroundOpacity = "panelBackgroundOpacity"
        static let menuBarMetric        = "menuBarMetric"
        static let menuBarScopeFollows  = "menuBarScopeFollowsSelection"
        static let menuBarSkipsCollapsed = "menuBarSkipsCollapsed"
        static let includeConflictsInNeedsHuman = "includeConflictsInNeedsHuman"
        static let showDrafts           = "showDrafts"
        static let splitDrafts          = "splitDrafts"
        static let prStateFilter        = "prStateFilter"
        static let unpinOnMerge         = "unpinOnMerge"
        static let pinsIgnoreOrgFilter  = "pinsIgnoreOrgFilter"
        static let forMeReviewFilter    = "forMeReviewFilter"
        static let compactRows          = "compactRows"
        static let needsHumanExpanded   = "needsHumanExpanded"
        // Inbox mute filters
        static let mutePatterns         = "mutePatterns"
        static let muteBotAuthors       = "muteBotAuthors"
        static let botAllowList         = "botAllowList"
        static let reviewFocusByOrg     = "reviewFocusByOrg"
        // Legacy (pre-per-org) global focus keys. Intentionally NOT migrated and no
        // longer read (that global apply-everywhere behavior was the bug per-org
        // focus replaced); kept only so the old values are left on disk rather than
        // silently deleted. See `reviewFocusByOrg` init.
        static let reviewFocusAuthors   = "reviewFocusAuthors"
        static let reviewFocusTeams     = "reviewFocusTeams"
        static let muteLabels           = "muteLabels"
        static let inboxMuteOverrides   = "inboxMuteOverrides"
        // Review readiness — which signals push a review-requested PR out of
        // "Ready for review" and into "Waiting" (author still owns it). All default ON.
        static let reviewNotReadyOnConflict         = "reviewNotReadyOnConflict"
        static let reviewNotReadyOnFailingCI        = "reviewNotReadyOnFailingCI"
        static let reviewNotReadyOnUnresolvedThreads = "reviewNotReadyOnUnresolvedThreads"
        static let reviewNotReadyOnMyApproval       = "reviewNotReadyOnMyApproval"
        // PRs you committed to but did not open (e.g. a bot opened them for you)
        static let committedPRPlacement  = "committedPRPlacement"
        /// Whether the Run Prompt picker offers "Continue session" for a PR with a
        /// recorded session (feature flag `session-reuse` also gates this). Default ON.
        static let offerSessionContinuation = "offerSessionContinuation"
        static let committedPRBotAuthors = "committedPRBotAuthors"
        static let discoverFocusAuthorPRs = "discoverFocusAuthorPRs"
        static let teamRosters = "teamRosters"
        // GitHub issues
        static let issueRepoWatchLevels  = "issueRepoWatchLevels"
        static let issueOrgWatchLevels   = "issueOrgWatchLevels"
        static let showNewIssuesInInbox  = "showNewIssuesInInbox"
        static let watchOwnRepoIssues    = "watchOwnRepoIssues"
        static let mutedIssueIds         = "mutedIssueIds"
        static let unreadIssueIds        = "unreadIssueIds"
        static let archivedIssues        = "archivedIssues"
        // Preview-deployment detection
        static let vercelPreviewEnabled  = "vercelPreviewEnabled"
        static let vercelPreviewDomains  = "vercelPreviewDomains"
        static let previewCommentAuthors = "previewCommentAuthors"
        static let previewLinkLabels     = "previewLinkLabels"
        // Global shortcut
        static let globalShortcutEnabled   = "globalShortcutEnabled"
        static let globalShortcutKeyCode   = "globalShortcutKeyCode"
        static let globalShortcutModifiers = "globalShortcutModifiers"
        // Telemetry consent
        static let telemetryEnabled                 = "telemetryEnabled"
        static let telemetryInstallationId          = "telemetryInstallationId"
        static let telemetryBannerDismissedVersion  = "telemetryBannerDismissedVersion"
        static let telemetryLastLaunchedVersion     = "telemetryLastLaunchedVersion"
        // In-app keyboard shortcut bindings
        static let shortcutBindings                 = "shortcutBindings"
        static let launchAtLogin = "launchAtLogin"
    }

    // MARK: - Global shortcut defaults

    /// Virtual key code for the ISO section key (`kVK_ISO_Section`), i.e. the
    /// physical key left of "1" that produces "$" on a Danish layout.
    static let defaultShortcutKeyCode = 0x0A
    /// Default modifier mask: ⇧⌃ (shift + control).
    static let defaultShortcutModifiers: UInt = {
        NSEvent.ModifierFlags([.shift, .control]).rawValue
    }()

    // MARK: - Persisted properties

    @Published var pollIntervalSeconds: Int {
        didSet { defaults.set(pollIntervalSeconds, forKey: Keys.pollIntervalSeconds) }
    }

    @Published var searchQueryAuthor: String {
        didSet { defaults.set(searchQueryAuthor, forKey: Keys.searchQueryAuthor) }
    }

    @Published var searchQueryReviewer: String {
        didSet { defaults.set(searchQueryReviewer, forKey: Keys.searchQueryReviewer) }
    }

    @Published var notifyNewPR: Bool {
        didSet { defaults.set(notifyNewPR, forKey: Keys.notifyNewPR) }
    }

    @Published var notifyReadyForReview: Bool {
        didSet { defaults.set(notifyReadyForReview, forKey: Keys.notifyReadyForReview) }
    }

    @Published var notifyCIChange: Bool {
        didSet { defaults.set(notifyCIChange, forKey: Keys.notifyCIChange) }
    }

    @Published var notifyReviewComment: Bool {
        didSet { defaults.set(notifyReviewComment, forKey: Keys.notifyReviewComment) }
    }

    /// When true, the "new review or comment" notification fires only for
    /// human-authored comments/reviews — bot/app activity (CodeRabbit, Vercel,
    /// dependabot, Claude review bots, etc.) is ignored. Default true.
    /// Affects notifications only; unread/badge state is unaffected.
    @Published var notifyOnlyHumanComments: Bool {
        didSet { defaults.set(notifyOnlyHumanComments, forKey: Keys.notifyOnlyHumanComments) }
    }

    @Published var githubUsername: String {
        didSet { defaults.set(githubUsername, forKey: Keys.githubUsername) }
    }

    /// Last-selected Reviews tab ("For me" / "Created").
    @Published var selectedTab: ReviewTab {
        didSet { defaults.set(selectedTab.rawValue, forKey: Keys.selectedTab) }
    }

    // MARK: - Triage Cockpit settings

    /// Whether write actions (Approve, Merge, Request Changes, Mark Ready / Convert
    /// to Draft, Close / Reopen) are enabled. Default OFF.
    @Published var writeActionsEnabled: Bool {
        didSet { defaults.set(writeActionsEnabled, forKey: Keys.writeActionsEnabled) }
    }

    /// The user's preferred merge method for in-app merges. Default `.auto`.
    @Published var mergeMethodPreference: MergeMethodPreference {
        didSet { defaults.set(mergeMethodPreference.rawValue, forKey: Keys.mergeMethodPreference) }
    }

    /// Master switch for PR hooks (templates with `on:`). Paused = nothing launches.
    @Published var hooksPaused: Bool {
        didSet { defaults.set(hooksPaused, forKey: Keys.hooksPaused) }
    }

    /// Seconds a hook waits (with a Cancel button on its notification) before it launches. 0 = at once.
    @Published var hookCountdownSeconds: Int {
        didSet { defaults.set(hookCountdownSeconds, forKey: Keys.hookCountdownSeconds) }
    }

    /// Terminal app CLI prompt-template harnesses open in (Settings → Prompts).
    @Published var promptTerminal: PromptTerminal {
        didSet { defaults.set(promptTerminal.rawValue, forKey: Keys.promptTerminal) }
    }

    /// Where the primary "open PR" action sends the user. Default `.github`.
    @Published var prOpenTarget: PROpenTarget {
        didSet { defaults.set(prOpenTarget.rawValue, forKey: Keys.prOpenTarget) }
    }

    /// Repo allowlist for the Linear open target (only consulted when
    /// `prOpenTarget == .linear`). Entries are an org (`owner`) or an exact repo
    /// (`owner/repo`). EMPTY = all repos open in Linear. Non-empty = only matching
    /// repos open in Linear; the rest fall back to GitHub — so work repos can use
    /// Linear while personal repos stay on GitHub.
    @Published var linearRepoFilter: [String] {
        didSet { defaults.set(linearRepoFilter, forKey: Keys.linearRepoFilter) }
    }

    /// The postpone duration applied by the `S` quick-snooze verb. Default `.oneDay`
    /// (`SnoozeDuration.quickDefault`). The clock button and row menu still expose
    /// every duration regardless of this setting.
    @Published var defaultSnoozeDuration: SnoozeDuration {
        didSet { defaults.set(defaultSnoozeDuration.rawValue, forKey: Keys.defaultSnoozeDuration) }
    }

    /// Section raw values that are collapsed. Stored as [String] in UserDefaults.
    @Published var collapsedSectionsRaw: [String] {
        didSet { defaults.set(collapsedSectionsRaw, forKey: Keys.collapsedSectionsRaw) }
    }

    /// Typed accessor for collapsed sections, keyed by the actionability
    /// `ActionGroup`. Old stored values keyed by the legacy `PRState` raw strings
    /// (e.g. "open", "inReview", "approved") simply don't decode to any
    /// `ActionGroup` case and are silently dropped — the affected sections start
    /// expanded, which is the intended migration fallback (no crash on old data).
    var collapsedSections: Set<ActionGroup> {
        get { Set(collapsedSectionsRaw.compactMap { ActionGroup(rawValue: $0) }) }
        // Keep the entries that aren't an `ActionGroup` (`inbox:<role>:<group>`,
        // `stack:<id>`, `inbox:issues`): overwriting the whole list here used to
        // wipe them, so toggling Muted/Postponed/Done re-expanded every Inbox group.
        set {
            let others = collapsedSectionsRaw.filter { ActionGroup(rawValue: $0) == nil }
            collapsedSectionsRaw = newValue.map { $0.rawValue }.sorted() + others
        }
    }

    /// Per-event attention policy: [PREvent.rawValue: AttentionLevel.rawValue].
    /// Defaults to `PREvent.defaults` when a key is absent.
    @Published var attentionPolicy: [String: String] {
        didSet { defaults.set(attentionPolicy, forKey: Keys.attentionPolicy) }
    }

    /// PRs the user hasn't looked at yet (persisted nodeIds).
    @Published var unreadPRIdsList: [String] {
        didSet { defaults.set(unreadPRIdsList, forKey: Keys.unreadPRIds) }
    }

    /// PRs the user has postponed at least once — permanently muted from
    /// notifications. Postponing a PR is a signal of "I've dealt with this, stop
    /// telling me about it", so the mute must OUTLIVE the snooze window: unlike
    /// `snoozeMap` (transient wake times, pruned by `clearExpired`), this set is
    /// never auto-cleared, so a postponed PR never fires a banner again — even after
    /// it wakes and returns to its normal group. Persisted as a nodeId list.
    @Published var notifMutedNodeIdsList: [String] {
        didSet { defaults.set(notifMutedNodeIdsList, forKey: Keys.notifMutedNodeIds) }
    }

    /// Set view over `notifMutedNodeIdsList` for membership checks and inserts.
    var notifMutedNodeIds: Set<String> {
        get { Set(notifMutedNodeIdsList) }
        set { notifMutedNodeIdsList = Array(newValue) }
    }

    /// Developer flag overrides: flag key → variant key. Set from Settings → Experiments;
    /// an override beats an experiment split and the default.
    @Published var featureFlagOverrides: [String: String] {
        didSet { defaults.set(featureFlagOverrides, forKey: Keys.featureFlagOverrides) }
    }

    /// PRs the user has PINNED. A pinned PR floats to the top of whatever
    /// actionability group / role section it already belongs to (it keeps its
    /// grouping — pinning only reorders within the group and shows a pin glyph).
    /// Persisted as a nodeId list; membership is read through `pinnedNodeIds`.
    @Published var pinnedNodeIdsList: [String] {
        didSet { defaults.set(pinnedNodeIdsList, forKey: Keys.pinnedNodeIds) }
    }

    /// Set view over `pinnedNodeIdsList` for membership checks and inserts.
    var pinnedNodeIds: Set<String> {
        get { Set(pinnedNodeIdsList) }
        set { pinnedNodeIdsList = Array(newValue) }
    }

    /// Whether a PR is currently pinned.
    func isPinned(_ nodeId: String) -> Bool {
        pinnedNodeIds.contains(nodeId)
    }

    /// Toggles a PR's pinned state and returns the NEW state (true = now pinned).
    @discardableResult
    func togglePin(_ nodeId: String) -> Bool {
        var set = pinnedNodeIds
        let nowPinned: Bool
        if set.contains(nodeId) {
            set.remove(nodeId); nowPinned = false
        } else {
            set.insert(nodeId); nowPinned = true
        }
        pinnedNodeIds = set
        return nowPinned
    }

    /// Explicitly sets a PR's pinned state (used by undo).
    func setPinned(_ pinned: Bool, for nodeId: String) {
        var set = pinnedNodeIds
        if pinned { set.insert(nodeId) } else { set.remove(nodeId) }
        pinnedNodeIds = set
    }

    /// Preferred MAX panel content height. The panel sizes to content and grows up
    /// to this (capped to the display). Default 1600.
    @Published var panelHeight: Int {
        didSet { defaults.set(panelHeight, forKey: Keys.panelHeight) }
    }

    /// Preferred MIN panel content height — the panel never shrinks below this even
    /// with few PRs. Clamped not to exceed `panelHeight` downstream. Default 600.
    @Published var panelMinHeight: Int {
        didSet { defaults.set(panelMinHeight, forKey: Keys.panelMinHeight) }
    }

    /// How solid the popover's background is, `0`…`1`. `0` (default) keeps the
    /// stock system material — the translucent "liquid glass" look — and `1`
    /// paints a fully opaque `windowBackgroundColor` behind the content, like a
    /// native AppKit menu. Anything between is a partial wash over the material.
    ///
    /// Default `0` so an existing install looks exactly as it did; the control
    /// lives in Settings → Appearance → Panel. Values are clamped through
    /// `PanelBackdrop.clamped` on both load and write, so a hand-edited or
    /// corrupted `UserDefaults` entry can never reach the render tree.
    @Published var panelBackgroundOpacity: Double {
        didSet {
            let clamped = PanelBackdrop.clamped(panelBackgroundOpacity)
            // Assigning inside `didSet` does NOT re-enter the observer, so this
            // settles at the clamped value in one pass — and the persist below
            // still runs, writing the clamped value rather than the raw one.
            if clamped != panelBackgroundOpacity { panelBackgroundOpacity = clamped }
            defaults.set(clamped, forKey: Keys.panelBackgroundOpacity)
        }
    }

    /// What the menu-bar badge counts. Default `totalOpen`.
    @Published var menuBarMetric: MenuBarMetric {
        didSet { defaults.set(menuBarMetric.rawValue, forKey: Keys.menuBarMetric) }
    }

    /// When ON (default) and the badge follows the current view, PRs inside a
    /// COLLAPSED section (e.g. a collapsed Waiting group) are left out of the badge,
    /// so the number matches the PRs you can actually see. Muted PRs are already
    /// excluded from the Inbox view.
    @Published var menuBarSkipsCollapsed: Bool {
        didSet { defaults.set(menuBarSkipsCollapsed, forKey: Keys.menuBarSkipsCollapsed) }
    }

    /// Whether the menu-bar badge follows the currently selected scope. Default true.
    @Published var menuBarScopeFollowsSelection: Bool {
        didSet { defaults.set(menuBarScopeFollowsSelection, forKey: Keys.menuBarScopeFollows) }
    }

    /// Whether merge conflicts route a PR into the "Needs a Human" bucket.
    /// Default OFF — the focus is CI health; conflicts are shown as an
    /// informational tag but do not dominate the bucket.
    @Published var includeConflictsInNeedsHuman: Bool {
        didSet { defaults.set(includeConflictsInNeedsHuman, forKey: Keys.includeConflictsInNeedsHuman) }
    }

    /// Whether draft PRs are included in the visible list, sections, counts,
    /// and the "Needs a Human" bucket. Default OFF for a calmer view.
    @Published var showDrafts: Bool {
        didSet { defaults.set(showDrafts, forKey: Keys.showDrafts) }
    }

    /// Which PR lifecycle state the deck lists (Open / Merged / Closed). Sticky.
    @Published var prStateFilter: PRStateFilter {
        didSet { defaults.set(prStateFilter.rawValue, forKey: Keys.prStateFilter) }
    }

    /// Whether shown draft PRs get their own "Draft" section. Default OFF — drafts
    /// are mixed into their real state group (Open/Approved/etc.) and stay visually
    /// distinct via the Draft badge + dimmed row. Independent of `showDrafts`
    /// (show/hide); this only controls grouping of drafts that are already shown.
    @Published var splitDrafts: Bool {
        didSet { defaults.set(splitDrafts, forKey: Keys.splitDrafts) }
    }

    /// Automatically unpin a PR once it is merged, so the Pinned section stays a
    /// list of things that still need attention rather than accumulating finished
    /// work. Default ON. Applies only to MERGED PRs (a closed-unmerged PR keeps its
    /// pin — the user may still want it in view). `PRManager` enforces this on every
    /// poll via `applyUnpinOnMerge`.
    @Published var unpinOnMerge: Bool {
        didSet { defaults.set(unpinOnMerge, forKey: Keys.unpinOnMerge) }
    }

    /// Whether a pinned PR stays visible while an ORG chip is selected that its own
    /// org doesn't match. Default OFF — pins are org-scoped, so selecting `mthines`
    /// shows only `mthines` pins and the Pinned subsection follows the chip like
    /// every other section. Turn it ON to restore the previous behaviour, where a
    /// pin overrode the chip and every pinned PR showed under every org.
    ///
    /// Scope only. A pin still overrides the mute rules and the Drafts toggle
    /// regardless of this setting, and still never overrides snooze. Search is
    /// unaffected — it deliberately ignores the chip entirely.
    @Published var pinsIgnoreOrgFilter: Bool {
        didSet { defaults.set(pinsIgnoreOrgFilter, forKey: Keys.pinsIgnoreOrgFilter) }
    }

    /// Sub-filter for the "For me" tab. Default `.all` (show direct + team).
    @Published var forMeReviewFilter: ForMeReviewFilter {
        didSet { defaults.set(forMeReviewFilter.rawValue, forKey: Keys.forMeReviewFilter) }
    }

    /// Whether PR rows use the compact (single-line, tighter) density. Default ON
    /// so more PRs fit per screen. When off, rows use the comfortable two-line
    /// layout. Drives `RowMetrics` shared by the triage deck and Needs-a-Human rows.
    @Published var compactRows: Bool {
        didSet { defaults.set(compactRows, forKey: Keys.compactRows) }
    }

    /// LEGACY (unused): formerly whether the separate top "Needs a Human" section
    /// was expanded. That bucket was removed — the browse list's "Needs attention"
    /// group is now the single "needs attention" view — so nothing reads this. The
    /// field is retained (harmless) so an existing stored value decodes without
    /// crashing; it can be removed in a later cleanup. Default `false`.
    @Published var needsHumanExpanded: Bool {
        didSet { defaults.set(needsHumanExpanded, forKey: Keys.needsHumanExpanded) }
    }

    // MARK: - Inbox mute filters

    /// Glob patterns (case-insensitive, `*` wildcard) matched against PR title AND
    /// head branch. PRs matching any pattern are demoted to the Muted group in the
    /// Inbox view. Default `["chore(deps)*", "build(deps)*"]` to silence dependency
    /// bumps. Edit via Settings → Inbox.
    @Published var mutePatterns: [String] {
        didSet { defaults.set(mutePatterns, forKey: Keys.mutePatterns) }
    }

    /// Whether to demote bot-authored PRs (dependabot, renovate, github-actions, and
    /// logins ending in `[bot]`) to the Muted group. Default ON.
    @Published var muteBotAuthors: Bool {
        didSet { defaults.set(muteBotAuthors, forKey: Keys.muteBotAuthors) }
    }

    // MARK: - Review readiness

    /// Whether a merge conflict marks a review-requested PR as NOT ready for your
    /// review (drops it to Waiting). Default ON.
    @Published var reviewNotReadyOnConflict: Bool {
        didSet { defaults.set(reviewNotReadyOnConflict, forKey: Keys.reviewNotReadyOnConflict) }
    }

    /// Whether failing/erroring CI marks a review-requested PR as NOT ready for your
    /// review. Default ON.
    @Published var reviewNotReadyOnFailingCI: Bool {
        didSet { defaults.set(reviewNotReadyOnFailingCI, forKey: Keys.reviewNotReadyOnFailingCI) }
    }

    /// Whether unresolved review threads mark a review-requested PR as NOT ready for
    /// your review. Default ON.
    @Published var reviewNotReadyOnUnresolvedThreads: Bool {
        didSet { defaults.set(reviewNotReadyOnUnresolvedThreads, forKey: Keys.reviewNotReadyOnUnresolvedThreads) }
    }

    /// Whether a PR you already approved is marked as NOT ready (your review is
    /// done, so it drops out of the top section). Default ON.
    @Published var reviewNotReadyOnMyApproval: Bool {
        didSet { defaults.set(reviewNotReadyOnMyApproval, forKey: Keys.reviewNotReadyOnMyApproval) }
    }

    /// The four review-readiness toggles assembled into the pure `ReviewReadyConfig`
    /// consumed by `PRSnapshot.actionGroup` / `needsMyTime`.
    var reviewReadyConfig: ReviewReadyConfig {
        ReviewReadyConfig(
            notReadyOnConflict: reviewNotReadyOnConflict,
            notReadyOnFailingCI: reviewNotReadyOnFailingCI,
            notReadyOnUnresolvedThreads: reviewNotReadyOnUnresolvedThreads,
            notReadyOnMyApproval: reviewNotReadyOnMyApproval
        )
    }

    // MARK: - Issues

    /// Per-repo watch-level overrides, keyed by lowercased `owner/repo`
    /// (value = `IssueWatchLevel.rawValue`).
    @Published var issueRepoWatchLevels: [String: String] {
        didSet { defaults.set(issueRepoWatchLevels, forKey: Keys.issueRepoWatchLevels) }
    }

    /// Org-wide watch-level defaults, keyed by lowercased org.
    @Published var issueOrgWatchLevels: [String: String] {
        didSet { defaults.set(issueOrgWatchLevels, forKey: Keys.issueOrgWatchLevels) }
    }

    /// "Show new issues in Inbox" — whether new issues from All-issues repos surface in the
    /// Inbox. Assigned, mention and reply issues always show. Default ON.
    @Published var showNewIssuesInInbox: Bool {
        didSet { defaults.set(showNewIssuesInInbox, forKey: Keys.showNewIssuesInInbox) }
    }

    /// "Watch issues on my own repositories" — repos owned by the viewer's own login default
    /// to All issues (an explicit repo or org level still wins). Orgs stay opt-in. Default ON.
    @Published var watchOwnRepoIssues: Bool {
        didSet { defaults.set(watchOwnRepoIssues, forKey: Keys.watchOwnRepoIssues) }
    }

    /// Issues the user muted (hidden from every issue view, and never notify).
    @Published var mutedIssueIds: [String] {
        didSet { defaults.set(mutedIssueIds, forKey: Keys.mutedIssueIds) }
    }

    /// The ONE unread set for issues, shared by the Issues tab and the Inbox group.
    /// An issue leaves it when opened (not when the popover opens).
    @Published var unreadIssueIds: [String] {
        didSet { defaults.set(unreadIssueIds, forKey: Keys.unreadIssueIds) }
    }

    /// Archived issues: node id → the issue's `updatedAt` (epoch seconds) when it was
    /// archived. An archive lapses on its own once the issue has newer activity, so a
    /// reply brings it back; Mute is the permanent counterpart.
    @Published var archivedIssues: [String: Double] {
        didSet { defaults.set(archivedIssues, forKey: Keys.archivedIssues) }
    }

    /// Whether `repo` lives under the viewer's own account (personal, not an org).
    private func isOwnRepo(_ key: String) -> Bool {
        guard watchOwnRepoIssues else { return false }
        return key.split(separator: "/").first.map { PRSnapshot.loginsMatch(String($0), githubUsername) } ?? false
    }

    /// Effective watch level: repo override, else org default, else All issues for the
    /// viewer's own repos (when `watchOwnRepoIssues`), else `.onlyMine`.
    func issueWatchLevel(forRepo repo: String) -> IssueWatchLevel {
        let key = repo.lowercased()
        if let raw = issueRepoWatchLevels[key], let level = IssueWatchLevel(rawValue: raw) { return level }
        let org = key.split(separator: "/").first.map(String.init) ?? ""
        if let raw = issueOrgWatchLevels[org], let level = IssueWatchLevel(rawValue: raw) { return level }
        if isOwnRepo(key) { return .allIssues }
        return IssueWatchLevel.default
    }

    func setIssueWatchLevel(_ level: IssueWatchLevel, forRepo repo: String) {
        issueRepoWatchLevels[repo.lowercased()] = level.rawValue
    }

    /// Org-wide action: sets the org default and clears that org's per-repo overrides.
    func setIssueWatchLevel(_ level: IssueWatchLevel, forOrg org: String) {
        let key = org.lowercased()
        issueOrgWatchLevels[key] = level.rawValue
        issueRepoWatchLevels = issueRepoWatchLevels.filter { !$0.key.hasPrefix(key + "/") }
    }

    /// Orgs and repos currently at All issues (drives the second, broader fetch).
    /// Repos covered by an All-issues org are not repeated.
    /// `users` is the viewer's own account when personal repos are watched by default and
    /// no explicit org-level entry overrides it (searched with `user:`, not `org:`).
    var issueAllTargets: (orgs: [String], repos: [String], users: [String]) {
        let orgs = issueOrgWatchLevels.filter { $0.value == IssueWatchLevel.allIssues.rawValue }.map { $0.key }.sorted()
        let repos = issueRepoWatchLevels.filter { entry in
            guard entry.value == IssueWatchLevel.allIssues.rawValue else { return false }
            let org = entry.key.split(separator: "/").first.map(String.init) ?? ""
            return !orgs.contains(org)
        }.map { $0.key }.sorted()
        let me = githubUsername.lowercased()
        let users = watchOwnRepoIssues && !me.isEmpty && issueOrgWatchLevels[me] == nil ? [me] : []
        return (orgs, repos, users)
    }

    /// Explicit opt-ins only: the personal default alone must not conjure an empty Issues tab.
    var hasAllIssuesRepo: Bool {
        let t = issueAllTargets
        return !t.orgs.isEmpty || !t.repos.isEmpty
    }

    // MARK: - Committed-to PRs

    /// Where a PR you committed to but did not open is placed (see
    /// `CommittedPRPlacement`). Default `.yourPRs`.
    @Published var committedPRPlacement: CommittedPRPlacement {
        didSet { defaults.set(committedPRPlacement.rawValue, forKey: Keys.committedPRPlacement) }
    }

    /// Whether a PR with a recorded session (a Claude Code / Amp capture hook ran `gh pr
    /// create` for it) offers "Continue session" in the Run Prompt picker, preselected.
    /// OFF hides it — the picker behaves as if no session were ever recorded, i.e. always
    /// fresh. Default ON. Also gated by the `session-reuse` feature flag.
    @Published var offerSessionContinuation: Bool {
        didSet { defaults.set(offerSessionContinuation, forKey: Keys.offerSessionContinuation) }
    }

    /// Bots that open PRs on your behalf (e.g. `dash0-dev[bot]`). GitHub search has
    /// no "has my commits" qualifier, so without this such a PR is only fetched by
    /// chance (a team review request). When non-empty, `PRPoller` runs one extra
    /// search for these bots' open PRs and keeps only those carrying your commits.
    /// Default empty (no extra query).
    @Published var committedPRBotAuthors: [String] {
        didSet { defaults.set(committedPRBotAuthors, forKey: Keys.committedPRBotAuthors) }
    }

    /// When ON, each org's Review Focus AUTHORS also become a discovery source:
    /// `PRPoller` runs one extra search per org for those authors' open PRs, so
    /// they land under "Needs your review" even with no review request on you
    /// (the focus allow-list alone only demotes PRs the Reviewer query already
    /// returned). Default OFF (no extra query).
    @Published var discoverFocusAuthorPRs: Bool {
        didSet { defaults.set(discoverFocusAuthorPRs, forKey: Keys.discoverFocusAuthorPRs) }
    }

    /// Cached members of the teams listed in Review Focus, keyed `org/slug`
    /// (lowercased). Refreshed daily by `PRPoller.refreshTeamRosters` and from
    /// Settings; read by the focus-author discovery so a team slug expands to its
    /// members' PRs.
    @Published var teamRosters: [String: TeamRoster] {
        didSet {
            if let data = try? JSONEncoder().encode(teamRosters) {
                defaults.set(data, forKey: Keys.teamRosters)
            }
        }
    }

    /// Bot logins that bypass the `muteBotAuthors` rule. Even when `muteBotAuthors`
    /// is ON, PRs authored by a login in this list are kept active. Case-insensitive.
    /// Use the full GitHub login (e.g. "my-release-bot[bot]", "renovate[bot]").
    /// Default empty (no exceptions — all bots are muted when `muteBotAuthors` is on).
    @Published var botAllowList: [String] {
        didSet { defaults.set(botAllowList, forKey: Keys.botAllowList) }
    }

    /// Per-org review-focus allow-lists for the "Needs your review" section, keyed
    /// by repo owner (e.g. `dash0hq`). For a given org, when its config is non-empty
    /// only PRs authored by one of its `authors` OR requested via one of its `teams`
    /// stay active; the rest are demoted — except a PR that requests the viewer
    /// directly, which focus never demotes. An org with no entry (or an empty one) has
    /// NO focus rule, so all of its PRs stay active — a focus rule scoped to one org
    /// never mutes PRs in another. Persisted as JSON. Edit via Settings → Inbox.
    @Published var reviewFocusByOrg: [String: OrgFocusConfig] {
        didSet {
            if let data = try? JSONEncoder().encode(reviewFocusByOrg) {
                defaults.set(data, forKey: Keys.reviewFocusByOrg)
            }
        }
    }

    /// Label names that demote a PR to the Muted group. Case-insensitive match.
    /// Empty = disabled (no label-based muting). Edit via Settings → Inbox.
    @Published var muteLabels: [String] {
        didSet { defaults.set(muteLabels, forKey: Keys.muteLabels) }
    }

    /// Per-PR manual mute overrides for the Inbox, keyed by nodeId. A `true` value
    /// forces the PR into the Muted group; `false` pins it into the active list even
    /// when a rule would mute it (so the `L` shortcut can move a rule-muted PR back
    /// up). Absent = follow the mute rules. Persisted as JSON. Toggled by the
    /// `toggleMute` shortcut; never auto-cleared (a manual choice is permanent).
    @Published var inboxMuteOverrides: [String: Bool] {
        didSet {
            if let data = try? JSONEncoder().encode(inboxMuteOverrides) {
                defaults.set(data, forKey: Keys.inboxMuteOverrides)
            }
        }
    }

    /// Default mute patterns seeded on first run.
    static let defaultMutePatterns = ["chore(deps)*", "build(deps)*"]

    // MARK: - Preview-deployment detection

    /// Whether Mainline detects a preview deployment for each PR (from a PR
    /// comment) and surfaces the "Preview" indicator + `E` verb. Default ON.
    /// Turning it off stops the extra per-PR comment fetches.
    @Published var vercelPreviewEnabled: Bool {
        didSet { defaults.set(vercelPreviewEnabled, forKey: Keys.vercelPreviewEnabled) }
    }

    /// Ordered list of host suffixes a preview URL must match, most-preferred
    /// first — the extractor returns the first suffix that yields a match (mirrors
    /// the Alfred workflow: custom `dash0-preview.com` before generic `vercel.app`).
    /// Extend this in Settings to support other custom preview domains.
    @Published var vercelPreviewDomains: [String] {
        didSet { defaults.set(vercelPreviewDomains, forKey: Keys.vercelPreviewDomains) }
    }

    /// Comment authors whose bodies are scanned for a preview URL. Vercel's own
    /// app posts as `vercel[bot]`, but a repo that rolls its own preview deploy in
    /// GitHub Actions posts under `github-actions[bot]` (the default `GITHUB_TOKEN`
    /// identity) — that second case is why detection silently found nothing on
    /// self-hosted preview workflows. An EMPTY list means "any author", for repos
    /// that post from a bespoke GitHub App.
    @Published var previewCommentAuthors: [String] {
        didSet { defaults.set(previewCommentAuthors, forKey: Keys.previewCommentAuthors) }
    }

    /// Markdown link labels that identify the preview link inside a comment, matched
    /// case-insensitively as a substring. This is what makes a custom comment work
    /// without knowing its layout: Vercel writes `[Visit Preview](…)`, a hand-rolled
    /// workflow writes `[Preview](…)` or `[Open preview → …](…)`, and all three
    /// contain "preview". A labelled link also lets a preview on a bespoke domain be
    /// found without listing that domain.
    @Published var previewLinkLabels: [String] {
        didSet { defaults.set(previewLinkLabels, forKey: Keys.previewLinkLabels) }
    }

    /// Default preview host suffixes, in priority order.
    static let defaultVercelPreviewDomains = ["dash0-preview.com", "vercel.app"]

    /// Default comment authors scanned for a preview URL.
    static let defaultPreviewCommentAuthors = ["vercel[bot]", "github-actions[bot]"]

    /// Default preview link labels.
    static let defaultPreviewLinkLabels = ["preview"]

    // MARK: - Global shortcut

    /// Whether a system-wide keyboard shortcut opens the Mainline popover. Default ON.
    @Published var globalShortcutEnabled: Bool {
        didSet { defaults.set(globalShortcutEnabled, forKey: Keys.globalShortcutEnabled) }
    }

    /// Virtual key code of the global shortcut. Default `0x23` (P).
    @Published var globalShortcutKeyCode: Int {
        didSet { defaults.set(globalShortcutKeyCode, forKey: Keys.globalShortcutKeyCode) }
    }

    /// Modifier flags for the global shortcut, stored as `NSEvent.ModifierFlags.rawValue`.
    /// Default `[.command, .shift, .control]`.
    @Published var globalShortcutModifiers: UInt {
        didSet { defaults.set(globalShortcutModifiers, forKey: Keys.globalShortcutModifiers) }
    }

    // MARK: - Telemetry consent

    /// The current telemetry consent schema version. Bump to re-surface the banner.
    static let currentTelemetryConsentVersion: Int = 1

    /// Whether the user has opted in to anonymous telemetry. Default OFF (opt-in).
    @Published var telemetryEnabled: Bool {
        didSet {
            defaults.set(telemetryEnabled, forKey: Keys.telemetryEnabled)
            if telemetryEnabled {
                TelemetryService.shared.configure()
            }
        }
    }

    /// Stable, random UUID per install — used as service.instance.id in OTel.
    var installationId: String {
        if let existing = defaults.string(forKey: Keys.telemetryInstallationId), !existing.isEmpty {
            return existing
        }
        let new = UUID().uuidString
        defaults.set(new, forKey: Keys.telemetryInstallationId)
        return new
    }

    /// The telemetry consent banner schema version the user last dismissed.
    /// When less than `currentTelemetryConsentVersion`, the banner is shown again.
    var telemetryBannerDismissedVersion: Int {
        get { defaults.integer(forKey: Keys.telemetryBannerDismissedVersion) }
        set { defaults.set(newValue, forKey: Keys.telemetryBannerDismissedVersion) }
    }

    /// Whether the banner has been dismissed for the current consent version.
    var telemetryBannerDismissed: Bool {
        telemetryBannerDismissedVersion >= Self.currentTelemetryConsentVersion
    }

    /// The app version string recorded at the previous launch.
    /// Used by TelemetryService to detect upgrades and emit "App upgraded" logs.
    var lastLaunchedVersion: String? {
        get { defaults.string(forKey: Keys.telemetryLastLaunchedVersion) }
        set { defaults.set(newValue, forKey: Keys.telemetryLastLaunchedVersion) }
    }

    /// Typed accessor for the stored modifier flags, masked to the device-
    /// independent modifier set so stray flags never leak in.
    var globalShortcutModifierFlags: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: globalShortcutModifiers)
            .intersection(.deviceIndependentFlagsMask)
    }

    /// Human-readable rendering of the shortcut, e.g. "⇧⌃⌘P". Modifier glyphs are
    /// emitted in the conventional Cocoa order (⌃⌥⇧⌘) followed by the key glyph.
    var globalShortcutDisplayString: String {
        var out = ""
        let flags = globalShortcutModifierFlags
        // Order chosen to match the default display "⇧⌃⌘P".
        if flags.contains(.shift)   { out += "⇧" }
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option)  { out += "⌥" }
        if flags.contains(.command) { out += "⌘" }
        out += Self.keyGlyph(for: globalShortcutKeyCode)
        return out
    }

    /// Reset the global shortcut to the default (⇧⌃ + ISO section key).
    func resetGlobalShortcutToDefault() {
        globalShortcutKeyCode   = Self.defaultShortcutKeyCode
        globalShortcutModifiers = Self.defaultShortcutModifiers
    }

    /// Human-readable rendering of the DEFAULT shortcut, derived from the same
    /// `defaultShortcutKeyCode` + `defaultShortcutModifiers` constants used by
    /// first-run init and `resetGlobalShortcutToDefault()`. Kept as the single
    /// source for UI labels so the default, the reset, and the label never drift.
    static var defaultGlobalShortcutDisplayString: String {
        var out = ""
        let flags = NSEvent.ModifierFlags(rawValue: defaultShortcutModifiers)
            .intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift)   { out += "⇧" }
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option)  { out += "⌥" }
        if flags.contains(.command) { out += "⌘" }
        out += keyGlyph(for: defaultShortcutKeyCode)
        return out
    }

    // MARK: - In-app binding glyph helpers

    /// Emits modifier glyphs in the conventional Cocoa order (⇧⌃⌥⌘) for the
    /// flags that are set. Reuses the same ordering as `globalShortcutDisplayString`.
    static func modifierGlyphs(_ flags: NSEvent.ModifierFlags) -> String {
        var out = ""
        if flags.contains(.shift)   { out += "⇧" }
        if flags.contains(.control) { out += "⌃" }
        if flags.contains(.option)  { out += "⌥" }
        if flags.contains(.command) { out += "⌘" }
        return out
    }

    /// Human-readable rendering of an in-app `ShortcutBinding`, e.g. "⌘Z",
    /// "E", "Space", "—". Modifier glyphs precede the key glyph using the
    /// same `⇧⌃⌥⌘` order as the global shortcut display.
    static func glyph(for binding: ShortcutBinding) -> String {
        let mods = modifierGlyphs(binding.modifierFlags)
        if binding.key.isEmpty { return "—" }
        if binding.key == " "  { return mods + "Space" }
        return mods + binding.key.uppercased()
    }

    /// Map a virtual key code to a display glyph/character. Covers letters,
    /// digits, and common special keys; unknown codes fall back to "?".
    static func keyGlyph(for keyCode: Int) -> String {
        // Special (non-character) keys.
        switch keyCode {
        case 0x24: return "↩"   // Return
        case 0x30: return "⇥"   // Tab
        case 0x31: return "Space"
        case 0x33: return "⌫"   // Delete (backspace)
        case 0x35: return "⎋"   // Escape
        case 0x75: return "⌦"   // Forward delete
        case 0x7B: return "←"
        case 0x7C: return "→"
        case 0x7D: return "↓"
        case 0x7E: return "↑"
        case 0x73: return "↖"   // Home
        case 0x77: return "↘"   // End
        case 0x74: return "⇞"   // Page Up
        case 0x79: return "⇟"   // Page Down
        default: break
        }
        if let c = Self.keyCodeToCharacter[keyCode] {
            return c
        }
        // Keys not in the ANSI map (e.g. the ISO section key, 0x0A) vary by
        // layout — ask the active keyboard layout for the character it emits.
        if let c = characterForCurrentLayout(keyCode: keyCode) {
            return c
        }
        return "?"
    }

    /// Translate a virtual key code to the character produced by the currently
    /// active keyboard layout (no modifiers applied). Returns nil if the layout
    /// can't be queried or the key produces no character. Used as a fallback for
    /// keys absent from the layout-independent ANSI map, so non-US physical keys
    /// (e.g. the ISO section key → "$" on Danish) render their real glyph.
    private static func characterForCurrentLayout(keyCode: Int) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }

        let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue() as Data
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        var deadKeyState: UInt32 = 0

        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let ptr = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else {
                return OSStatus(paramErr)
            }
            return UCKeyTranslate(
                ptr,
                UInt16(keyCode),
                UInt16(kUCKeyActionDisplay),
                0, // no modifiers
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeyState,
                chars.count,
                &length,
                &chars
            )
        }

        guard status == noErr, length > 0 else { return nil }
        let s = String(utf16CodeUnits: chars, count: length)
        return s.isEmpty ? nil : s.uppercased()
    }

    /// ANSI key code → uppercase character. Layout-independent (physical keys),
    /// which matches how the recorder captures `event.keyCode`.
    private static let keyCodeToCharacter: [Int: String] = [
        0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F",
        0x05: "G", 0x04: "H", 0x22: "I", 0x26: "J", 0x28: "K", 0x25: "L",
        0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P", 0x0C: "Q", 0x0F: "R",
        0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X",
        0x10: "Y", 0x06: "Z",
        0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5",
        0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9",
        0x18: "=", 0x1B: "-", 0x21: "[", 0x1E: "]", 0x2A: "\\",
        0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".", 0x2C: "/", 0x32: "`"
    ]

    // MARK: - In-app keyboard shortcuts

    /// Per-action key bindings for in-popover keyboard shortcuts. Persisted as
    /// JSON data in UserDefaults. Defaults to `InAppShortcutBindings.defaults`
    /// when no stored value is present.
    @Published var shortcutBindings: InAppShortcutBindings {
        didSet {
            if let data = try? JSONEncoder().encode(shortcutBindings) {
                defaults.set(data, forKey: Keys.shortcutBindings)
            }
        }
    }

    /// Whether the app should launch automatically when the user logs in.
    /// Backed by `SMAppService`; UserDefaults tracks the user's intent so the
    /// toggle reflects their last choice even if the system state drifts.
    /// Default OFF.
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            LaunchAtLoginService.apply(enabled: launchAtLogin)
        }
    }

    /// Snooze map: PR nodeId → wake time. Serialized as JSON data in UserDefaults.
    @Published var snoozeMap: [String: Date] {
        didSet {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let data = try? encoder.encode(snoozeMap) {
                defaults.set(data, forKey: Keys.snoozeMapData)
            }
        }
    }

    // MARK: - Attention policy helper

    /// Returns the attention level for a given event, falling back to the default.
    func level(for event: PREvent) -> AttentionLevel {
        if let raw = attentionPolicy[event.rawValue],
           let level = AttentionLevel(rawValue: raw) {
            return level
        }
        return PREvent.defaults[event] ?? .notify
    }

    // MARK: - ETag helpers

    func etag(for url: String) -> String? {
        defaults.string(forKey: "etag_\(url)")
    }

    func setEtag(_ etag: String, for url: String) {
        defaults.set(etag, forKey: "etag_\(url)")
    }

    // MARK: - Init

    private init() {
        // Poll interval — default 30s
        if defaults.object(forKey: Keys.pollIntervalSeconds) == nil {
            defaults.set(30, forKey: Keys.pollIntervalSeconds)
        }
        pollIntervalSeconds = defaults.integer(forKey: Keys.pollIntervalSeconds)

        // Search queries
        if defaults.object(forKey: Keys.searchQueryAuthor) == nil {
            defaults.set("is:open is:pr author:@me", forKey: Keys.searchQueryAuthor)
        }
        searchQueryAuthor = defaults.string(forKey: Keys.searchQueryAuthor) ?? "is:open is:pr author:@me"

        if defaults.object(forKey: Keys.searchQueryReviewer) == nil {
            defaults.set("is:open is:pr review-requested:@me", forKey: Keys.searchQueryReviewer)
        }
        searchQueryReviewer = defaults.string(forKey: Keys.searchQueryReviewer) ?? "is:open is:pr review-requested:@me"

        // Notification toggles — default true for all
        notifyNewPR          = defaults.object(forKey: Keys.notifyNewPR) == nil          ? true : defaults.bool(forKey: Keys.notifyNewPR)
        notifyReadyForReview = defaults.object(forKey: Keys.notifyReadyForReview) == nil ? true : defaults.bool(forKey: Keys.notifyReadyForReview)
        notifyCIChange       = defaults.object(forKey: Keys.notifyCIChange) == nil       ? true : defaults.bool(forKey: Keys.notifyCIChange)
        notifyReviewComment  = defaults.object(forKey: Keys.notifyReviewComment) == nil  ? true : defaults.bool(forKey: Keys.notifyReviewComment)
        // Ignore bot-authored comments by default — the user's stated intent.
        notifyOnlyHumanComments = defaults.object(forKey: Keys.notifyOnlyHumanComments) == nil ? true : defaults.bool(forKey: Keys.notifyOnlyHumanComments)

        githubUsername = defaults.string(forKey: Keys.githubUsername) ?? ""

        // Selected tab — default "Created" (your own PRs)
        selectedTab = defaults.string(forKey: Keys.selectedTab)
            .flatMap { ReviewTab(rawValue: $0) } ?? .created

        // Triage Cockpit — default OFF for write actions
        writeActionsEnabled = defaults.bool(forKey: Keys.writeActionsEnabled)

        // Merge method preference — default Auto (picks the repo's allowed method)
        mergeMethodPreference = defaults.string(forKey: Keys.mergeMethodPreference)
            .flatMap { MergeMethodPreference(rawValue: $0) } ?? .auto

        // Hooks — load only (persisted by their didSets)
        hooksPaused = defaults.bool(forKey: Keys.hooksPaused)
        hookCountdownSeconds = defaults.object(forKey: Keys.hookCountdownSeconds) as? Int ?? 10

        // Terminal for prompt-template CLI harnesses — load only (persisted by its didSet)
        promptTerminal = defaults.string(forKey: Keys.promptTerminal).flatMap(PromptTerminal.init(rawValue:)) ?? .auto

        // Quick-snooze duration for the `S` verb — default matches `SnoozeDuration.quickDefault`
        defaultSnoozeDuration = defaults.string(forKey: Keys.defaultSnoozeDuration)
            .flatMap { SnoozeDuration(rawValue: $0) } ?? .quickDefault

        // Collapsed sections — default: Postponed + Done + Muted collapsed
        // (low-priority buckets stay folded until the user expands them).
        collapsedSectionsRaw = defaults.stringArray(forKey: Keys.collapsedSectionsRaw)
            ?? [ActionGroup.postponed.rawValue, ActionGroup.done.rawValue,
                ActionGroup.muted.rawValue]

        // Attention policy — defaults are baked into PREvent.defaults
        attentionPolicy = defaults.dictionary(forKey: Keys.attentionPolicy) as? [String: String] ?? [:]
        unreadPRIdsList = defaults.stringArray(forKey: Keys.unreadPRIds) ?? []
        notifMutedNodeIdsList = defaults.stringArray(forKey: Keys.notifMutedNodeIds) ?? []
        pinnedNodeIdsList = defaults.stringArray(forKey: Keys.pinnedNodeIds) ?? []
        // Pure loads — the absent didSet in init is harmless for reads (no writes here).
        featureFlagOverrides = defaults.dictionary(forKey: Keys.featureFlagOverrides) as? [String: String] ?? [:]
        panelHeight     = defaults.object(forKey: Keys.panelHeight) == nil ? 1600 : defaults.integer(forKey: Keys.panelHeight)
        panelMinHeight  = defaults.object(forKey: Keys.panelMinHeight) == nil ? 600 : defaults.integer(forKey: Keys.panelMinHeight)
        // Panel backdrop — default 0 (stock translucent material, unchanged look).
        // Clamped on load so a corrupted/hand-edited value can't reach the view.
        panelBackgroundOpacity = defaults.object(forKey: Keys.panelBackgroundOpacity) == nil
            ? PanelBackdrop.minOpacity
            : PanelBackdrop.clamped(defaults.double(forKey: Keys.panelBackgroundOpacity))

        // Menu-bar badge — default: count "Total Open", follow selected scope
        menuBarMetric = defaults.string(forKey: Keys.menuBarMetric)
            .flatMap { MenuBarMetric(rawValue: $0) } ?? .totalOpen
        menuBarSkipsCollapsed = defaults.object(forKey: Keys.menuBarSkipsCollapsed) == nil
            ? true
            : defaults.bool(forKey: Keys.menuBarSkipsCollapsed)
        menuBarScopeFollowsSelection = defaults.object(forKey: Keys.menuBarScopeFollows) == nil
            ? true
            : defaults.bool(forKey: Keys.menuBarScopeFollows)

        // Needs-a-Human focus — default OFF (CI-focused, conflicts don't dominate)
        includeConflictsInNeedsHuman = defaults.bool(forKey: Keys.includeConflictsInNeedsHuman)
        // Drafts — default ON (show your drafts by default)
        showDrafts = defaults.object(forKey: Keys.showDrafts) == nil
            ? true
            : defaults.bool(forKey: Keys.showDrafts)
        // PR state filter — default Open (a load, so no didSet-in-init write needed)
        prStateFilter = defaults.string(forKey: Keys.prStateFilter).flatMap(PRStateFilter.init(rawValue:)) ?? .open
        // Split drafts into their own section — default OFF (mixed inline)
        splitDrafts = defaults.bool(forKey: Keys.splitDrafts)
        // Auto-unpin merged PRs — default ON
        unpinOnMerge = defaults.object(forKey: Keys.unpinOnMerge) == nil
            ? true
            : defaults.bool(forKey: Keys.unpinOnMerge)
        // Pins bypass the org chip — default OFF (pins are org-scoped)
        pinsIgnoreOrgFilter = defaults.bool(forKey: Keys.pinsIgnoreOrgFilter)

        // For-me review sub-filter — default All (show direct + team)
        forMeReviewFilter = defaults.string(forKey: Keys.forMeReviewFilter)
            .flatMap { ForMeReviewFilter(rawValue: $0) } ?? .all

        // Compact rows — default ON (denser list, more PRs per screen)
        compactRows = defaults.object(forKey: Keys.compactRows) == nil
            ? true
            : defaults.bool(forKey: Keys.compactRows)

        // Needs-a-Human expanded — default collapsed (false); persisted on change
        needsHumanExpanded = defaults.bool(forKey: Keys.needsHumanExpanded)

        // Inbox mute filters
        mutePatterns = defaults.stringArray(forKey: Keys.mutePatterns)
            ?? Self.defaultMutePatterns
        muteBotAuthors = defaults.object(forKey: Keys.muteBotAuthors) == nil
            ? true
            : defaults.bool(forKey: Keys.muteBotAuthors)
        botAllowList       = defaults.stringArray(forKey: Keys.botAllowList) ?? []
        // Offer "Continue session" in the Run Prompt picker — default ON
        offerSessionContinuation = defaults.object(forKey: Keys.offerSessionContinuation) == nil
            ? true
            : defaults.bool(forKey: Keys.offerSessionContinuation)
        committedPRPlacement = defaults.string(forKey: Keys.committedPRPlacement)
            .flatMap { CommittedPRPlacement(rawValue: $0) } ?? .yourPRs
        committedPRBotAuthors = defaults.stringArray(forKey: Keys.committedPRBotAuthors) ?? []
        discoverFocusAuthorPRs = defaults.bool(forKey: Keys.discoverFocusAuthorPRs)
        if let data = defaults.data(forKey: Keys.teamRosters),
           let decoded = try? JSONDecoder().decode([String: TeamRoster].self, from: data) {
            teamRosters = decoded
        } else {
            teamRosters = [:]
        }
        issueRepoWatchLevels = defaults.dictionary(forKey: Keys.issueRepoWatchLevels) as? [String: String] ?? [:]
        issueOrgWatchLevels = defaults.dictionary(forKey: Keys.issueOrgWatchLevels) as? [String: String] ?? [:]
        showNewIssuesInInbox = defaults.object(forKey: Keys.showNewIssuesInInbox) == nil
            ? true : defaults.bool(forKey: Keys.showNewIssuesInInbox)
        watchOwnRepoIssues = defaults.object(forKey: Keys.watchOwnRepoIssues) == nil
            ? true : defaults.bool(forKey: Keys.watchOwnRepoIssues)
        mutedIssueIds = defaults.stringArray(forKey: Keys.mutedIssueIds) ?? []
        unreadIssueIds = defaults.stringArray(forKey: Keys.unreadIssueIds) ?? []
        archivedIssues = defaults.dictionary(forKey: Keys.archivedIssues) as? [String: Double] ?? [:]
        // Review readiness — default ON when unset (absent key → true).
        reviewNotReadyOnConflict = defaults.object(forKey: Keys.reviewNotReadyOnConflict) == nil
            ? true : defaults.bool(forKey: Keys.reviewNotReadyOnConflict)
        reviewNotReadyOnFailingCI = defaults.object(forKey: Keys.reviewNotReadyOnFailingCI) == nil
            ? true : defaults.bool(forKey: Keys.reviewNotReadyOnFailingCI)
        reviewNotReadyOnUnresolvedThreads = defaults.object(forKey: Keys.reviewNotReadyOnUnresolvedThreads) == nil
            ? true : defaults.bool(forKey: Keys.reviewNotReadyOnUnresolvedThreads)
        reviewNotReadyOnMyApproval = defaults.object(forKey: Keys.reviewNotReadyOnMyApproval) == nil
            ? true : defaults.bool(forKey: Keys.reviewNotReadyOnMyApproval)
        // Per-org review focus. Note: the legacy global `reviewFocusAuthors` /
        // `reviewFocusTeams` lists are intentionally NOT migrated into an all-orgs
        // rule — that global apply-everywhere behavior was the bug this replaced
        // (an org-local team slug muting PRs in unrelated orgs). The legacy keys are
        // left on disk (non-destructive) but no longer read by the engine; focus
        // starts empty and is re-declared per org in Settings → Inbox.
        if let data = defaults.data(forKey: Keys.reviewFocusByOrg),
           let decoded = try? JSONDecoder().decode([String: OrgFocusConfig].self, from: data) {
            reviewFocusByOrg = decoded
        } else {
            reviewFocusByOrg = [:]
        }
        muteLabels         = defaults.stringArray(forKey: Keys.muteLabels) ?? []
        if let data = defaults.data(forKey: Keys.inboxMuteOverrides),
           let decoded = try? JSONDecoder().decode([String: Bool].self, from: data) {
            inboxMuteOverrides = decoded
        } else {
            inboxMuteOverrides = [:]
        }

        // PR open target — default GitHub. Linear needs no extra config (the review
        // deep link is derived from the PR URL alone); the optional repo filter
        // narrows which repos use Linear (empty = all).
        prOpenTarget = defaults.string(forKey: Keys.prOpenTarget)
            .flatMap { PROpenTarget(rawValue: $0) } ?? .github
        linearRepoFilter = defaults.stringArray(forKey: Keys.linearRepoFilter) ?? []

        // Preview detection — default ON, with the dash0 + vercel.app suffixes.
        // Authors/labels seed to their defaults on upgrade (absent key → default),
        // so an existing install picks up github-actions[bot] + labelled links
        // without touching Settings.
        vercelPreviewEnabled = defaults.object(forKey: Keys.vercelPreviewEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.vercelPreviewEnabled)
        vercelPreviewDomains = defaults.stringArray(forKey: Keys.vercelPreviewDomains)
            ?? Self.defaultVercelPreviewDomains
        previewCommentAuthors = defaults.stringArray(forKey: Keys.previewCommentAuthors)
            ?? Self.defaultPreviewCommentAuthors
        previewLinkLabels = defaults.stringArray(forKey: Keys.previewLinkLabels)
            ?? Self.defaultPreviewLinkLabels

        // Global shortcut — default ON, ⇧⌃ + ISO section key ("$" on Danish)
        globalShortcutEnabled = defaults.object(forKey: Keys.globalShortcutEnabled) == nil
            ? true
            : defaults.bool(forKey: Keys.globalShortcutEnabled)
        globalShortcutKeyCode = defaults.object(forKey: Keys.globalShortcutKeyCode) == nil
            ? Self.defaultShortcutKeyCode
            : defaults.integer(forKey: Keys.globalShortcutKeyCode)
        globalShortcutModifiers = defaults.object(forKey: Keys.globalShortcutModifiers) == nil
            ? Self.defaultShortcutModifiers
            : UInt(defaults.integer(forKey: Keys.globalShortcutModifiers))

        // Telemetry consent — default OFF (opt-in)
        telemetryEnabled = defaults.bool(forKey: Keys.telemetryEnabled)

        // In-app shortcut bindings — decode from JSON data; default factory bindings
        if let data = defaults.data(forKey: Keys.shortcutBindings),
           let decoded = try? JSONDecoder().decode(InAppShortcutBindings.self, from: data) {
            shortcutBindings = decoded
        } else {
            shortcutBindings = .defaults
        }

        // Launch at login — default OFF.
        launchAtLogin = defaults.object(forKey: Keys.launchAtLogin) == nil
            ? false
            : defaults.bool(forKey: Keys.launchAtLogin)

        // Snooze map — decode from JSON data; default empty
        if let data = defaults.data(forKey: Keys.snoozeMapData) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            snoozeMap = (try? decoder.decode([String: Date].self, from: data)) ?? [:]
        } else {
            snoozeMap = [:]
        }

        // Seed the notification-mute set with any PRs already postponed under the
        // old code (their snooze entries predate the mute set), so currently-
        // postponed PRs are muted immediately rather than only on the next postpone.
        // Runs after `snoozeMap` is decoded and all stored properties are set.
        if !snoozeMap.isEmpty {
            notifMutedNodeIds = notifMutedNodeIds.union(snoozeMap.keys)
        }

        // One-time upgrade of the persisted attention policy to the current
        // version (see `PREvent.migratedPolicy(from:storedVersion:)` for the per-version rules).
        // `level(for:)` honours a stored value over the baked-in default, so a
        // default change alone never reaches a user who has opened the
        // Notifications pane — this is what makes the new default actually land.
        // The explicit `defaults.set` is NOT redundant. Swift does not run
        // property observers for assignments inside the declaring type's own
        // `init`, and `attentionPolicy` is a STORED property whose only
        // persistence path is its `didSet` — so assigning it here changes memory
        // only, while the version key below marks the migration done forever.
        // The net effect was that the new default applied on the launch you would
        // test and silently reverted from the second launch on, permanently.
        //
        // (The `notifMutedNodeIds` seeding above escapes this trap by accident of
        // API shape: that property is COMPUTED, so its setter body assigns the
        // stored `notifMutedNodeIdsList`, and *that* call does fire the observer.)
        //
        // The version key is written regardless, so the upgrade runs exactly once
        // per version.
        let storedPolicyVersion = defaults.integer(forKey: Keys.attentionPolicyMigrationVersion)
        if storedPolicyVersion < PREvent.policyMigrationVersion {
            let migrated = PREvent.migratedPolicy(from: attentionPolicy, storedVersion: storedPolicyVersion)
            if migrated != attentionPolicy {
                attentionPolicy = migrated
                defaults.set(migrated, forKey: Keys.attentionPolicy)
            }
            defaults.set(PREvent.policyMigrationVersion,
                         forKey: Keys.attentionPolicyMigrationVersion)
        }
    }
}


// MARK: - TeamRoster

/// A cached GitHub team membership list. `attemptedAt` (not `fetchedAt`) drives
/// the refresh cadence so a failing team (token without `read:org`) is retried
/// hourly rather than every poll; a failure keeps the last good `members`.
struct TeamRoster: Codable, Equatable {
    var members: [String]
    var fetchedAt: Date?
    var attemptedAt: Date
    var error: String?
}
