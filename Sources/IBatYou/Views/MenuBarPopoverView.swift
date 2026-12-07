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

                if !vm.menuBarStyle.showsBatteryPercentInMenuBar {
                    batterySummaryCard
                }

                metricsRow

                powerSparklineCard

                topAppsSection

                footerButtons
            }
            .padding(16)
            .environment(\.locale, vm.language.locale)
        }
        .frame(width: Self.cardWidth)
        .fixedSize(horizontal: false, vertical: true)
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

    // MARK: - 0. Battery Percentage Card (shown when menu bar hides %)

    private var batterySummaryCard: some View {
        let bat = vm.currentBattery
        let percent = bat?.chargePercent ?? 0
        let isCharging = bat?.isCharging == true
        let isPluggedIn = bat?.isPluggedIn == true
        let tint: Color = isCharging
            ? AppTheme.green
            : (percent <= 20 ? Color(red: 0.90, green: 0.22, blue: 0.18) : AppTheme.green)
        let statusText: String = {
            if isCharging {
                return vm.tr("충전 중", "Charging")
            } else if isPluggedIn {
                return percent >= 99 ? vm.tr("완충됨", "Fully Charged") : vm.tr("전원 연결됨", "On Power")
            } else {
                return vm.tr("배터리 사용 중", "On Battery")
            }
        }()

        return HStack(spacing: 10) {
            Image(systemName: vm.menuBarIconName)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(vm.tr("배터리", "Battery"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(statusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Text(bat.map { "\($0.chargePercent)%" } ?? "--")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .animation(.snappy(duration: 0.24), value: percent)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(glassBorderColor, lineWidth: 0.8)
        )
    }

    // MARK: - 1. Dynamic Discharging (2 Tiles) <-> Charging (3 Tiles) with Smooth Spring Transition

    private var metricsRow: some View {
        let bat = vm.currentBattery
        let showCharging = (bat?.isCharging == true) || ((bat?.adapterPowerW ?? 0) > 0.5)

        return HStack(spacing: 8) {
            if showCharging {
                metricTile(
                    title: vm.tr("충전 전력", "Charging"),
                    value: bat.map { String(format: "%.1f W", $0.adapterPowerW) } ?? "--",
                    tint: AppTheme.green
                )
                .transition(
                    .asymmetric(
                        insertion: .scale(scale: 0.86, anchor: .leading).combined(with: .opacity),
                        removal: .scale(scale: 0.86, anchor: .leading).combined(with: .opacity)
                    )
                )
            }

            metricTile(
                title: vm.tr("소비 전력", "Power"),
                value: bat.map { String(format: "%.1f W", $0.systemPowerW) } ?? "--",
                tint: AppTheme.accent
            )

            metricTile(
                title: vm.tr("온도", "Temp"),
                value: bat.map { String(format: "%.1f °C", $0.temperatureC) } ?? "--",
                tint: AppTheme.thermalColor(bat?.temperatureC ?? 30)
            )
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: showCharging)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(glassBorderColor, lineWidth: 0.8)
        )
    }

    // MARK: - 2. Single Clean Power Sparkline (15m)

    private var powerSparklineCard: some View {
        let samples = vm.recentBatterySamples

        return VStack(alignment: .leading, spacing: 8) {
            Text(vm.tr("최근 전력 추이", "Recent Power"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)

            if samples.count >= 2 {
                Chart {
                    ForEach(samples) { item in
                        AreaMark(
                            x: .value("시간", item.timestamp),
                            y: .value("W", item.systemPowerW)
                        )
                        .foregroundStyle(
                            LinearGradient(
                                colors: [AppTheme.accent.opacity(0.26), AppTheme.accent.opacity(0.02)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .interpolationMethod(.linear)

                        LineMark(
                            x: .value("시간", item.timestamp),
                            y: .value("W", item.systemPowerW)
                        )
                        .foregroundStyle(AppTheme.accent)
                        .lineStyle(StrokeStyle(lineWidth: 2.0))
                        .interpolationMethod(.linear)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(.secondary.opacity(0.20))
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
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                            .foregroundStyle(.secondary.opacity(0.25))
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
                    .frame(maxWidth: .infinity, minHeight: 68)
            }
        }
        .padding(12)
        .background(glassFillColor, in: RoundedRectangle(cornerRadius: tileRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: tileRadius, style: .continuous)
                .strokeBorder(glassBorderColor, lineWidth: 0.8)
        )
    }

    // MARK: - 3. Single-Line Top Energy Apps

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
                    ForEach(vm.liveTopApps.prefix(4)) { app in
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
