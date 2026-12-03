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
            let match = Self.run(repo: repo, number: number)
            await self?.store(key: key, match: match)
        }
    }

    private func store(key: String, match: AmpThreadLookup.Match?) {
        cache[key] = Entry(match: match, fetchedAt: Date())
        inFlight.remove(key)
        revision += 1
    }

    private static func key(repo: String, number: Int) -> String { SessionRegistry.key(repo: repo, number: number) }

    /// Runs the CLI and returns the thread to offer, or nil on any failure (no match, `amp`
    /// not found, not signed in, timed out) — a lookup that can't answer is exactly a cache
    /// miss, so the caller falls back to `SessionRegistry` the same way it would with no
    /// lookup at all. Blocks the detached task it runs on, never the main actor.
    nonisolated private static func run(repo: String, number: Int) -> AmpThreadLookup.Match? {
        guard let ampPath = resolveAmpPath() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ampPath)
        process.arguments = ["threads", "search", AmpThreadLookup.query(repo: repo, number: number), "--json"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return nil }

        // The query's output is a handful of short JSON objects — far under a pipe's
        // buffer, so reading it only after the process ends can't deadlock here.
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 1)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        return AmpThreadLookup.pick(AmpThreadLookup.parse(data))
    }

    /// `amp` on PATH, checking the usual install locations first — a GUI app's environment
    /// doesn't include a login shell's PATH additions (Homebrew, nvm, …), so those are
    /// checked before falling back to asking a login shell directly.
    nonisolated private static func resolveAmpPath() -> String? {
        let candidates = [
            "\(NSHomeDirectory())/.amp/bin/amp",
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
        guard (try? which.run()) != nil else { return nil }
        which.waitUntilExit()
        guard which.terminationStatus == 0 else { return nil }
        let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (out?.isEmpty == false) ? out : nil
    }
}
