import Foundation

/// Owns the Analytics tab's data: fetched on demand while the tab is shown, never from the
/// poll loop. Every plotted value is cached by its `PRAnalytics.Slot` key, prefixed with the
/// login (Mine searches say `author:@me`). Values for periods that had settled when fetched
/// are final and kept on disk; values still in progress are reused for `PRAnalytics.maxAge`.
/// So a load fetches only today and this week, and a view seen before draws at once.
@MainActor
final class AnalyticsStore: ObservableObject {
    @Published private(set) var report = PRAnalytics.Report()
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// When the shown values that are still in progress were fetched.
    @Published private(set) var fetchedAt: Date?

    @Published var audience: AnalyticsAudience {
        didSet { UserDefaults.standard.set(audience.rawValue, forKey: Self.audienceKey) }
    }

    private var cache: [String: PRAnalytics.CachedValue] = [:]
    private var cacheLoaded = false
    /// The view the published state belongs to; a load for any other view drops its results.
    private var current: String?
    private var loading: String?

    private static let audienceKey = "analyticsAudience"

    init() {
        audience = UserDefaults.standard.string(forKey: Self.audienceKey)
            .flatMap(AnalyticsAudience.init(rawValue:)) ?? .mine
    }

    private static var storageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("com.mainline.github-pr-notifier", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("analytics-cache.json")
    }

    /// Shows the report for `base` from the cache, then fetches whatever it lacks.
    /// `force` refetches values still in progress; final values never change.
    func refresh(base: String?, login: String, client: GitHubClient, force: Bool = false) async {
        guard let base else {
            current = nil; loading = nil
            report = PRAnalytics.Report(); errorMessage = nil; fetchedAt = nil; isLoading = false
            return
        }
        let view = "\(login.lowercased()) \(base)"
        if loading == view && !force { return }
        await loadCacheOnce()

        let calendar = Calendar.current
        let now = Date()
        let windows = PRAnalytics.windows(now: now, calendar: calendar)
        let slots = PRAnalytics.slots(base: base, windows: windows, calendar: calendar)
        func cacheKey(_ slot: PRAnalytics.Slot) -> String { "\(login.lowercased()) \(slot.key)" }

        // A forced reload keeps showing the in-progress values while it refetches them.
        var values: [String: Int] = [:]
        var missing: [PRAnalytics.Slot] = []
        var oldestInProgress: Date?
        for slot in slots {
            guard let cached = cache[cacheKey(slot)], PRAnalytics.isUsable(cached, now: now) else {
                missing.append(slot)
                continue
            }
            values[slot.key] = cached.value
            if !PRAnalytics.isFinal(cached) {
                oldestInProgress = min(oldestInProgress ?? cached.fetchedAt, cached.fetchedAt)
                if force { missing.append(slot) }
            }
        }
        current = view
        report = PRAnalytics.report(values: values, slots: slots, windows: windows, calendar: calendar)
        fetchedAt = oldestInProgress
        errorMessage = nil

        guard !missing.isEmpty else {
            isLoading = false
            return
        }
        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }

        loading = view
        isLoading = true
        defer {
            if loading == view { loading = nil; isLoading = false }
        }

        // One request group per chart, all at once, so each chart draws as soon as its own
        // values arrive instead of waiting for the slowest.
        await withTaskGroup(of: (slots: [PRAnalytics.Slot], result: Result<[Int], Error>).self) { group in
            for chart in PRAnalytics.Chart.allCases {
                let chartSlots = missing.filter { $0.chart == chart }
                guard !chartSlots.isEmpty else { continue }
                group.addTask {
                    do {
                        return (chartSlots, .success(try await client.searchCounts(chartSlots.flatMap(\.queries), token: token)))
                    } catch {
                        return (chartSlots, .failure(error))
                    }
                }
            }
            for await (chartSlots, result) in group {
                switch result {
                case .success(let counts):
                    let fetched = Date()
                    var rest = counts[...]
                    for slot in chartSlots {
                        let value = rest.prefix(slot.queries.count).reduce(0, +)
                        rest = rest.dropFirst(slot.queries.count)
                        cache[cacheKey(slot)] = PRAnalytics.CachedValue(value: value, end: slot.end, fetchedAt: fetched)
                        values[slot.key] = value
                    }
                    guard current == view else { continue }
                    report = PRAnalytics.report(values: values, slots: slots, windows: windows, calendar: calendar)
                    fetchedAt = force ? fetched : min(oldestInProgress ?? fetched, fetched)
                case .failure(GitHubAPIError.cancelled):
                    continue
                case .failure(let error):
                    if current == view { errorMessage = error.localizedDescription }
                }
            }
        }
        saveCache()
    }

    private func loadCacheOnce() async {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        let url = Self.storageURL
        let loaded = await Task.detached(priority: .utility) { () -> [String: PRAnalytics.CachedValue]? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode([String: PRAnalytics.CachedValue].self, from: data)
        }.value
        // Anything fetched while the file loaded is newer.
        cache.merge(loaded ?? [:]) { mine, _ in mine }
    }

    private func saveCache() {
        let snapshot = PRAnalytics.persistable(cache, now: Date())
        let url = Self.storageURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}
