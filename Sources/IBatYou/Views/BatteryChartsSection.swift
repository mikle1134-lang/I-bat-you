import Charts
import IBatYouCore
import SwiftUI

/// Equatable static power plot so mouse hover NEVER re-tessellates chart geometry,
/// and `.onContinuousHover` preserves 120fps vertical trackpad scrolling.
private struct PowerPlotView: View, Equatable {
    let samples: [BatterySnapshot]
    let showAdapter: Bool
    let topY: Double
    let language: AppLanguage

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.language == rhs.language
            && lhs.showAdapter == rhs.showAdapter
            && lhs.topY == rhs.topY
            && lhs.samples.count == rhs.samples.count
            && lhs.samples.first?.id == rhs.samples.first?.id
            && lhs.samples.last?.id == rhs.samples.last?.id
    }

    @State private var hoveredSample: BatterySnapshot?
    @State private var hoverX: CGFloat = 0

    var body: some View {
        Chart {
            ForEach(samples) { item in
                AreaMark(
                    x: .value("시간", item.timestamp),
                    y: .value("소비 전력 (W)", item.systemPowerW)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [AppTheme.accent.opacity(0.24), AppTheme.accent.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("시간", item.timestamp),
                    y: .value("소비 전력 (W)", item.systemPowerW),
                    series: .value("종류", "시스템 소비")
                )
                .foregroundStyle(AppTheme.accent)
                .lineStyle(StrokeStyle(lineWidth: 2.0))
                .interpolationMethod(.linear)

                if showAdapter {
                    LineMark(
                        x: .value("시간", item.timestamp),
                        y: .value("어댑터 입력 (W)", item.adapterPowerW),
                        series: .value("종류", "어댑터 입력")
                    )
                    .foregroundStyle(AppTheme.green.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [5, 3]))
                    .interpolationMethod(.linear)
                }
            }
        }
        .chartYScale(domain: 0...topY)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let w = value.as(Double.self) {
                        Text(String(format: "%.0fW", w))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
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
                                let origin = geo[plotFrame].origin
                                let relX = loc.x - origin.x
                                guard relX >= 0, relX <= geo[plotFrame].width,
                                      let date: Date = proxy.value(atX: relX),
                                      let match = Self.binarySearchNearest(in: samples, to: date) else {
                                    hoveredSample = nil
                                    return
                                }
                                hoverX = loc.x
                                if hoveredSample?.id != match.id {
                                    hoveredSample = match
                                }
                            case .ended:
                                hoveredSample = nil
                            }
                        }

                    if let hovered = hoveredSample, let plotFrame = proxy.plotFrame {
                        let frame = geo[plotFrame]
                        Path { p in
                            p.move(to: CGPoint(x: hoverX, y: frame.minY))
                            p.addLine(to: CGPoint(x: hoverX, y: frame.maxY))
                        }
                        .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .allowsHitTesting(false)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(hovered.timestamp.formatted(Date.FormatStyle(locale: language.locale).hour().minute().second()))
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(
                                language == .english
                                    ? String(format: "Draw  %.1f W", hovered.systemPowerW)
                                    : String(format: "소비  %.1f W", hovered.systemPowerW)
                            )
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(AppTheme.accent)
                            Text(
                                hovered.isPluggedIn
                                    ? String(format: language == .english ? "Charge  %.1f W" : "충전  %.1f W", hovered.adapterPowerW)
                                    : (language == .english ? "Charge  0.0 W" : "충전  0.0 W")
                            )
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(hovered.isPluggedIn ? AppTheme.green : .secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .fixedSize()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                        .offset(x: min(max(frame.minX + 4, hoverX - 58), frame.maxX - 134), y: frame.minY + 6)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    static func binarySearchNearest(in array: [BatterySnapshot], to target: Date) -> BatterySnapshot? {
        guard !array.isEmpty else { return nil }
        let ts = target.timeIntervalSince1970
        var low = 0
        var high = array.count - 1
        while low < high {
            let mid = (low + high) / 2
            if array[mid].timestamp.timeIntervalSince1970 < ts {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low > 0 {
            let prev = array[low - 1]
            let curr = array[low]
            return abs(prev.timestamp.timeIntervalSince1970 - ts) <= abs(curr.timestamp.timeIntervalSince1970 - ts) ? prev : curr
        }
        return array[low]
    }
}

private struct TemperaturePlotView: View, Equatable {
    let samples: [BatterySnapshot]
    let minY: Double
    let maxY: Double
    let language: AppLanguage

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.language == rhs.language
            && lhs.minY == rhs.minY
            && lhs.maxY == rhs.maxY
            && lhs.samples.count == rhs.samples.count
            && lhs.samples.first?.id == rhs.samples.first?.id
            && lhs.samples.last?.id == rhs.samples.last?.id
    }

    @State private var hoveredSample: BatterySnapshot?
    @State private var hoverX: CGFloat = 0

    var body: some View {
        Chart {
            ForEach(samples) { item in
                AreaMark(
                    x: .value("시간", item.timestamp),
                    yStart: .value("기준", minY),
                    yEnd: .value("온도 (°C)", item.temperatureC)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [.red.opacity(0.22), .orange.opacity(0.14), .cyan.opacity(0.03)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .interpolationMethod(.linear)

                LineMark(
                    x: .value("시간", item.timestamp),
                    y: .value("온도 (°C)", item.temperatureC)
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [.red, .orange, .cyan],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .lineStyle(StrokeStyle(lineWidth: 2.0))
                .interpolationMethod(.linear)
            }
        }
        .chartYScale(domain: minY...maxY)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let c = value.as(Double.self) {
                        Text(String(format: "%.0f°C", c))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .monospacedDigit()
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
                                let origin = geo[plotFrame].origin
                                let relX = loc.x - origin.x
                                guard relX >= 0, relX <= geo[plotFrame].width,
                                      let date: Date = proxy.value(atX: relX),
                                      let match = PowerPlotView.binarySearchNearest(in: samples, to: date) else {
                                    hoveredSample = nil
                                    return
                                }
                                hoverX = loc.x
                                if hoveredSample?.id != match.id {
                                    hoveredSample = match
                                }
                            case .ended:
                                hoveredSample = nil
                            }
                        }

                    if let hovered = hoveredSample, let plotFrame = proxy.plotFrame {
                        let frame = geo[plotFrame]
                        Path { p in
                            p.move(to: CGPoint(x: hoverX, y: frame.minY))
                            p.addLine(to: CGPoint(x: hoverX, y: frame.maxY))
                        }
                        .stroke(Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .allowsHitTesting(false)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(hovered.timestamp.formatted(Date.FormatStyle(locale: language.locale).hour().minute().second()))
                                .font(.system(size: 13, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Text(String(format: "%.1f °C", hovered.temperatureC))
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(AppTheme.thermalColor(hovered.temperatureC))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .fixedSize()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                        .offset(x: min(max(frame.minX + 4, hoverX - 48), frame.maxX - 112), y: frame.minY + 6)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
    }
}

struct BatteryChartsSection: View {
    let samples: [BatterySnapshot]
    var language: AppLanguage = .korean

    @State private var showBatteryFlowOverlay: Bool = true

    var body: some View {
        VStack(spacing: 16) {
            powerChartCard
            temperatureChartCard
        }
        .environment(\.locale, language.locale)
    }

    private var powerChartCard: some View {
        let maxSys = samples.map(\.systemPowerW).max() ?? 10.0
        let maxAdapter = showBatteryFlowOverlay ? (samples.map(\.adapterPowerW).max() ?? 0.0) : 0.0
        let topY = max(15.0, ceil(max(maxSys, maxAdapter) * 1.12))

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text(language == .english ? "Power Draw (W)" : "소비 전력 (W)")
                    .font(.system(size: 16, weight: .bold))

                Spacer()

                Toggle(isOn: $showBatteryFlowOverlay) {
                    Text(language == .english ? "Adapter Input" : "어댑터 입력")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.regular)
                .tint(AppTheme.green)
            }

            if samples.count >= 2 {
                PowerPlotView(samples: samples, showAdapter: showBatteryFlowOverlay, topY: topY, language: language)
                    .equatable()
                    .frame(height: 215)
            } else {
                emptyChartPlaceholder(message: language == .english ? "Collecting power data..." : "전력 데이터 수집 중...")
            }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.quaternary, lineWidth: 1)
        )
    }

    private var temperatureChartCard: some View {
        let temps = samples.map(\.temperatureC)
        let minT = temps.min() ?? 25.0
        let maxT = temps.max() ?? 35.0
        let minY = max(15.0, floor(minT - 2.0))
        let maxY = max(40.0, ceil(maxT + 2.0))

        return VStack(alignment: .leading, spacing: 12) {
            Text(language == .english ? "Battery Temp (°C)" : "배터리 온도 (°C)")
                .font(.system(size: 16, weight: .bold))

            if samples.count >= 2 {
                TemperaturePlotView(samples: samples, minY: minY, maxY: maxY, language: language)
                    .equatable()
                    .frame(height: 205)
            } else {
                emptyChartPlaceholder(message: language == .english ? "Collecting temperature data..." : "온도 데이터 수집 중...")
            }
        }
        .padding(18)
        .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(.quaternary, lineWidth: 1)
        )
    }

    private func emptyChartPlaceholder(message: String) -> some View {
        Text(message)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 150)
            .background(.quaternary.opacity(0.2), in: RoundedRectangle(cornerRadius: 10))
    }
}
