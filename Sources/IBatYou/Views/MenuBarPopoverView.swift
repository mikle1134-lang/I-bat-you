import AppKit
import Charts
import IBatYouCore
import SwiftUI

/// Minimalist Liquid Glass menu bar popover:
/// - No app icon, app name, or redundant battery % header.
/// - Large, clean typography with zero micro-subtitles.
/// - Cool Sapphire Blue & Teal palette.
struct MenuBarPopoverView: View {
    @Bindable var vm: MonitorViewModel
    var isPreview: Bool = false
    var onOpenDashboard: (() -> Void)?
    var onMeasuredHeight: ((CGFloat) -> Void)?
    @Environment(\.colorScheme) private var colorScheme

    static let cardWidth: CGFloat = 356
    static let cornerRadius: CGFloat = 24
    private let tileRadius: CGFloat = 14

    var body: some View {
        // When closed in the menu bar, read ZERO @Observable properties so background ticks cost 0% UI CPU.
        if vm.isPopoverVisible || isPreview {
            activePopoverContent
        } else {
            Color.clear
                .frame(width: Self.cardWidth, height: 420)
        }
    }

    private var activePopoverContent: some View {
        ZStack {
            LinearGradient(
                colors: colorScheme == .dark
                    ? [
                        Color.white.opacity(0.09),
                        Color.white.opacity(0.03),
                        AppTheme.accent.opacity(0.04)
                    ]
                    : [
                        Color.white.opacity(0.62),
                        Color.white.opacity(0.34),
                        Color.white.opacity(0.44)
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            VStack(alignment: .leading, spacing: 14) {
                if vm.showHighBrightnessNotice, let brightness = vm.displayBrightness {
                    BrightnessEnergyNotice(brightness: brightness, language: vm.language)
                }

                metricsRow

                powerSparklineCard

                if let exp = vm.activeExperimentSummary {
                    activeExperimentBanner(exp)
                }

                topAppsSection

                footerButtons
            }
            .padding(16)
            .environment(\.locale, vm.language.locale)
        }
        .frame(width: Self.cardWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { onMeasuredHeight?(geo.size.height) }
                    .onChange(of: geo.size.height) { _, newHeight in
                        onMeasuredHeight?(newHeight)
                    }
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [.white.opacity(0.36), .white.opacity(0.08), .white.opacity(0.18)]
                            : [.white.opacity(0.92), .white.opacity(0.42), .black.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        )
    }

    private var glassFillColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.56)
    }

    private var glassBorderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.06)
    }

    // MARK: - 1. Fixed 3-Tile Header (Power · Battery Temp · Battery % / Charging W)

    private var metricsRow: some View {
        let bat = vm.currentBattery

        return HStack(spacing: 8) {
            metricTile(
                title: vm.tr("소비 전력", "Power"),
                value: bat.map { String(format: "%.1f W", $0.systemPowerW) } ?? "--",
                tint: AppTheme.accent
            )

            metricTile(
                title: vm.tr("배터리 온도", "Battery Temp"),
                value: bat.map { String(format: "%.1f °C", $0.temperatureC) } ?? "--",
                tint: AppTheme.thermalColor(bat?.temperatureC ?? 30)
            )

            batteryMetricTile(bat: bat)
        }
    }

    private func batteryMetricTile(bat: BatterySnapshot?) -> some View {
        let percent = bat?.chargePercent ?? 0
        let isCharging = (bat?.isCharging == true) || (bat?.isPluggedIn == true) || ((bat?.adapterPowerW ?? 0) > 0.5)
        let adapterW = bat?.adapterPowerW ?? 0
        let tint: Color = {
            if isCharging { return AppTheme.green }
            return (percent <= 20) ? Color(red: 0.90, green: 0.22, blue: 0.18) : AppTheme.green
        }()

        return VStack(alignment: .leading, spacing: 5) {
            if isCharging {
                HStack(spacing: 3) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11, weight: .bold))
                    if adapterW > 0.5 {
                        Text(vm.tr(String(format: "충전 +%.0fW", adapterW), String(format: "+%.0fW", adapterW)))
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                    } else {
                        Text(vm.tr("충전 중", "Charging"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
                .foregroundStyle(AppTheme.green)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            } else {
                Text(vm.tr("배터리", "Battery"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Text(bat.map { "\($0.chargePercent)%" } ?? "--")
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.24), value: percent)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(
                    isCharging ? AppTheme.green.opacity(colorScheme == .dark ? 0.35 : 0.28) : glassBorderColor,
                    lineWidth: 0.8
                )
        )
    }

    private func metricTile(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(value)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint == .secondary ? .primary : tint)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.24), value: value)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(glassBorderColor, lineWidth: 0.8)
        )
    }

    // MARK: - 2. Single Clean Power Sparkline (15m, bucket-averaged for visual clarity)

    private struct SparklinePoint: Identifiable {
        let id: Int
        let timestamp: Date
        let watts: Double
    }

    /// Groups raw samples into fixed 30-second clock-aligned buckets so past points never wiggle
    /// when new 2s samples arrive, keeping the 15-minute sparkline calm and readable.
    private func smoothedSparklinePoints(from samples: [BatterySnapshot], bucketSeconds: Double = 30.0) -> [SparklinePoint] {
        guard samples.count >= 2 else { return [] }
        var buckets: [(key: Int, sumW: Double, count: Int, lastDate: Date)] = []
        buckets.reserveCapacity(32)
        for s in samples {
            let key = Int(floor(s.timestamp.timeIntervalSince1970 / bucketSeconds))
            if let lastIdx = buckets.indices.last, buckets[lastIdx].key == key {
                buckets[lastIdx].sumW += s.systemPowerW
                buckets[lastIdx].count += 1
                buckets[lastIdx].lastDate = s.timestamp
            } else {
                buckets.append((key: key, sumW: s.systemPowerW, count: 1, lastDate: s.timestamp))
            }
        }
        return buckets.map { b in
            SparklinePoint(
                id: b.key,
                timestamp: Date(timeIntervalSince1970: Double(b.key) * bucketSeconds + bucketSeconds * 0.5),
                watts: b.sumW / Double(b.count)
            )
        }
    }

    private var powerSparklineCard: some View {
        let points = smoothedSparklinePoints(from: vm.recentBatterySamples)
        let peakW = points.map(\.watts).max() ?? 0
        // Stable stepped Y-axis ceiling: stays locked at 0...30W for normal use (never jumps 20W <-> 40W).
        let yMax: Double = peakW <= 28 ? 30 : (peakW <= 56 ? 60 : ceil(peakW / 20.0) * 20.0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(vm.tr("최근 전력 추이", "Recent Power"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(vm.tr("최근 15분", "15m"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }

            if points.count >= 2 {
                Chart {
                    ForEach(points) { item in
                        AreaMark(
                            x: .value("시간", item.timestamp),
                            y: .value("W", item.watts)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [AppTheme.accent.opacity(0.22), AppTheme.accent.opacity(0.01)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.linear)

                        LineMark(
                            x: .value("시간", item.timestamp),
                            y: .value("W", item.watts)
                        )
                        .foregroundStyle(AppTheme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .butt, lineJoin: .miter))
                        .interpolationMethod(.linear)
                    }
                }
                .chartYScale(domain: 0...yMax)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(.secondary.opacity(0.18))
                        AxisValueLabel {
                            if let d = value.as(Date.self) {
                                Text(d.formatted(Date.FormatStyle(locale: vm.language.locale).hour().minute()))
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, yMax / 2, yMax]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(.secondary.opacity(0.20))
                        AxisValueLabel {
                            if let v = value.as(Double.self) {
                                Text(String(format: "%.0fW", v))
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .frame(height: 102)
            } else {
                Text(vm.tr("데이터 수집 중...", "Collecting data..."))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 102, maxHeight: 102)
            }
        }
        .padding(12)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(glassBorderColor, lineWidth: 0.8)
        )
    }

    // MARK: - 2.5 Active A/B Measurement Banner

    private func activeExperimentBanner(
        _ exp: (slot: String, bundleID: String, appName: String, bundlePath: String?, activeDurationSeconds: Double?, targetDurationSeconds: Double?, livePowerW: Double?, isPaused: Bool)
    ) -> some View {
        let activeSec = exp.activeDurationSeconds ?? 0
        let activeText = activeSec > 0
            ? MetricFormatter.formatDuration(seconds: activeSec, language: vm.language)
            : nil

        let statusLine: String = {
            if exp.isPaused {
                if let activeText {
                    return vm.tr("\(exp.slot) 일시중지됨 · \(activeText) (측정 제외 중)", "\(exp.slot) Paused · \(activeText) (Excluded)")
                }
                return vm.tr("\(exp.slot) 일시중지됨 · 이 구간은 측정 제외", "\(exp.slot) Paused · Excluded from test")
            }
            if exp.slot == "B", let target = exp.targetDurationSeconds, target > 0 {
                let remaining = max(0, target - activeSec)
                if remaining <= 0 {
                    let doneDur = activeText ?? MetricFormatter.formatDuration(seconds: target, language: vm.language)
                    return vm.tr("B 측정 완료 · \(doneDur)", "B Complete · \(doneDur)")
                }
                let remText = MetricFormatter.formatDuration(seconds: remaining, language: vm.language)
                if let activeText {
                    return vm.tr("B 측정 중 · \(activeText) (남은 \(remText))", "B · \(activeText) (\(remText) left)")
                }
                return vm.tr("B 측정 중 · 남은 \(remText)", "Recording B · \(remText) left")
            }
            if let activeText {
                return vm.tr("\(exp.slot) 측정 중 · \(activeText)", "Recording \(exp.slot) · \(activeText)")
            }
            return vm.tr("\(exp.slot) 측정 중", "Recording \(exp.slot)")
        }()

        let isBComplete = !exp.isPaused
            && (exp.slot == "B")
            && (exp.targetDurationSeconds ?? 0) > 0
            && (exp.targetDurationSeconds ?? 0) <= activeSec
        let slotColor: Color = exp.isPaused
            ? Color.secondary
            : (isBComplete ? AppTheme.green : ((exp.slot == "A") ? AppTheme.accent : Color.teal))
        let resumeColor: Color = (exp.slot == "A") ? AppTheme.accent : Color.teal

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                if exp.isPaused {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(slotColor)
                } else {
                    Circle()
                        .fill(slotColor)
                        .frame(width: 6, height: 6)
                }
                Text(statusLine)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(slotColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                if !exp.isPaused, let w = exp.livePowerW {
                    Text(String(format: "%.1f W", w))
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(slotColor)
                        .fixedSize()
                }
            }

            HStack(spacing: 8) {
                Image(nsImage: vm.appIcon(bundleID: exp.bundleID, bundlePath: exp.bundlePath))
                    .resizable()
                    .frame(width: 22, height: 22)
                    .opacity(exp.isPaused ? 0.65 : 1.0)

                Text(exp.appName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(exp.isPaused ? .secondary : .primary)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Button {
                    vm.togglePauseExperimentSession()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: exp.isPaused ? "play.fill" : "pause.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(exp.isPaused ? vm.tr("재개", "Resume") : vm.tr("일시중지", "Pause"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(exp.isPaused ? .white : slotColor)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .fixedSize()
                    .background(
                        exp.isPaused
                            ? resumeColor
                            : slotColor.opacity(colorScheme == .dark ? 0.22 : 0.14),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                exp.isPaused ? Color.clear : slotColor.opacity(colorScheme == .dark ? 0.35 : 0.28),
                                lineWidth: 0.7
                            )
                    )
                }
                .buttonStyle(.plain)
                .help(exp.isPaused ? vm.tr("측정 재개", "Resume Session") : vm.tr("측정 일시중지", "Pause Session"))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            slotColor.opacity(colorScheme == .dark ? 0.14 : 0.09),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(slotColor.opacity(colorScheme == .dark ? 0.34 : 0.26), lineWidth: 0.8)
        )
    }

    // MARK: - 3. Single-Line Top Energy Apps (Top 3)

    private var topAppsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(vm.tr("배터리 많이 쓰는 앱", "Top Energy Apps"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            if vm.liveTopApps.isEmpty {
                Text(vm.tr("실행 중인 주요 앱을 측정하고 있습니다", "Measuring active applications..."))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 6) {
                    ForEach(vm.liveTopApps.prefix(3)) { app in
                        HStack(spacing: 10) {
                            Image(nsImage: vm.appIcon(bundleID: app.bundleID, bundlePath: app.bundlePath))
                                .resizable()
                                .frame(width: 24, height: 24)

                            Text(app.appName)
                                .font(.system(size: 14, weight: .medium))
                                .lineLimit(1)

                            Spacer(minLength: 8)

                            Text(String(format: "%.1f W", app.estimatedPowerW))
                                .font(.system(size: 14, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(app.estimatedPowerW >= 3.0 ? AppTheme.accent : .secondary)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(glassFillColor, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(glassBorderColor, lineWidth: 0.7)
                        )
                    }
                }
            }
        }
    }

    // MARK: - 4. Clean Action Footer

    private var footerButtons: some View {
        HStack(spacing: 8) {
            Button {
                onOpenDashboard?()
            } label: {
                Text(vm.tr("대시보드 열기", "Open Dashboard"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(AppTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(glassFillColor, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(glassBorderColor, lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .help(vm.tr("종료", "Quit"))
        }
    }
}
