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
            } else if let report = store.report {
                weeklyChart(report)
                weekOverWeekChart(report)
                openChart(report)
            } else if let error = store.errorMessage {
                message(error)
            } else {
                HStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
                    .padding(.vertical, 40)
            }
        }
        .padding(.bottom, 8)
        .task(id: base) { await store.refresh(base: base, client: manager.client) }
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

            if let error = store.errorMessage, store.report != nil {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(Color(nsColor: .systemOrange))
                    .help(error)
            }
            if store.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Button {
                    Task { await store.refresh(base: base, client: manager.client, force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(base == nil)
                .help(store.report.map { "Reload analytics (loaded \($0.fetchedAt.formatted(date: .omitted, time: .shortened)))" }
                      ?? "Reload analytics")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    // MARK: - Charts

    private func weeklyChart(_ report: PRAnalytics.Report) -> some View {
        let total = report.weekly.reduce(0) { $0 + $1.value }
        let thisWeekStart = report.weekly.last?.date
        let calendar = Calendar.current
        // Explicit month starts: an automatic stride also labels the month after the last
        // week, which the plot clips at its right edge.
        let monthStarts = Set(report.weekly.compactMap { calendar.dateInterval(of: .month, for: $0.date)?.start })
            .filter { $0 >= (report.weekly.first?.date ?? .distantPast) && $0 <= (thisWeekStart ?? .distantFuture) }
            .sorted()
        return section("Merged per week", detail: "last 13 weeks · \(total.formatted()) total") {
            Chart(report.weekly) { point in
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

    private func weekOverWeekChart(_ report: PRAnalytics.Report) -> some View {
        let labels = report.weekdayLabels
        let today = report.thisWeekCumulative.count
        let thisWeek = report.thisWeekCumulative.last ?? 0
        let lastWeekSoFar = today > 0 ? report.lastWeekCumulative[today - 1] : 0
        let rows = report.lastWeekCumulative.enumerated().map { DayRow(week: "Last week", day: labels[$0], value: $1) }
            + report.thisWeekCumulative.enumerated().map { DayRow(week: "This week", day: labels[$0], value: $1) }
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

    private func openChart(_ report: PRAnalytics.Report) -> some View {
        let now = report.openPerDay.last?.value ?? 0
        let first = report.openPerDay.first?.value ?? 0
        let delta = now - first
        // Weekly ticks from the first day, minus any too close to the right edge to fit a label.
        let days = report.openPerDay.map(\.date)
        let ticks = stride(from: 0, to: max(days.count - 3, 0), by: 7).map { days[$0] }
        return section("Open PRs at end of day",
                       detail: "last 30 days · \(now.formatted()) now (\(delta.formatted(.number.sign(strategy: .always()))))") {
            Chart(report.openPerDay) { point in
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
