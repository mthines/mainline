import Foundation

/// Owns the Analytics tab's report: fetched on demand while the tab is shown, never from the
/// poll loop, and kept per search scope for `maxAge` so reopening the panel costs nothing.
@MainActor
final class AnalyticsStore: ObservableObject {
    @Published private(set) var report: PRAnalytics.Report?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    @Published var audience: AnalyticsAudience {
        didSet { UserDefaults.standard.set(audience.rawValue, forKey: Self.audienceKey) }
    }

    /// The search qualifier `report` was built for.
    private var reportBase: String?
    private var loadingBase: String?

    private static let audienceKey = "analyticsAudience"
    private static let maxAge: TimeInterval = 10 * 60

    init() {
        audience = UserDefaults.standard.string(forKey: Self.audienceKey)
            .flatMap(AnalyticsAudience.init(rawValue:)) ?? .mine
    }

    /// Loads the report for `base` unless a fresh one is already shown or loading.
    func refresh(base: String?, client: GitHubClient, force: Bool = false) async {
        guard let base else {
            report = nil; reportBase = nil; errorMessage = nil
            loadingBase = nil; isLoading = false
            return
        }
        if loadingBase == base { return }
        if !force, reportBase == base, let report, Date().timeIntervalSince(report.fetchedAt) < Self.maxAge { return }
        if reportBase != base { report = nil }

        guard let token = await KeychainHelper.loadToken(), !token.isEmpty else { return }
        let calendar = Calendar.current
        let now = Date()
        let windows = PRAnalytics.windows(now: now, calendar: calendar)

        loadingBase = base
        isLoading = true
        errorMessage = nil
        defer {
            if loadingBase == base { loadingBase = nil; isLoading = false }
        }
        do {
            let counts = try await client.searchCounts(
                PRAnalytics.queries(base: base, windows: windows, calendar: calendar), token: token)
            // The scope or audience may have changed while this was in flight.
            guard loadingBase == base else { return }
            report = PRAnalytics.report(counts: counts, windows: windows, calendar: calendar, fetchedAt: now)
            reportBase = base
        } catch GitHubAPIError.cancelled {
            return
        } catch {
            guard loadingBase == base else { return }
            errorMessage = error.localizedDescription
        }
    }
}
