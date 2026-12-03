import Foundation
import Combine

/// Impure shell: runs `amp threads search` off the main thread and caches each PR's result
/// briefly, so the picker's repeated renders — and reopening it on the same PR within a few
/// seconds — never relaunch the CLI. A lookup still in flight, or one that already came back
/// empty, reads as "no thread yet": `PromptPickerView` never blocks on it, and
/// `PromptEngine.continueSession` falls back to `SessionRegistry` until a result lands (or
/// forever, if `amp` isn't installed or the PR has no linked thread). See
/// `AmpThreadLookup.swift` for the pure query/parse/pick this wraps.
@MainActor
final class AmpThreadLookupCache: ObservableObject {
    private struct Entry { let match: AmpThreadLookup.Match?; let fetchedAt: Date }

    /// Bumped on every completed lookup so a view reading `match(repo:number:)` through
    /// `@ObservedObject` re-renders once a result lands, without exposing the cache dict.
    @Published private var revision = 0

    private var cache: [String: Entry] = [:]
    private var inFlight: Set<String> = []

    /// The most recent lookup's outcome, for one PR, as plain text — e.g. "found a thread",
    /// "no thread found", "amp not found on this Mac", "exited 1: not logged in". Shown in
    /// Settings → Prompts → Session reuse so a user whose lookup never resolves can see
    /// WHY without needing a terminal. Not cached, not part of the TTL'd result: every
    /// completed lookup (hit, miss, or unavailable) overwrites it.
    @Published private(set) var lastDiagnostic: (repo: String, number: Int, outcome: String, at: Date)?

    /// How long a cached result (hit or miss) is trusted before `refresh` runs the CLI
    /// again. Short enough that a thread opened moments ago shows up before you'd notice,
    /// long enough that reopening the picker on the same PR costs no second shell-out.
    static let ttl: TimeInterval = 60
    /// `amp threads search` is a network call; generous so a slow connection still
    /// resolves, short enough a hung CLI can't leave "Continue session" looking stuck.
    static let timeout: TimeInterval = 5

    static let shared = AmpThreadLookupCache()

    /// The cached Amp thread for this PR, or nil when there is no fresh entry yet, or the
    /// last lookup found none. Never triggers a lookup itself — call `refresh` for that.
    func match(repo: String, number: Int) -> AmpThreadLookup.Match? {
        _ = revision   // read to subscribe this call site to cache updates
        return cache[Self.key(repo: repo, number: number)]?.match
    }

    /// Whether a lookup for this PR is in flight right now — the only way a view can tell
    /// "still checking" apart from "checked, found nothing", since both read as `match ==
    /// nil`. Lets the picker show a transient status instead of silently updating later.
    func isLoading(repo: String, number: Int) -> Bool {
        _ = revision   // read to subscribe this call site to cache updates
        return inFlight.contains(Self.key(repo: repo, number: number))
    }

    /// Starts a background lookup when there is no fresh cache entry and none already in
    /// flight for this PR; safe to call on every render (the picker's `onAppear`).
    func refresh(repo: String, number: Int) {
        let key = Self.key(repo: repo, number: number)
        if let entry = cache[key], Date().timeIntervalSince(entry.fetchedAt) < Self.ttl { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        revision += 1   // so isLoading(...) observers show the status at once, not on completion
        Task.detached(priority: .utility) { [weak self] in
            let outcome = await Self.run(repo: repo, number: number)
            await self?.apply(key: key, repo: repo, number: number, outcome: outcome)
        }
    }

    /// Only `.found`/`.none` are written to the cache — a confirmed answer, good for the
    /// TTL. `.unavailable` (amp not found yet, a timed-out process, a non-zero exit) is
    /// deliberately NOT cached: it clears `inFlight` so the key is eligible again, but
    /// leaves no entry, so the very next `refresh()` call (the picker's next render, or
    /// reopening it) retries instead of reading a stale miss for up to `ttl` seconds. This
    /// is what turned the reported bug — a cold-start `zsh -il` spawn plus the network
    /// round-trip exceeding `timeout` — into "Continue session never appears for a minute"
    /// instead of "appears a moment late".
    private func apply(key: String, repo: String, number: Int, outcome: AmpThreadLookup.LookupOutcome) {
        inFlight.remove(key)
        switch outcome {
        case .found(let match):
            cache[key] = Entry(match: match, fetchedAt: Date())
            lastDiagnostic = (repo, number, "found \u{201C}\(match.title)\u{201D}", Date())
            revision += 1
        case .none:
            cache[key] = Entry(match: nil, fetchedAt: Date())
            lastDiagnostic = (repo, number, "no thread linked to this PR", Date())
            revision += 1
        case .unavailable(let reason):
            lastDiagnostic = (repo, number, reason, Date())
            revision += 1   // no cache write, but isLoading(...) observers still need to know it's done
        }
    }

    private static func key(repo: String, number: Int) -> String { SessionRegistry.key(repo: repo, number: number) }

    /// Runs the CLI and reports what it found. Blocks the detached task it runs on, never
    /// the main actor.
    nonisolated private static func run(repo: String, number: Int) async -> AmpThreadLookup.LookupOutcome {
        let (ampPath, pathReason) = await AmpPathCache.shared.resolve()
        guard let ampPath else { return .unavailable(reason: pathReason ?? "amp not found on this Mac") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ampPath)
        // `-n 5`: `pick` only ever needs the most-recently-updated match, but caps the
        // result count regardless of how many threads end up linked to one PR, so the
        // read-after-exit below stays far under a pipe's buffer whatever the history.
        process.arguments = ["threads", "search", AmpThreadLookup.query(repo: repo, number: number),
                             "--json", "-n", "5"]
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return .unavailable(reason: "couldn't start amp at \(ampPath)") }

        // The capped query output is a handful of short JSON objects — far under a pipe's
        // buffer, so reading it only after the process ends can't deadlock here.
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            return .unavailable(reason: "timed out after \(Int(timeout))s")
        }
        guard process.terminationStatus == 0 else {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (errText?.isEmpty == false) ? errText!.split(separator: "\n").first.map(String.init) : nil
            return .unavailable(reason: "amp exited \(process.terminationStatus)" + (detail.map { ": \($0)" } ?? ""))
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let match = AmpThreadLookup.pick(AmpThreadLookup.parse(data)) else { return .none }
        return .found(match)
    }
}

/// Resolves and caches the `amp` binary's path, so a steady-state machine with `amp` in one
/// of the usual places pays for at most one `zsh -il` login-shell spawn, ever — the second
/// half of the reported bug: re-resolving on every single lookup meant a slow shell init
/// (nvm, rbenv, a network check in `.zshrc`, …) ate into the 5s budget every single time,
/// not just once.
///
/// An actor, mirroring `KeychainHelper.TokenCache`'s shape: actor isolation serializes
/// concurrent `resolve()` calls for free, so two lookups racing to resolve for the first
/// time (e.g. the picker opening on two different PRs moments apart) queue onto the same
/// actor instead of each spawning their own shell — a real race the first version of this
/// fix (a plain `NSLock`-protected box, checked outside the lock) did not actually close.
private actor AmpPathCache {
    static let shared = AmpPathCache()

    /// `nil` = not yet resolved. A resolved path is cached for the app's lifetime (a
    /// working binary doesn't move); a resolved *miss* is cached only for `negativeTTL`, so
    /// installing `amp` mid-session (no relaunch) is picked up within a minute instead of
    /// never — the cost of a cache-forever miss `AmpThreadLookupCache`'s own TTL already
    /// exists to avoid for the thread lookup itself.
    private var found: String?
    private var lastMiss: (reason: String, at: Date)?
    private static let negativeTTL: TimeInterval = 60
    /// Same bound as `AmpThreadLookupCache.timeout`.
    private static let shellTimeout: TimeInterval = 5

    /// The resolved path, or nil plus a human-readable reason it could not be found —
    /// surfaced by `AmpThreadLookupCache.lastDiagnostic` instead of a bare "not found".
    func resolve() -> (path: String?, reason: String?) {
        if let found { return (found, nil) }
        if let lastMiss, Date().timeIntervalSince(lastMiss.at) < Self.negativeTTL { return (nil, lastMiss.reason) }
        let (result, reason) = Self.resolveAmpPath()
        if let result {
            found = result
        } else {
            lastMiss = (reason ?? "amp not found", Date())
        }
        return (result, reason)
    }

    /// `amp` on PATH, checking the usual install locations first — a GUI app's environment
    /// doesn't include a login shell's PATH additions (Homebrew, nvm, pipx, …), so those
    /// are checked before falling back to asking a login shell directly. `~/.local/bin` is
    /// where `pip install --user`, `pipx`, and several other installers put their binaries,
    /// and is a common place for a user's own symlink to `amp` too.
    nonisolated private static func resolveAmpPath() -> (path: String?, reason: String?) {
        let candidates = [
            "\(NSHomeDirectory())/.amp/bin/amp",
            "\(NSHomeDirectory())/.local/bin/amp",
            "/opt/homebrew/bin/amp",
            "/usr/local/bin/amp",
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return (found, nil)
        }

        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/bin/zsh")
        which.arguments = ["-il", "-c", "command -v amp"]
        let outPipe = Pipe()
        which.standardOutput = outPipe
        which.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        which.terminationHandler = { _ in done.signal() }
        guard (try? which.run()) != nil else { return (nil, "couldn't start a shell to look for amp") }

        // A login shell can hang (a slow .zshrc, a network check it runs at startup);
        // bound it the same way the real CLI call is bounded, so a hung shell can't
        // permanently wedge resolution. This path only ever runs once per launch now
        // (the result, found or not, is cached above), so a slow-but-successful shell
        // here no longer costs every later lookup its own timeout budget.
        if done.wait(timeout: .now() + shellTimeout) == .timedOut {
            which.terminate()
            _ = done.wait(timeout: .now() + 1)
            return (nil, "shell lookup for amp timed out after \(Int(shellTimeout))s")
        }
        guard which.terminationStatus == 0 else { return (nil, "amp not found on PATH") }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let out, !out.isEmpty else { return (nil, "amp not found on PATH") }
        return (out, nil)
    }
}
