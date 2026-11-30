import AppKit
import Charts
import IBatYouCore
import SwiftUI

private enum AppDetailChartMetric: String, CaseIterable, Identifiable {
    case power = "전력 (W)"
    case cpu = "CPU (%)"
    case memory = "메모리 (MB)"

    var id: String { rawValue }

    func title(in language: AppLanguage) -> String {
        guard language == .english else { return rawValue }
        switch self {
        case .power: return "Power (W)"
        case .cpu: return "CPU (%)"
        case .memory: return "Memory (MB)"
        }
    }
}

/// Equatable-isolated per-app time-series chart so scrolling never re-tessellates chart geometry.
private struct AppDetailStaticChart: View, Equatable {
    let series: [AppSample]
    let metric: AppDetailChartMetric
    let language: AppLanguage

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.language == rhs.language
            && lhs.metric == rhs.metric
            && lhs.series.count == rhs.series.count
            && lhs.series.first?.id == rhs.series.first?.id
            && lhs.series.last?.id == rhs.series.last?.id
    }

    var body: some View {
        let color: Color = {
            switch metric {
            case .power: return AppTheme.accent
            case .cpu: return AppTheme.blue
            case .memory: return AppTheme.memory
            }
        }()

        Chart {
            ForEach(series) { sample in
                let yVal: Double = {
                    switch metric {
                    case .power: return sample.estimatedPowerW
                    case .cpu: return sample.cpuPercent
                    case .memory: return sample.memoryMB
                    }
                }()

                AreaMark(
                    x: .value("Time", sample.timestamp),
                    y: .value(metric.rawValue, yVal)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [color.opacity(0.24), color.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("Time", sample.timestamp),
                    y: .value(metric.rawValue, yVal)
                )
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2.0))
                .interpolationMethod(.linear)
            }
        }
        .environment(\.locale, language.locale)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let v = val.as(Double.self) {
                        switch metric {
                        case .power:
                            Text(String(format: "%.1fW", v))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                        case .cpu:
                            Text(String(format: "%.0f%%", v))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                        case .memory:
                            Text(String(format: "%.0fMB", v))
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

/// Clean, uncluttered Equatable row view inside `LazyVStack` (120fps ProMotion scroll-safe, zero GeometryReader).
private struct AppRankingRowView: View, Equatable {
    let summary: AppPeriodSummary
    let displayTitle: String
    let icon: NSImage
    let isSelected: Bool
    let ratio: Double
    let totalAllAppsWh: Double
    let onSelect: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary == rhs.summary
            && lhs.displayTitle == rhs.displayTitle
            && lhs.isSelected == rhs.isSelected
            && Int(lhs.ratio * 1000) == Int(rhs.ratio * 1000)
            && Int(lhs.totalAllAppsWh * 10000) == Int(rhs.totalAllAppsWh * 10000)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)

                Text(displayTitle)
                    .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(MetricFormatter.formatEnergySharePercent(appWh: summary.totalEnergyWh, totalAllAppsWh: totalAllAppsWh))
                    .font(.system(size: 15.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? AppTheme.accent : .primary)
                    .fixedSize()
            }

            Capsule()
                .fill(.quaternary.opacity(0.6))
                .frame(height: 5)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(AppTheme.accent.gradient)
                        .scaleEffect(x: max(0.02, ratio), y: 1.0, anchor: .leading)
                }
                .clipShape(Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            isSelected ? AppTheme.accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isSelected ? AppTheme.accent.opacity(0.65) : Color.secondary.opacity(0.12), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture(perform: onSelect)
    }
}

struct AppInspectorView: View {
    @Bindable var vm: MonitorViewModel
    @State private var searchText: String = ""
    @State private var selectedMetric: AppDetailChartMetric = .power

    private var filteredSummaries: [AppPeriodSummary] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return vm.appSummaries
        }
        let q = searchText.lowercased()
        return vm.appSummaries.filter {
            $0.appName.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
        }
    }

    private var selectedSummary: AppPeriodSummary? {
        guard let id = vm.selectedAppBundleID else { return filteredSummaries.first }
        return filteredSummaries.first(where: { $0.bundleID == id }) ?? filteredSummaries.first
    }

    private func localizedAppTitle(_ summary: AppPeriodSummary) -> String {
        if summary.bundleID == AppClassification.systemRollupBundleID {
            return AppClassification.systemRollupName(in: vm.language)
        }
        return summary.appName
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                TextField(vm.tr("앱 검색", "Search apps"), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 160, maxWidth: 240)

                Spacer()
            }

            HStack(alignment: .top, spacing: 16) {
                appRankingList
                    .frame(minWidth: 265, idealWidth: 300, maxWidth: 340)

                appDetailPane
                    .frame(minWidth: 340, maxWidth: .infinity)
            }
        }
        .padding(18)
        .onAppear {
            if vm.onlyShowTrackedApps {
                vm.onlyShowTrackedApps = false
            }
        }
    }

    private var appRankingList: some View {
        let maxEnergy = max(filteredSummaries.map(\.totalEnergyWh).max() ?? 0.0001, 0.0001)
        let totalWh = vm.appInspectorTotalEnergyWh

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(vm.tr("소모 순위", "Top Apps"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(vm.tr("비중", "Share"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)

            if filteredSummaries.isEmpty {
                VStack(spacing: 8) {
                    Text(vm.tr("수집된 앱 데이터가 없습니다.", "No app energy data recorded yet."))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(filteredSummaries) { summary in
                            AppRankingRowView(
                                summary: summary,
                                displayTitle: localizedAppTitle(summary),
                                icon: vm.appIcon(bundleID: summary.bundleID, bundlePath: summary.bundlePath),
                                isSelected: selectedSummary?.bundleID == summary.bundleID,
                                ratio: min(1.0, summary.totalEnergyWh / maxEnergy),
                                totalAllAppsWh: totalWh,
                                onSelect: {
                                    vm.selectedAppBundleID = summary.bundleID
                                }
                            )
                            .equatable()
                        }
                    }
                    .padding(2)
                }
            }
        }
    }

    @ViewBuilder
    private var appDetailPane: some View {
        if let app = selectedSummary {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(nsImage: vm.appIcon(bundleID: app.bundleID, bundlePath: app.bundlePath))
                            .resizable()
                            .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(localizedAppTitle(app))
                                .font(.system(size: 20, weight: .bold))
                                .lineLimit(1)
                            Text(
                                vm.language == .english
                                    ? "\(MetricFormatter.formatDuration(seconds: app.activeDurationSeconds, language: .english)) active"
                                    : "\(MetricFormatter.formatDuration(seconds: app.activeDurationSeconds, language: .korean)) 활동"
                            )
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        detailMetricCard(
                            title: vm.tr("소모 비중", "Energy Share"),
                            primary: MetricFormatter.formatEnergySharePercent(appWh: app.totalEnergyWh, totalAllAppsWh: vm.appInspectorTotalEnergyWh),
                            secondary: String(format: vm.tr("평균 %.1f W", "Avg %.1f W"), app.avgPowerW),
                            tint: AppTheme.accent
                        )

                        detailMetricCard(
                            title: vm.tr("실제 배터리 감소", "Battery Used"),
                            primary: MetricFormatter.formatBatteryUsagePercent(wh: app.totalEnergyWh, fullBatteryWh: vm.fullBatteryWh),
                            secondary: String(format: vm.tr("최대 %.1f W", "Peak %.1f W"), app.peakPowerW),
                            tint: .primary
                        )

                        detailMetricCard(
                            title: vm.tr("CPU 점유율", "CPU Usage"),
                            primary: String(format: "%.1f%%", app.avgCPUPercent),
                            secondary: String(format: vm.tr("최대 %.0f%%", "Peak %.0f%%"), app.peakCPUPercent),
                            tint: AppTheme.blue
                        )

                        detailMetricCard(
                            title: vm.tr("메모리 사용량", "Memory"),
                            primary: MetricFormatter.formatBytes(app.avgMemoryBytes),
                            secondary: "\(vm.tr("최대", "Peak")) \(MetricFormatter.formatBytes(app.peakMemoryBytes))",
                            tint: AppTheme.memory
                        )
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(vm.tr("시간대별 추이", "Timeline"))
                                .font(.system(size: 15.5, weight: .bold))
                            Spacer()
                            Picker("", selection: $selectedMetric) {
                                ForEach(AppDetailChartMetric.allCases) { metric in
                                    Text(metric.title(in: vm.language)).tag(metric)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 260)
                        }

                        if vm.selectedAppSeries.count >= 2 {
                            AppDetailStaticChart(series: vm.selectedAppSeries, metric: selectedMetric, language: vm.language)
                                .equatable()
                                .frame(height: 195)
                                .padding(.trailing, 4)
                        } else {
                            Text(vm.tr("샘플이 2개 이상 쌓이면 추이 그래프가 표시됩니다.", "Timeline chart appears after at least 2 samples."))
                                .font(.system(size: 13.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 150)
                                .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(16)
                    .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))
                }
                .padding(.trailing, 2)
            }
        } else {
            VStack(spacing: 10) {
                Text(vm.tr("왼쪽 목록에서 앱을 선택하세요.", "Select an app from the list."))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func detailMetricCard(title: String, primary: String, secondary: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            Text(primary)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)

            Text(secondary)
                .font(.system(size: 12.5, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(.quaternary, lineWidth: 1))
    }
}
