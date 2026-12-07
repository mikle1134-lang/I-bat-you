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

/// Small rounded category label (e.g. `브라우저`, `기본 · 생산성`, `시스템`).
struct CategoryChip: View, Equatable {
    let text: String
    let tint: Color
    let isManual: Bool

    var body: some View {
        HStack(spacing: 2) {
            if isManual {
                Image(systemName: "pin.fill").font(.system(size: 7.5, weight: .bold))
            }
            Text(text)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.13), in: Capsule())
        .fixedSize()
    }
}

/// Clean, uncluttered Equatable row view inside `LazyVStack` (120fps ProMotion scroll-safe, zero GeometryReader).
private struct AppRankingRowView: View, Equatable {
    let summary: AppPeriodSummary
    let displayTitle: String
    let categoryLabel: String
    let category: AppCategory
    let isManualCategory: Bool
    let detail: String
    let icon: NSImage
    let isSelected: Bool
    let ratio: Double
    let totalAllAppsWh: Double
    let language: AppLanguage
    let onSelect: () -> Void
    let onSetCategory: (AppCategory?) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.summary == rhs.summary
            && lhs.displayTitle == rhs.displayTitle
            && lhs.categoryLabel == rhs.categoryLabel
            && lhs.isManualCategory == rhs.isManualCategory
            && lhs.detail == rhs.detail
            && lhs.isSelected == rhs.isSelected
            && Int(lhs.ratio * 1000) == Int(rhs.ratio * 1000)
            && Int(lhs.totalAllAppsWh * 10000) == Int(rhs.totalAllAppsWh * 10000)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 10) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Long process names (e.g. `BackgroundShortcutRunner`) wrap instead of truncating.
                        Text(displayTitle)
                            .font(.system(size: 14.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .layoutPriority(1)
                        CategoryChip(text: categoryLabel, tint: AppTheme.categoryTint(category), isManual: isManualCategory)
                    }
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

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
        .contextMenu {
            Menu(language == .english ? "Change Category" : "분류 변경") {
                ForEach(AppCategory.allCases) { c in
                    Button(c.title(in: language)) { onSetCategory(c) }
                }
            }
            if isManualCategory {
                Button(language == .english ? "Use Automatic Category" : "자동 분류로 되돌리기") { onSetCategory(nil) }
            }
        }
    }
}

/// Standalone high-brightness energy notice. Shown only on battery when the
/// built-in display is at ≥ 75%; otherwise the view is omitted (no empty bar).
struct BrightnessEnergyNotice: View {
    let brightness: Double
    let language: AppLanguage

    private var en: Bool { language == .english }

    var body: some View {
        let pct = Int((brightness * 100).rounded())
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.orange)
            Text(
                en
                    ? "Brightness \(pct)% · High energy use"
                    : "화면 밝기 \(pct)% · 에너지 소모 높음"
            )
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.24), lineWidth: 0.8)
        )
        .help(en
              ? "On battery, a built-in display at 75% or brighter typically draws several watts on its own. Lowering brightness saves energy."
              : "배터리 사용 중일 때 내장 화면 밝기가 75% 이상이면 화면만으로도 몇 W를 씁니다. 밝기를 낮추면 배터리가 오래갑니다.")
    }
}

struct AppInspectorView: View {
    @Bindable var vm: MonitorViewModel
    @State private var searchText: String = ""
    @State private var selectedMetric: AppDetailChartMetric = .power
    @State private var showTinyRows: Bool = false

    private var filteredSummaries: [AppPeriodSummary] {
        guard !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return vm.appSummaries
        }
        let q = searchText.lowercased()
        return vm.appSummaries.filter {
            $0.appName.lowercased().contains(q)
                || $0.bundleID.lowercased().contains(q)
                || vm.categoryInfo(for: $0).label(in: vm.language).lowercased().contains(q)
        }
    }

    /// Rows under 0.1 % share (and the pre-v1.3 legacy row) sit behind "더 보기" to keep the list short.
    private func isTiny(_ s: AppPeriodSummary, totalWh: Double) -> Bool {
        if s.isTracked { return false }
        if s.bundleID == ProcessBucketDelta.legacyBundleID { return true }
        guard totalWh > 0 else { return false }
        return s.totalEnergyWh / totalWh < 0.001
    }

    private var selectedSummary: AppPeriodSummary? {
        guard let id = vm.selectedAppBundleID else { return filteredSummaries.first }
        return filteredSummaries.first(where: { $0.bundleID == id }) ?? filteredSummaries.first
    }

    private func localizedAppTitle(_ summary: AppPeriodSummary) -> String {
        vm.displayName(for: summary)
    }

    private var showBrightnessItem: Bool {
        BrightnessEnergyRule.isSignificant(
            brightness: vm.displayBrightness,
            onBattery: !(vm.currentBattery?.isPluggedIn ?? true)
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showBrightnessItem, let brightness = vm.displayBrightness {
                BrightnessEnergyNotice(brightness: brightness, language: vm.language)
            }

            HStack(spacing: 10) {
                TextField(vm.tr("앱·프로세스·분류 검색", "Search apps, processes, categories"), text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 160, maxWidth: 260)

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

    private func row(_ summary: AppPeriodSummary, maxEnergy: Double, totalWh: Double) -> some View {
        let info = vm.categoryInfo(for: summary)
        return AppRankingRowView(
            summary: summary,
            displayTitle: localizedAppTitle(summary),
            categoryLabel: info.label(in: vm.language),
            category: info.category,
            isManualCategory: info.isUserOverride,
            detail: vm.processDescription(for: summary),
            icon: vm.appIcon(bundleID: summary.bundleID, bundlePath: summary.bundlePath, appName: summary.appName),
            isSelected: selectedSummary?.bundleID == summary.bundleID,
            ratio: min(1.0, summary.totalEnergyWh / maxEnergy),
            totalAllAppsWh: totalWh,
            language: vm.language,
            onSelect: {
                vm.selectedAppBundleID = summary.bundleID
            },
            onSetCategory: { c in
                vm.setCategoryOverride(c, for: summary.bundleID)
            }
        )
        .equatable()
    }

    private var appRankingList: some View {
        let all = filteredSummaries
        let maxEnergy = max(all.map(\.totalEnergyWh).max() ?? 0.0001, 0.0001)
        let totalWh = vm.appInspectorTotalEnergyWh
        let searching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visible = searching ? all : all.filter { !isTiny($0, totalWh: totalWh) }
        let hiddenCount = all.count - visible.count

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

            if all.isEmpty {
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
                        ForEach(visible) { summary in
                            row(summary, maxEnergy: maxEnergy, totalWh: totalWh)
                        }
                        if hiddenCount > 0 {
                            Button {
                                showTinyRows.toggle()
                            } label: {
                                Label(
                                    showTinyRows
                                        ? vm.tr("작은 항목 접기", "Hide tiny items")
                                        : (vm.language == .english ? "Show \(hiddenCount) tiny items (< 0.1%)" : "0.1% 미만 작은 항목 \(hiddenCount)개 더 보기"),
                                    systemImage: showTinyRows ? "chevron.up" : "chevron.down"
                                )
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)

                            if showTinyRows {
                                ForEach(all.filter { isTiny($0, totalWh: totalWh) }) { summary in
                                    row(summary, maxEnergy: maxEnergy, totalWh: totalWh)
                                }
                            }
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
                        Image(nsImage: vm.appIcon(bundleID: app.bundleID, bundlePath: app.bundlePath, appName: app.appName))
                            .resizable()
                            .frame(width: 40, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(localizedAppTitle(app))
                                .font(.system(size: 20, weight: .bold))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 6) {
                                let info = vm.categoryInfo(for: app)
                                CategoryChip(text: info.label(in: vm.language), tint: AppTheme.categoryTint(info.category), isManual: info.isUserOverride)
                                Text(
                                    vm.language == .english
                                        ? "\(MetricFormatter.formatDuration(seconds: app.activeDurationSeconds, language: .english)) active"
                                        : "\(MetricFormatter.formatDuration(seconds: app.activeDurationSeconds, language: .korean)) 활동"
                                )
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                            }
                            Text(vm.processDescription(for: app))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let path = app.bundlePath, app.bundleID.hasPrefix("process.") || !path.hasSuffix(".app") {
                                Text(path)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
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
                            title: vm.tr("배터리 잔량 감소", "Battery Drain"),
                            primary: Self.formatBatteryDrainPoints(wh: app.totalEnergyWh, fullBatteryWh: vm.fullBatteryWh),
                            secondary: String(format: vm.tr("최대 %.1f W", "Peak %.1f W"), app.peakPowerW),
                            tint: .primary
                        )
                        .help(
                            vm.tr(
                                "완충(100%) 배터리 잔량 기준으로 감소한 수치입니다. (예: -1.4%p = 50.0% → 48.6%)",
                                "Battery percentage points drained from a full 100% charge (e.g. -1.4%p = 50.0% → 48.6%)."
                            )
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
                                .fixedSize()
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

    private static func formatBatteryDrainPoints(wh: Double, fullBatteryWh: Double) -> String {
        let raw = MetricFormatter.formatBatteryUsagePercent(wh: wh, fullBatteryWh: fullBatteryWh)
        if raw == "0%" { return "0%p" }
        if raw.hasPrefix("<") { return raw + "p" }
        return "-" + raw + "p"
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
