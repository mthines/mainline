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

    /// Starts a background lookup when there is no fresh cache entry and none already in
    /// flight for this PR; safe to call on every render (the picker's `onAppear`).
    func refresh(repo: String, number: Int) {
        let key = Self.key(repo: repo, number: number)
        if let entry = cache[key], Date().timeIntervalSince(entry.fetchedAt) < Self.ttl { return }
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        Task.detached(priority: .utility) { [weak self] in
            let outcome = Self.run(repo: repo, number: number)
            await self?.apply(key: key, outcome: outcome)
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
    private func apply(key: String, outcome: AmpThreadLookup.LookupOutcome) {
        inFlight.remove(key)
        switch outcome {
        case .found(let match):
            cache[key] = Entry(match: match, fetchedAt: Date())
            revision += 1
        case .none:
            cache[key] = Entry(match: nil, fetchedAt: Date())
            revision += 1
        case .unavailable:
            break   // no cache write; next refresh() retries
        }
    }

    private static func key(repo: String, number: Int) -> String { SessionRegistry.key(repo: repo, number: number) }

    /// Runs the CLI and reports what it found. Blocks the detached task it runs on, never
    /// the main actor.
    nonisolated private static func run(repo: String, number: Int) -> AmpThreadLookup.LookupOutcome {
        guard let ampPath = AmpPathCache.resolve() else { return .unavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ampPath)
        // `-n 5`: `pick` only ever needs the most-recently-updated match, but caps the
        // result count regardless of how many threads end up linked to one PR, so the
        // read-after-exit below stays far under a pipe's buffer whatever the history.
        process.arguments = ["threads", "search", AmpThreadLookup.query(repo: repo, number: number),
                             "--json", "-n", "5"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return .unavailable }

        // The capped query output is a handful of short JSON objects — far under a pipe's
        // buffer, so reading it only after the process ends can't deadlock here.
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            return .unavailable
        }
        guard process.terminationStatus == 0 else { return .unavailable }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let match = AmpThreadLookup.pick(AmpThreadLookup.parse(data)) else { return .none }
        return .found(match)
    }
}

/// Resolves and caches the `amp` binary's path for the app's lifetime, so only the very
/// first lookup across the whole run ever pays for a `zsh -il` login-shell spawn — the
/// second half of the reported bug: re-resolving on every single lookup meant a slow shell
/// init (nvm, rbenv, a network check in `.zshrc`, …) ate into the 5s budget every time,
/// not just once.
///
/// A `nonisolated` enum, not part of `AmpThreadLookupCache`, because `resolveAmpPath()` runs
/// on a detached task, never the main actor, and a plain `static var` there would race.
private enum AmpPathCache {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String??   // outer optional = "not yet resolved"; inner = the result
        func get() -> String?? { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ v: String?) { lock.lock(); defer { lock.unlock() }; value = .some(v) }
    }
    private static let box = Box()
    /// Same bound as `AmpThreadLookupCache.timeout`, duplicated so this file's two halves
    /// don't need to agree on cross-type actor isolation for a `static let`.
    private static let shellTimeout: TimeInterval = 5

    /// `amp`'s path, resolved once and cached — including a cached "not found" (nil), so a
    /// machine with no `amp` installed never repeats the shell fallback on every lookup
    /// either. A genuinely transient resolution failure is not a case here: resolution
    /// either finds a path or it doesn't; the *lookup* that uses the path is what can time
    /// out transiently, and that failure is `AmpThreadLookup.LookupOutcome.unavailable`,
    /// handled by the cache above, never by caching "no amp path" on a timeout.
    static func resolve() -> String? {
        if case .some(let cached) = box.get() { return cached }
        let found = resolveAmpPath()
        box.set(found)
        return found
    }

    /// `amp` on PATH, checking the usual install locations first — a GUI app's environment
    /// doesn't include a login shell's PATH additions (Homebrew, nvm, pipx, …), so those
    /// are checked before falling back to asking a login shell directly. `~/.local/bin` is
    /// where `pip install --user`, `pipx`, and several other installers put their binaries,
    /// and is a common place for a user's own symlink to `amp` too.
    private static func resolveAmpPath() -> String? {
        let candidates = [
            "\(NSHomeDirectory())/.amp/bin/amp",
            "\(NSHomeDirectory())/.local/bin/amp",
            "/opt/homebrew/bin/amp",
            "/usr/local/bin/amp",
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }

        let which = Process()
        which.executableURL = URL(fileURLWithPath: "/bin/zsh")
        which.arguments = ["-il", "-c", "command -v amp"]
        let outPipe = Pipe()
        which.standardOutput = outPipe
        which.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        which.terminationHandler = { _ in done.signal() }
        guard (try? which.run()) != nil else { return nil }

        // A login shell can hang (a slow .zshrc, a network check it runs at startup);
        // bound it the same way the real CLI call is bounded, so a hung shell can't
        // permanently wedge resolution. This path only ever runs once per launch now
        // (the result, found or not, is cached above), so a slow-but-successful shell
        // here no longer costs every later lookup its own timeout budget.
        if done.wait(timeout: .now() + shellTimeout) == .timedOut {
            which.terminate()
            _ = done.wait(timeout: .now() + 1)
            return nil
        }
        guard which.terminationStatus == 0 else { return nil }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false) ? out : nil
    }
}
