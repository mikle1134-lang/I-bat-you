import AppKit
import Charts
import IBatYouCore
import SwiftUI

private enum ComparisonChartMetric: String, CaseIterable, Identifiable {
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

/// Static, Equatable-isolated overlay chart (Orange for App A vs Blue for App B).
private struct ComparisonOverlayStaticChart: View, Equatable {
    let points: [NormalizedComparisonPoint]
    let metric: ComparisonChartMetric
    let nameA: String
    let nameB: String
    let language: AppLanguage

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.language == rhs.language
            && lhs.metric == rhs.metric
            && lhs.nameA == rhs.nameA
            && lhs.nameB == rhs.nameB
            && lhs.points == rhs.points
    }

    @State private var hoveredPct: Double?
    @State private var hoverX: CGFloat = 0

    var body: some View {
        Chart {
            ForEach(points) { pt in
                let label = pt.side == "A" ? "A · \(nameA)" : "B · \(nameB)"
                let yVal = metricValue(for: pt)

                LineMark(
                    x: .value("Progress", pt.progressPercent),
                    y: .value(metric.rawValue, yVal),
                    series: .value("Side", pt.side)
                )
                .foregroundStyle(by: .value("App", label))
                .lineStyle(StrokeStyle(lineWidth: 2.2))
                .interpolationMethod(.linear)

                AreaMark(
                    x: .value("Progress", pt.progressPercent),
                    y: .value(metric.rawValue, yVal),
                    series: .value("AreaSide", pt.side),
                    stacking: .unstacked
                )
                .foregroundStyle(by: .value("App", label))
                .opacity(0.13)
                .interpolationMethod(.linear)
            }
        }
        .chartForegroundStyleScale([
            "A · \(nameA)": AppTheme.accent,
            "B · \(nameB)": AppTheme.blue
        ])
        .chartLegend(position: .top, alignment: .trailing)
        .chartXScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: [0, 25, 50, 75, 100]) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let pct = val.as(Double.self) {
                        Text("\(Int(pct))%")
                            .font(.system(size: 11.5, weight: .medium, design: .rounded))
                            .monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let v = val.as(Double.self) {
                        switch metric {
                        case .power:
                            Text(String(format: "%.0fW", v))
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
        .chartOverlay { proxy in
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let loc):
                                guard let plotFrame = proxy.plotFrame else { return }
                                let frame = geo[plotFrame]
                                let relX = loc.x - frame.minX
                                guard relX >= 0, relX <= frame.width,
                                      let pct: Double = proxy.value(atX: relX) else {
                                    hoveredPct = nil
                                    return
                                }
                                hoverX = loc.x
                                hoveredPct = min(100.0, max(0.0, pct))
                            case .ended:
                                hoveredPct = nil
                            }
                        }

                    if let pct = hoveredPct, let plotFrame = proxy.plotFrame {
                        let frame = geo[plotFrame]
                        let nearA = nearestPoint(side: "A", to: pct)
                        let nearB = nearestPoint(side: "B", to: pct)

                        Path { p in
                            p.move(to: CGPoint(x: hoverX, y: frame.minY))
                            p.addLine(to: CGPoint(x: hoverX, y: frame.maxY))
                        }
                        .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .allowsHitTesting(false)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(String(format: language == .english ? "Progress %.0f%%" : "진행 구간 %.0f%%", pct))
                                .font(.system(size: 12.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)

                            if let nearA {
                                Text("\(nameA)  \(formattedValue(for: nearA))")
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(AppTheme.accent)
                            }
                            if let nearB {
                                Text("\(nameB)  \(formattedValue(for: nearB))")
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(AppTheme.blue)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .fixedSize()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                        .offset(x: min(max(frame.minX + 4, hoverX - 75), frame.maxX - 175), y: frame.minY + 6)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    private func metricValue(for pt: NormalizedComparisonPoint) -> Double {
        switch metric {
        case .power: return pt.powerW
        case .cpu: return pt.cpuPercent
        case .memory: return pt.memoryMB
        }
    }

    private func formattedValue(for pt: NormalizedComparisonPoint) -> String {
        switch metric {
        case .power:
            return String(format: "%.1f W", pt.powerW)
        case .cpu:
            return String(format: "%.1f%%", pt.cpuPercent)
        case .memory:
            return pt.memoryMB >= 1024
                ? String(format: "%.2f GB", pt.memoryMB / 1024.0)
                : String(format: "%.0f MB", pt.memoryMB)
        }
    }

    private func nearestPoint(side: String, to pct: Double) -> NormalizedComparisonPoint? {
        var best: NormalizedComparisonPoint?
        var bestDist = Double.greatestFiniteMagnitude
        for pt in points where pt.side == side {
            let d = abs(pt.progressPercent - pct)
            if d < bestDist {
                bestDist = d
                best = pt
            }
        }
        return best
    }
}

struct AppComparisonView: View {
    @Bindable var vm: MonitorViewModel
    @State private var chartMetric: ComparisonChartMetric = .power
    @State private var showDatePopoverA: Bool = false
    @State private var showDatePopoverB: Bool = false

    private static let shortRangeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBar
                experimentSetupRow
                verdictBannerCard
                metricsComparisonCard
                overlayChartCard
            }
            .padding(18)
        }
        .onAppear {
            vm.refreshComparisonAnalytics()
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center) {
            Text(vm.tr("앱 A/B 비교", "App A/B Compare"))
                .font(.system(size: 20, weight: .bold))

            Spacer()

            Button {
                vm.swapComparisonApps()
            } label: {
                Label(vm.tr("A ↔ B 전환", "Swap A ↔ B"), systemImage: "arrow.left.arrow.right")
                    .font(.system(size: 13, weight: .medium))
                    .fixedSize()
            }
            .buttonStyle(.bordered)
        }
    }

    private var experimentSetupRow: some View {
        HStack(alignment: .top, spacing: 14) {
            slotCard(
                slot: "A",
                accent: AppTheme.accent,
                selectedBundleID: $vm.compareAppABundleID,
                preset: $vm.comparePresetA,
                customStart: $vm.compareStartA,
                customEnd: $vm.compareEndA,
                effectiveInterval: vm.compareDateIntervalA,
                metrics: vm.comparisonMetricsA,
                showDatePopover: $showDatePopoverA
            )

            slotCard(
                slot: "B",
                accent: AppTheme.blue,
                selectedBundleID: $vm.compareAppBBundleID,
                preset: $vm.comparePresetB,
                customStart: $vm.compareStartB,
                customEnd: $vm.compareEndB,
                effectiveInterval: vm.compareDateIntervalB,
                metrics: vm.comparisonMetricsB,
                showDatePopover: $showDatePopoverB
            )
        }
    }

    private func slotCard(
        slot: String,
        accent: Color,
        selectedBundleID: Binding<String>,
        preset: Binding<ComparisonPeriodPreset>,
        customStart: Binding<Date>,
        customEnd: Binding<Date>,
        effectiveInterval: DateInterval,
        metrics: AppComparisonMetrics?,
        showDatePopover: Binding<Bool>
    ) -> some View {
        let appInfo = vm.comparisonAppInfo(for: selectedBundleID.wrappedValue)
        let fallbackSelect = vm.tr("앱 선택", "Select App")
        let appName = metrics?.appName ?? appInfo?.displayName ?? (selectedBundleID.wrappedValue.isEmpty ? fallbackSelect : selectedBundleID.wrappedValue)
        let appPath = metrics?.bundlePath ?? appInfo?.bundlePath
        let isRecordingThis = (vm.activeExperimentSlot == slot)

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Text(slot)
                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 24, height: 24)
                    .background(accent, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                if !selectedBundleID.wrappedValue.isEmpty {
                    Image(nsImage: vm.appIcon(bundleID: selectedBundleID.wrappedValue, bundlePath: appPath))
                        .resizable()
                        .frame(width: 24, height: 24)
                }

                Menu {
                    if vm.comparisonCandidates.isEmpty {
                        Text(vm.tr("기록되거나 실행 중인 앱 없음", "No recorded or running apps"))
                    } else {
                        ForEach(vm.comparisonCandidates) { candidate in
                            Button {
                                selectedBundleID.wrappedValue = candidate.bundleID
                            } label: {
                                HStack {
                                    Text(candidate.displayName)
                                    if candidate.bundleID == selectedBundleID.wrappedValue {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        vm.pickComparisonAppFromFinder(forSlot: slot)
                    } label: {
                        Label(vm.tr("Finder에서 앱 선택...", "Choose App in Finder..."), systemImage: "folder")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(appName)
                            .font(.system(size: 15, weight: .bold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.42), in: RoundedRectangle(cornerRadius: 8))
                }
                .menuStyle(.borderlessButton)
                .frame(maxWidth: .infinity)

                Button {
                    vm.pickComparisonAppFromFinder(forSlot: slot)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.bordered)
                .help(vm.tr("Finder에서 응용프로그램 선택", "Choose application from Finder"))
            }

            HStack(spacing: 6) {
                Picker("", selection: preset) {
                    ForEach(ComparisonPeriodPreset.allCases) { p in
                        Text(p.title(in: vm.language)).tag(p)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 102)

                Button {
                    if preset.wrappedValue != .custom {
                        customStart.wrappedValue = effectiveInterval.start
                        customEnd.wrappedValue = effectiveInterval.end
                        preset.wrappedValue = .custom
                    }
                    showDatePopover.wrappedValue = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(accent)
                        Text("\(Self.shortRangeFormatter.string(from: effectiveInterval.start)) ~ \(Self.shortRangeFormatter.string(from: effectiveInterval.end))")
                            .font(.system(size: 12.5, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .popover(isPresented: showDatePopover, arrowEdge: .bottom) {
                    EasyDateRangePopoverView(
                        title: vm.language == .english ? "\(appName) Test Period" : "\(appName) 측정 구간",
                        startDate: customStart,
                        endDate: customEnd,
                        accent: accent,
                        language: vm.language
                    ) {
                        preset.wrappedValue = .custom
                        showDatePopover.wrappedValue = false
                        vm.refreshComparisonAnalytics()
                    }
                }
            }

            HStack(spacing: 6) {
                if isRecordingThis {
                    let isPausedThis = vm.isSlotPaused(slot)
                    if isPausedThis {
                        Button {
                            vm.resumeExperimentSession()
                        } label: {
                            Label(vm.tr("재개", "Resume"), systemImage: "play.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .fixedSize()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)
                    } else {
                        Button {
                            vm.pauseExperimentSession()
                        } label: {
                            Label(vm.tr("일시중지", "Pause"), systemImage: "pause.fill")
                                .font(.system(size: 12.5, weight: .medium))
                                .fixedSize()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        vm.stopExperimentSession(slot: slot)
                    } label: {
                        Label(vm.tr("종료", "Stop"), systemImage: "stop.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .fixedSize()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.critical)
                } else {
                    Button {
                        vm.startExperimentSession(slot: slot)
                    } label: {
                        Label(vm.tr("지금부터 측정", "Start Session"), systemImage: "record.circle")
                            .font(.system(size: 12.5, weight: .medium))
                            .fixedSize()
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)
                }

                Spacer(minLength: 4)

                if let m = metrics, m.sampleCount > 0 {
                    let dur = MetricFormatter.formatDuration(seconds: m.activeDurationSeconds, language: vm.language)
                    HStack(spacing: 5) {
                        Text(vm.language == .english ? "\(dur) active" : "\(dur) 사용")
                            .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        if isRecordingThis && vm.isSlotPaused(slot) {
                            Text(vm.tr("· 일시중지됨", "· Paused"))
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else if slot == "B", isRecordingThis,
                           let targetA = vm.comparisonMetricsA?.activeDurationSeconds, targetA > 0 {
                            let rem = max(0, targetA - m.activeDurationSeconds)
                            if rem <= 0 {
                                Text(vm.tr("· 완료", "· Done"))
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(AppTheme.green)
                                    .lineLimit(1)
                            } else {
                                let remText = MetricFormatter.formatDuration(seconds: rem, language: vm.language)
                                Text(vm.tr("· 남은 \(remText)", "· \(remText) left"))
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(accent)
                                    .lineLimit(1)
                            }
                        }
                    }
                } else if isRecordingThis && vm.isSlotPaused(slot) {
                    Text(vm.tr("일시중지됨", "Paused"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if slot == "B", isRecordingThis,
                          let targetA = vm.comparisonMetricsA?.activeDurationSeconds, targetA > 0 {
                    let remText = MetricFormatter.formatDuration(seconds: targetA, language: vm.language)
                    Text(vm.tr("남은 \(remText)", "\(remText) left"))
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(accent)
                        .lineLimit(1)
                } else {
                    Text(vm.tr("기록 없음", "No data"))
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isRecordingThis ? AppTheme.critical.opacity(0.6) : accent.opacity(0.28), lineWidth: 1.2)
        )
    }

    @ViewBuilder
    private var verdictBannerCard: some View {
        if let mA = vm.comparisonMetricsA, let mB = vm.comparisonMetricsB, mA.sampleCount > 0, mB.sampleCount > 0 {
            let fullWh = vm.fullBatteryWh
            let rateA = mA.batteryPercentPerActiveHour(fullBatteryWh: fullWh)
            let rateB = mB.batteryPercentPerActiveHour(fullBatteryWh: fullWh)
            let maxRate = max(rateA, rateB, 0.0001)
            let savingPct = abs(rateA - rateB) / maxRate * 100.0
            let isTie = savingPct < 2.0
            let bWins = rateB < rateA
            let winner = bWins ? mB : mA
            let loser = bWins ? mA : mB
            let winnerColor: Color = bWins ? AppTheme.blue : AppTheme.accent

            let lifeA = mA.estimatedBatteryLifeHours(fullBatteryWh: fullWh)
            let lifeB = mB.estimatedBatteryLifeHours(fullBatteryWh: fullWh)

            HStack(alignment: .center, spacing: 14) {
                Image(systemName: isTie ? "equal.circle.fill" : "checkmark.seal.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(isTie ? .secondary : winnerColor)

                VStack(alignment: .leading, spacing: 4) {
                    if isTie {
                        Text(
                            vm.language == .english
                                ? "\(mA.appName) and \(mB.appName) have nearly identical battery drain per hour"
                                : "\(mA.appName)와 \(mB.appName)의 시간당 배터리 소모율이 거의 같습니다"
                        )
                        .font(.system(size: 16, weight: .bold))
                    } else {
                        Text(
                            vm.language == .english
                                ? "\(winner.appName) uses \(String(format: "%.0f%%", savingPct)) less battery than \(loser.appName)"
                                : "\(winner.appName)가 \(loser.appName)보다 배터리를 \(String(format: "%.0f%%", savingPct)) 덜 소모합니다"
                        )
                        .font(.system(size: 16.5, weight: .bold))
                    }

                    Text(
                        vm.language == .english
                            ? String(format: "Est. battery life on 100%% charge · %@ %.1fh  vs  %@ %.1fh", mA.appName, lifeA, mB.appName, lifeB)
                            : String(format: "완충 기준 예상 사용 시간 · %@ %.1f시간  vs  %@ %.1f시간", mA.appName, lifeA, mB.appName, lifeB)
                    )
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(
                (isTie ? Color.secondary : winnerColor).opacity(0.08),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke((isTie ? Color.secondary : winnerColor).opacity(0.24), lineWidth: 1)
            )
        } else {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.system(size: 20))
                    .foregroundStyle(AppTheme.accent)
                Text(
                    vm.tr(
                        "A에서 [지금부터 측정]을 눌러 A만 쓰다가 [측정 종료] 후, B에서 [지금부터 측정]을 눌러 비교해보세요. 이미 쌓인 과거 날짜를 직접 지정해도 됩니다.",
                        "Click [Start Session] on A, use App A, then stop and click [Start Session] on B to compare. You can also pick any past recorded dates directly."
                    )
                )
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary, lineWidth: 1))
        }
    }

    private var metricsComparisonCard: some View {
        let mA = vm.comparisonMetricsA
        let mB = vm.comparisonMetricsB
        let fullWh = vm.fullBatteryWh

        let rateA = mA?.batteryPercentPerActiveHour(fullBatteryWh: fullWh) ?? 0
        let rateB = mB?.batteryPercentPerActiveHour(fullBatteryWh: fullWh) ?? 0

        let shareA = mA?.periodSharePercent ?? 0
        let shareB = mB?.periodSharePercent ?? 0

        let cpuA = mA?.avgCPUPercent ?? 0
        let cpuB = mB?.avgCPUPercent ?? 0

        let memA = mA?.avgMemoryBytes ?? 0
        let memB = mB?.avgMemoryBytes ?? 0

        let nameA = mA?.appName ?? vm.tr("앱 A", "App A")
        let nameB = mB?.appName ?? vm.tr("앱 B", "App B")

        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(vm.tr("항목별 비교", "Head-to-Head"))
                    .font(.system(size: 16, weight: .bold))

                Spacer()

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Circle().fill(AppTheme.accent).frame(width: 9, height: 9)
                        Text(nameA)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Circle().fill(AppTheme.blue).frame(width: 9, height: 9)
                        Text(nameB)
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                    }
                }
            }

            comparisonMetricRow(
                title: vm.tr("시간당 배터리 소모", "Battery Drain / Hour"),
                valA: rateA,
                valB: rateB,
                textA: String(format: vm.tr("%.1f%% / 시간", "%.1f%% / hr"), rateA),
                textB: String(format: vm.tr("%.1f%% / 시간", "%.1f%% / hr"), rateB),
                nameA: nameA,
                nameB: nameB
            )

            Divider().opacity(0.45)

            comparisonMetricRow(
                title: vm.tr("기간 내 에너지 비중", "Period Energy Share"),
                valA: shareA,
                valB: shareB,
                textA: String(format: "%.1f%%", shareA),
                textB: String(format: "%.1f%%", shareB),
                nameA: nameA,
                nameB: nameB
            )

            Divider().opacity(0.45)

            comparisonMetricRow(
                title: vm.tr("평균 CPU 점유율", "Average CPU"),
                valA: cpuA,
                valB: cpuB,
                textA: String(format: "%.1f%%", cpuA),
                textB: String(format: "%.1f%%", cpuB),
                nameA: nameA,
                nameB: nameB
            )

            Divider().opacity(0.45)

            comparisonMetricRow(
                title: vm.tr("평균 메모리 사용량", "Average Memory"),
                valA: Double(memA),
                valB: Double(memB),
                textA: MetricFormatter.formatBytes(memA),
                textB: MetricFormatter.formatBytes(memB),
                nameA: nameA,
                nameB: nameB
            )
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))
    }

    private func comparisonMetricRow(
        title: String,
        valA: Double,
        valB: Double,
        textA: String,
        textB: String,
        nameA: String,
        nameB: String
    ) -> some View {
        let maxVal = max(valA, valB, 0.0001)
        let ratioA = min(1.0, max(0.0, valA / maxVal))
        let ratioB = min(1.0, max(0.0, valB / maxVal))
        let diffPct = (valA > 0 || valB > 0) ? (abs(valA - valB) / maxVal * 100.0) : 0
        let bBetter = valB < valA

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if valA > 0 && valB > 0 && diffPct >= 2.0 {
                    let badgeText = vm.language == .english
                        ? String(format: "%@ -%.0f%%", bBetter ? nameB : nameA, diffPct)
                        : String(format: "%@ %.0f%% 절감", bBetter ? nameB : nameA, diffPct)
                    Text(badgeText)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(bBetter ? AppTheme.blue : AppTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background((bBetter ? AppTheme.blue : AppTheme.accent).opacity(0.12), in: Capsule())
                }
            }

            HStack(spacing: 16) {
                Text(textA)
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.accent)
                    .frame(width: 130, alignment: .leading)
                    .lineLimit(1)

                VStack(spacing: 7) {
                    proportionalBar(ratio: ratioA, tint: AppTheme.accent)
                    proportionalBar(ratio: ratioB, tint: AppTheme.blue)
                }
                .frame(maxWidth: .infinity)

                Text(textB)
                    .font(.system(size: 16.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.blue)
                    .frame(width: 130, alignment: .trailing)
                    .lineLimit(1)
            }
        }
    }

    private func proportionalBar(ratio: Double, tint: Color) -> some View {
        Capsule()
            .fill(.quaternary.opacity(0.45))
            .frame(height: 9)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(tint.gradient)
                    .scaleEffect(x: ratio > 0 ? max(0.02, ratio) : 0.0, y: 1.0, anchor: .leading)
            }
            .clipShape(Capsule())
    }

    private var overlayChartCard: some View {
        let nameA = vm.comparisonMetricsA?.appName ?? vm.tr("앱 A", "App A")
        let nameB = vm.comparisonMetricsB?.appName ?? vm.tr("앱 B", "App B")

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(vm.tr("사용 구간 추이 비교", "Session Progress Overlay"))
                    .font(.system(size: 16, weight: .bold))

                Spacer()

                Picker("", selection: $chartMetric) {
                    ForEach(ComparisonChartMetric.allCases) { m in
                        Text(m.title(in: vm.language)).tag(m)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 265)
            }

            if vm.comparisonOverlayPoints.count >= 4 {
                ComparisonOverlayStaticChart(
                    points: vm.comparisonOverlayPoints,
                    metric: chartMetric,
                    nameA: nameA,
                    nameB: nameB,
                    language: vm.language
                )
                .equatable()
                .frame(height: 195)
            } else {
                Text(vm.tr("구간 샘플이 쌓이면 두 앱의 추이 그래프가 표시됩니다.", "Overlay chart appears once session samples are recorded."))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 140)
                    .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))
    }
}
