import SwiftUI
import Charts

/// Analytics tab: merge throughput and open-PR load for the selected scope, from
/// GitHub search counts (`AnalyticsStore`). Mine / Everyone picks whose PRs count.
struct AnalyticsView: View {
    @ObservedObject var manager: PRManager
    @ObservedObject var store: AnalyticsStore
    @ObservedObject var scopeStore: ScopeStore

    init(manager: PRManager) {
        self.manager = manager
        self.store = manager.analyticsStore
        self.scopeStore = manager.scopeStore
    }

    private var base: String? {
        PRAnalytics.baseQualifier(audience: store.audience, scope: scopeStore.selectedScope,
                                  knownOrgs: manager.knownOrgs)
    }

    var body: some View {
        let base = self.base
        VStack(alignment: .leading, spacing: 0) {
            controls(base: base)
            if base == nil {
                message("No orgs to count yet. Pick a scope, or switch to Mine.")
            } else if let error = store.errorMessage, store.report == PRAnalytics.Report(), !store.isLoading {
                message(error)
            } else {
                // Each chart draws as soon as its own values are in.
                if let weekly = store.report.weekly { weeklyChart(weekly) } else { pending("Merged per week") }
                if let wow = store.report.weekOverWeek { weekOverWeekChart(wow) } else { pending("Merged this week vs last week") }
                if let open = store.report.openPerDay { openChart(open) } else { pending("Open PRs at end of day") }
            }
        }
        .padding(.bottom, 8)
        .task(id: base) { await refresh(base: base) }
    }

    private func refresh(base: String?, force: Bool = false) async {
        await store.refresh(base: base, login: manager.settings.githubUsername, client: manager.client, force: force)
    }

    // MARK: - Controls

    private func controls(base: String?) -> some View {
        HStack(spacing: 8) {
            Picker("Whose PRs", selection: $store.audience) {
                ForEach(AnalyticsAudience.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .help(base.map { "Counting PRs matching: \($0)" } ?? "")

            Spacer()

            if let error = store.errorMessage, store.report != PRAnalytics.Report() {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .help(error)
            }
            if store.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Button {
                    Task { await refresh(base: base, force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(base == nil)
                .help(store.fetchedAt.map { "Reload today and this week (loaded \($0.formatted(date: .omitted, time: .shortened)))" }
                      ?? "Reload today and this week")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Charts

    private func weeklyChart(_ weekly: [PRAnalytics.Point]) -> some View {
        let total = weekly.reduce(0) { $0 + $1.value }
        let thisWeekStart = weekly.last?.date
        let calendar = Calendar.current
        // Explicit month starts: an automatic stride also labels the month after the last
        // week, which the plot clips at its right edge.
        let monthStarts = Set(weekly.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
            .filter { $0 >= (weekly.first?.date ?? .distantPast) && $0 <= (thisWeekStart ?? .distantFuture) }
            .sorted()
        return section("Merged per week", detail: "last 13 weeks · \(total.formatted()) total") {
            Chart(weekly) { point in
                BarMark(x: .value("Week", point.date, unit: .weekOfYear),
                        y: .value("Merged", point.value))
                    .foregroundStyle(Color.accentColor.opacity(point.date == thisWeekStart ? 0.45 : 0.9))
                    .annotation(position: .top, spacing: 2) {
                        Text(point.value.formatted(.number.notation(.compactName)))
                            .font(.system(size: 8)).foregroundStyle(.secondary)
                    }
            }
            .chartXAxis {
                AxisMarks(values: monthStarts) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.month(.abbreviated), centered: false)
                }
            }
        }
    }

    private func weekOverWeekChart(_ wow: PRAnalytics.WeekOverWeek) -> some View {
        let labels = wow.weekdayLabels
        let today = wow.thisWeek.count
        let thisWeek = wow.thisWeek.last ?? 0
        let lastWeekSoFar = today > 0 ? wow.lastWeek[today - 1] : 0
        let rows = wow.lastWeek.enumerated().map { DayRow(week: "Last week", day: labels[$0], value: $1) }
            + wow.thisWeek.enumerated().map { DayRow(week: "This week", day: labels[$0], value: $1) }
        return section("Merged this week vs last week",
                       detail: "\(thisWeek.formatted()) so far · \(lastWeekSoFar.formatted()) by \(labels[max(today - 1, 0)]) last week") {
            Chart(rows) { row in
                LineMark(x: .value("Day", row.day), y: .value("Merged", row.value))
                    .foregroundStyle(by: .value("Week", row.week))
                PointMark(x: .value("Day", row.day), y: .value("Merged", row.value))
                    .foregroundStyle(by: .value("Week", row.week))
                    .symbolSize(16)
            }
            .chartXScale(domain: labels)
            .chartForegroundStyleScale(["Last week": Color.secondary, "This week": Color.accentColor])
            .chartLegend(position: .top, alignment: .trailing, spacing: 2)
        }
    }

    private func openChart(_ openPerDay: [PRAnalytics.Point]) -> some View {
        let now = openPerDay.last?.value ?? 0
        let first = openPerDay.first?.value ?? 0
        let delta = now - first
        // Weekly ticks from the first day, minus any too close to the right edge to fit a label.
        let days = openPerDay.map(\.date)
        let ticks = stride(from: 0, to: max(days.count - 3, 0), by: 7).map { days[$0] }
        return section("Open PRs at end of day",
                       detail: "last 30 days · \(now.formatted()) now (\(delta.formatted(.number.sign(strategy: .always()))))") {
            Chart(openPerDay) { point in
                LineMark(x: .value("Day", point.date, unit: .day), y: .value("Open", point.value))
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis {
                AxisMarks(values: ticks) { _ in
                    AxisGridLine()
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                }
            }
        }
    }

    // MARK: - Layout

    /// A chart's place while its values load, the same height so nothing jumps when it draws.
    private func pending(_ title: String) -> some View {
        section(title, detail: store.isLoading ? "loading…" : "not loaded") {
            Group {
                if store.isLoading { ProgressView().controlSize(.small) } else { Color.clear }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func section<Content: View>(_ title: String, detail: String,
                                        @ViewBuilder chart: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.caption).fontWeight(.bold)
                Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            chart()
                .frame(height: 120)
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .padding(.horizontal, 24)
    }
}

private struct DayRow: Identifiable {
    let week: String
    let day: String
    let value: Int
    var id: String { week + day }
}
