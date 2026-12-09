import Foundation
import Combine

/// Runs the Amp CLI away from the main actor and shares cache entries between the overview
/// and prompt picker. The local session registry remains available while Amp is unavailable.
@MainActor
final class AmpThreadLookupCache: ObservableObject {
    private struct ForegroundState: Equatable {
        let request: AmpThreadLookup.Request
        let match: AmpThreadLookup.Match?
        let isLoading: Bool
        let diagnostic: String?
    }

    @Published private var foregroundState: ForegroundState?
    @Published private(set) var lastDiagnostic: (repo: String, number: Int, outcome: String, at: Date)?

    private var schedule = AmpThreadLookup.Schedule()
    private var foreground: AmpThreadLookup.Request?
    private var wakeTask: Task<Void, Never>?
    private var lookups: [AmpThreadLookup.Request: [CheckedContinuation<AmpThreadLookup.Match?, Never>]] = [:]
    static let shared = AmpThreadLookupCache()

    func match(_ request: AmpThreadLookup.Request) -> AmpThreadLookup.Match? {
        schedule.match(request)
    }

    func isLoading(_ request: AmpThreadLookup.Request) -> Bool {
        schedule.isLoading(request, now: Date())
    }

    func diagnostic(_ request: AmpThreadLookup.Request) -> String? {
        schedule.diagnostic(request, now: Date())
    }

    func prefetch(_ requests: [AmpThreadLookup.Request]) {
        schedule.prefetch(requests, now: Date())
        pump()
    }

    func prioritize(_ request: AmpThreadLookup.Request) {
        schedule.prioritize(request)
    }

    /// The current picker target. Passing nil discards any waiting interactive work.
    func refresh(_ request: AmpThreadLookup.Request?) {
        foreground = request
        schedule.request(request, now: Date())
        pump()
    }

    /// Wait for this lookup independently of the picker, sharing in-flight work and backoff.
    func lookup(_ request: AmpThreadLookup.Request) async -> AmpThreadLookup.Match? {
        await withCheckedContinuation { continuation in
            lookups[request, default: []].append(continuation)
            schedule.enqueue(request, now: Date())
            pump()
        }
    }

    private func pump() {
        wakeTask?.cancel()
        wakeTask = nil
        let now = Date()
        schedule.expireEntries(now: now)
        while let request = schedule.startNext(now: now) {
            Task.detached(priority: .utility) { [weak self] in
                let outcome = await Self.run(request)
                await self?.finish(request, outcome: outcome)
            }
        }
        let state = foreground.map {
            ForegroundState(request: $0, match: schedule.match($0),
                            isLoading: schedule.isLoading($0, now: now),
                            diagnostic: schedule.diagnostic($0, now: now))
        }
        if state != foregroundState { foregroundState = state }
        for request in Array(lookups.keys) where !schedule.isLoading(request, now: now) {
            let match = schedule.match(request)
            for continuation in lookups.removeValue(forKey: request) ?? [] {
                continuation.resume(returning: match)
            }
        }
        if let wake = [schedule.nextWake(now: now), schedule.nextHitExpiry].compactMap({ $0 }).min() {
            let delay = min(wake.timeIntervalSince(now), 3_600)
            wakeTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.pump()
            }
        }
    }

    private func finish(_ request: AmpThreadLookup.Request, outcome: AmpThreadLookup.LookupOutcome) {
        let now = Date()
        schedule.finish(request, outcome: outcome, now: now)
        let message: String
        switch outcome {
        case .found(let match): message = "found “\(match.title)”"
        case .none: message = "no linked thread you own"
        case .unavailable(let reason): message = reason
        case .rateLimited:
            message = "Amp rate limited · paused lookups"
            if foreground == request { schedule.request(request, now: now) }
        }
        if foreground == nil || foreground == request {
            lastDiagnostic = (request.repo, request.number, message, now)
        }
        pump()
    }

    nonisolated private static func run(_ request: AmpThreadLookup.Request) async -> AmpThreadLookup.LookupOutcome {
        let (ampPath, pathReason) = await AmpPathCache.shared.resolve()
        guard let ampPath else { return .unavailable(reason: pathReason ?? "amp not found on this Mac") }
        return search(request, ampPath: ampPath)
    }

    nonisolated private static func search(_ request: AmpThreadLookup.Request,
                                           ampPath: String) -> AmpThreadLookup.LookupOutcome {
        let timeout = 5
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("mainline-amp-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: directory, withIntermediateDirectories: false)) != nil else {
            return .unavailable(reason: "couldn't create Amp lookup output directory")
        }
        defer { try? fm.removeItem(at: directory) }
        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        guard fm.createFile(atPath: stdout.path, contents: nil),
              fm.createFile(atPath: stderr.path, contents: nil),
              let output = try? FileHandle(forWritingTo: stdout),
              let errors = try? FileHandle(forWritingTo: stderr) else {
            return .unavailable(reason: "couldn't open Amp lookup output")
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ampPath)
        process.arguments = ["threads", "search", AmpThreadLookup.query(repo: request.repo, number: request.number),
                             "--json", "-n", "5"]
        // A verbose CLI error can fill a pipe and block the child before it exits.
        process.standardOutput = output
        process.standardError = errors
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return .unavailable(reason: "couldn't start amp at \(ampPath)") }

        if done.wait(timeout: .now() + .seconds(timeout)) == .timedOut {
            if process.isRunning { process.terminate() }
            _ = done.wait(timeout: .now() + 1)
            return .unavailable(reason: "timed out after \(timeout)s")
        }
        if process.terminationStatus != 0 {
            let diagnostic = (try? String(contentsOf: stderr, encoding: .utf8)) ?? ""
            if let limit = AmpThreadLookup.rateLimit(in: diagnostic, now: Date()) { return limit }
            let detail = diagnostic.split(whereSeparator: \.isNewline).first.map { ": " + $0.prefix(200) } ?? ""
            return .unavailable(reason: "amp exited \(process.terminationStatus)\(detail)")
        }
        guard let data = try? Data(contentsOf: stdout), let matches = AmpThreadLookup.parse(data) else {
            return .unavailable(reason: "Amp returned unreadable thread results")
        }
        return AmpThreadLookup.pick(matches).map(AmpThreadLookup.LookupOutcome.found) ?? .none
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
