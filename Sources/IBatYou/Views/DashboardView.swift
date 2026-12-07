import AppKit
import IBatYouCore
import SwiftUI

private struct WindowDragRegion: NSViewRepresentable {
    private final class DraggableNSView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }

    func makeNSView(context: Context) -> NSView {
        DraggableNSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "개요 & 그래프"
    case apps = "앱 에너지 추적"
    case compare = "앱 A/B 비교"
    case healthAndSettings = "배터리 상세 & 설정"

    var id: String { rawValue }

    var sectionKey: String {
        switch self {
        case .overview: return "overview"
        case .apps: return "apps"
        case .compare: return "compare"
        case .healthAndSettings: return "settings"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "chart.xyaxis.line"
        case .apps: return "flame.fill"
        case .compare: return "scalemass.fill"
        case .healthAndSettings: return "battery.100percent"
        }
    }

    func title(in language: AppLanguage) -> String {
        guard language == .english else { return rawValue }
        switch self {
        case .overview: return "Overview"
        case .apps: return "App Energy"
        case .compare: return "A/B Compare"
        case .healthAndSettings: return "Health & Prefs"
        }
    }
}

struct DashboardView: View {
    @Bindable var vm: MonitorViewModel
    @State private var selectedSection: DashboardSection
    @State private var isSidebarVisible: Bool = true
    @State private var isHoveringSidebarToggle: Bool = false
    @State private var showCustomRangePopover: Bool = false
    @State private var showClearConfirm: Bool = false
    // Easter egg (tap the app icon in Preferences 5 times)
    @State private var eggTapCount: Int = 0
    @State private var eggLastTap: Date = .distantPast
    @State private var eggWiggle: Double = 0
    @State private var eggToast: String?
    @Environment(\.colorScheme) private var colorScheme
    private let isSnapshotPreview: Bool

    init(vm: MonitorViewModel, initialSection: DashboardSection = .overview, flatSnapshotLayout: Bool = false) {
        self.vm = vm
        self._selectedSection = State(initialValue: initialSection)
        self.isSnapshotPreview = flatSnapshotLayout
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                if isSidebarVisible {
                    sidebar
                        .frame(width: 192)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .transition(.move(edge: .leading).combined(with: .opacity))

                    Divider()
                }

                detailPane
            }

            topLeftWindowControls
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 940, minHeight: 640)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .onAppear {
            vm.activeSectionName = selectedSection.sectionKey
        }
        .onChange(of: selectedSection) { _, newValue in
            vm.activeSectionName = newValue.sectionKey
        }
    }

    // MARK: - Top-Left Window Controls (Vorssaint-style Liquid Glass Sidebar Toggle)

    private var topLeftWindowControls: some View {
        HStack(spacing: 12) {
            if isSnapshotPreview {
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
                    Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 12, height: 12)
                }
                .padding(.leading, 18)
            } else {
                Color.clear
                    .frame(width: 72, height: 1)
                    .allowsHitTesting(false)
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isSidebarVisible.toggle()
                }
            } label: {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(.primary.opacity(0.85))
                    .frame(width: 40, height: 28)
                    .background(
                        Capsule()
                            .fill(
                                colorScheme == .dark
                                    ? Color.white.opacity(isHoveringSidebarToggle ? 0.15 : 0.09)
                                    : Color.white.opacity(isHoveringSidebarToggle ? 0.92 : 0.78)
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                colorScheme == .dark
                                    ? Color.white.opacity(0.20)
                                    : Color.black.opacity(0.08),
                                lineWidth: 0.8
                            )
                    )
                    .shadow(
                        color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                        radius: 4,
                        x: 0,
                        y: 1
                    )
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                isHoveringSidebarToggle = hovering
            }
            .help(isSidebarVisible ? vm.tr("사이드바 숨기기", "Hide Sidebar") : vm.tr("사이드바 표시", "Show Sidebar"))
        }
        .frame(height: 46)
    }

    // MARK: - Clean Left Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            WindowDragRegion()
                .frame(height: 54)

            VStack(spacing: 5) {
                ForEach(DashboardSection.allCases) { section in
                    let isSelected = selectedSection == section
                    Button {
                        selectedSection = section
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: section.icon)
                                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? AppTheme.accent : .secondary)
                                .frame(width: 18)
                            Text(section.title(in: vm.language))
                                .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .background(
                            isSelected ? AppTheme.accent.opacity(colorScheme == .dark ? 0.20 : 0.12) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)

            Spacer()
        }
    }

    // MARK: - Right Detail Pane

    private var detailPane: some View {
        VStack(spacing: 0) {
            titlebarStatusStrip

            Divider()

            if selectedSection == .overview {
                periodControlStrip(
                    selection: $vm.overviewRange,
                    customStart: $vm.overviewCustomStart,
                    customEnd: $vm.overviewCustomEnd,
                    onApplyCustom: { vm.refreshOverviewAnalytics() }
                )
                Divider()
            } else if selectedSection == .apps {
                periodControlStrip(
                    selection: $vm.appInspectorRange,
                    customStart: $vm.appInspectorCustomStart,
                    customEnd: $vm.appInspectorCustomEnd,
                    onApplyCustom: { vm.refreshAppInspectorAnalytics() }
                )
                Divider()
            }

            Group {
                switch selectedSection {
                case .overview:
                    overviewContent
                case .apps:
                    AppInspectorView(vm: vm)
                case .compare:
                    AppComparisonView(vm: vm)
                case .healthAndSettings:
                    healthAndSettingsContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    // MARK: - Row 1: Top Window-Drag Strip (배터리 · 소비전력 · 온도 · 사이클)

    private var titlebarStatusStrip: some View {
        ZStack {
            WindowDragRegion()

            HStack(spacing: 10) {
                let bat = vm.currentBattery

                compactHeaderMetric(
                    icon: vm.menuBarIconName,
                    tint: AppTheme.batteryColor(for: bat),
                    label: vm.tr("배터리", "Battery"),
                    value: bat.map { "\($0.chargePercent)%" } ?? "--"
                )

                compactHeaderMetric(
                    icon: "bolt.fill",
                    tint: AppTheme.accent,
                    label: vm.tr("전력", "Power"),
                    value: bat.map { String(format: "%.1f W", $0.systemPowerW) } ?? "--"
                )

                compactHeaderMetric(
                    icon: "thermometer.medium",
                    tint: AppTheme.thermalColor(bat?.temperatureC ?? 30),
                    label: vm.tr("온도", "Temp"),
                    value: bat.map { String(format: "%.1f °C", $0.temperatureC) } ?? "--"
                )

                compactHeaderMetric(
                    icon: "arrow.triangle.2.circlepath",
                    tint: AppTheme.blue,
                    label: vm.tr("사이클", "Cycles"),
                    value: bat.map { vm.language == .english ? "\($0.cycleCount)" : "\($0.cycleCount)회" } ?? "--"
                )

                Spacer(minLength: 0)
            }
            .padding(.leading, isSidebarVisible ? 18 : 138)
            .padding(.trailing, 18)
            .padding(.vertical, 8)
        }
        .frame(height: 46)
        .background(.bar)
    }

    private func compactHeaderMetric(icon: String, tint: Color, label: String, value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .fixedSize(horizontal: true, vertical: false)
        .background(.quaternary.opacity(0.42), in: Capsule())
    }

    // MARK: - Row 2: Independent Period Filter Bar

    private func periodControlStrip(
        selection: Binding<TimeRangePreset>,
        customStart: Binding<Date>,
        customEnd: Binding<Date>,
        onApplyCustom: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Text(vm.tr("기간", "Range"))
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()

            Picker("", selection: selection) {
                ForEach(TimeRangePreset.allCases) { preset in
                    Text(preset.title(in: vm.language)).tag(preset)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(maxWidth: 540)

            if selection.wrappedValue == .custom {
                Button {
                    showCustomRangePopover = true
                } label: {
                    Label(
                        "\(customStart.wrappedValue.formatted(Date.FormatStyle(locale: vm.language.locale).month().day())) ~ \(customEnd.wrappedValue.formatted(Date.FormatStyle(locale: vm.language.locale).month().day()))",
                        systemImage: "calendar"
                    )
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showCustomRangePopover, arrowEdge: .bottom) {
                    EasyDateRangePopoverView(
                        title: vm.tr("조회 기간 직접 지정", "Select Custom Date Range"),
                        startDate: customStart,
                        endDate: customEnd,
                        accent: AppTheme.accent,
                        language: vm.language
                    ) {
                        showCustomRangePopover = false
                        onApplyCustom()
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Overview Section

    private var overviewContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let warning = vm.batteryReadWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(AppTheme.critical)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(AppTheme.critical.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                }

                BatteryChartsSection(samples: vm.batteryHistory, language: vm.language)

                // Clean Top Apps Summary Card
                VStack(alignment: .leading, spacing: 12) {
                    Text(
                        vm.language == .english
                            ? "Top Energy Apps (\(vm.overviewRange.title(in: .english)))"
                            : "\(vm.overviewRange.rawValue) 상위 소모 앱"
                    )
                    .font(.system(size: 16, weight: .bold))

                    if vm.overviewTopApps.isEmpty {
                        Text(vm.tr("데이터가 쌓이면 여기에 배터리 소모 상위 앱이 표시됩니다.", "Top energy-consuming apps will appear here as data is collected."))
                            .font(.system(size: 13.5))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 8)
                    } else {
                        VStack(spacing: 6) {
                            ForEach(vm.overviewTopApps.prefix(5)) { app in
                                HStack(spacing: 12) {
                                    Image(nsImage: vm.appIcon(bundleID: app.bundleID, bundlePath: app.bundlePath))
                                        .resizable()
                                        .frame(width: 26, height: 26)

                                    Text(app.appName)
                                        .font(.system(size: 14.5, weight: .medium))
                                        .lineLimit(1)

                                    Spacer(minLength: 12)

                                    Text(String(format: "CPU %.0f%%", app.avgCPUPercent))
                                        .font(.system(size: 13, design: .rounded).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 78, alignment: .trailing)

                                    Text(MetricFormatter.formatBytes(app.avgMemoryBytes))
                                        .font(.system(size: 13, design: .rounded).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 86, alignment: .trailing)

                                    Text(MetricFormatter.formatEnergySharePercent(appWh: app.totalEnergyWh, totalAllAppsWh: vm.overviewTotalAppEnergyWh))
                                        .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 68, alignment: .trailing)
                                }
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.selectedAppBundleID = app.bundleID
                                    selectedSection = .apps
                                }
                            }
                        }
                    }
                }
                .padding(18)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))
            }
            .padding(18)
        }
    }

    // MARK: - Battery Health & Settings Section

    private var healthAndSettingsContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 14) {
                    Text(vm.tr("배터리 상태", "Battery Health"))
                        .font(.system(size: 16, weight: .bold))

                    if let bat = vm.currentBattery {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                            specCell(vm.tr("사이클 수", "Cycle Count"), vm.language == .english ? "\(bat.cycleCount)" : "\(bat.cycleCount)회")
                            specCell(vm.tr("최대 성능", "Max Capacity"), String(format: "%.1f%%", bat.healthPercent))
                            specCell(vm.tr("현재 온도", "Temperature"), String(format: "%.1f °C", bat.temperatureC))
                            specCell(vm.tr("현재 용량", "Current Charge"), "\(bat.currentCapacityMAh) mAh")
                            specCell(vm.tr("완충 용량", "Full Capacity"), "\(bat.maxCapacityMAh) mAh")
                            specCell(vm.tr("설계 용량", "Design Capacity"), "\(bat.designCapacityMAh) mAh")
                            specCell(vm.tr("전압", "Voltage"), String(format: "%.2f V", bat.voltageV))
                            specCell(vm.tr("전류", "Amperage"), String(format: "%+.2f A", bat.amperageA))
                            specCell(vm.tr("완충 에너지", "Full Energy"), String(format: "%.1f Wh", bat.fullBatteryCapacityWh))
                        }
                    } else {
                        Text(vm.tr("배터리 하드웨어 정보를 불러오지 못했습니다.", "Unable to read battery hardware telemetry."))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))

                VStack(alignment: .leading, spacing: 14) {
                    Text(vm.tr("환경설정", "Preferences"))
                        .font(.system(size: 16, weight: .bold))

                    Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 14) {
                        GridRow {
                            Text(vm.tr("언어", "Language"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $vm.language) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.displayName).tag(lang)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 200)
                        }

                        GridRow {
                            Text(vm.tr("측정 간격", "Sample Interval"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $vm.samplingIntervalSeconds) {
                                Text(vm.tr("2초", "2s")).tag(2.0)
                                Text(vm.tr("3초", "3s")).tag(3.0)
                                Text(vm.tr("5초", "5s")).tag(5.0)
                                Text(vm.tr("10초", "10s")).tag(10.0)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 280)
                        }

                        GridRow {
                            Text(vm.tr("메뉴바 표시", "Menu Bar"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $vm.menuBarStyle) {
                                ForEach(MenuBarDisplayStyle.allCases) { style in
                                    Text(style.title(in: vm.language)).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 360)
                        }

                        GridRow {
                            Text(vm.tr("Dock", "Dock"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(vm.tr("Dock 아이콘 숨기기", "Hide Dock icon"), isOn: $vm.hideDockIcon)
                                    .toggleStyle(.switch)
                                    .font(.system(size: 14))
                                Text(vm.tr("숨겨도 메뉴바 아이콘으로 언제든 열 수 있어요.", "You can still open the app from the menu bar icon."))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        GridRow {
                            Text(vm.tr("시작", "Startup"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(
                                    vm.tr("로그인 시 자동 실행", "Launch at Login"),
                                    isOn: Binding(
                                        get: { vm.launchAtLoginEnabled },
                                        set: { vm.setLaunchAtLogin($0) }
                                    )
                                )
                                .toggleStyle(.switch)
                                .font(.system(size: 14))
                                if let hint = vm.launchAtLoginHint {
                                    Text(hint)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if vm.launchAtLoginNeedsSettings {
                                        Button(vm.tr("시스템 설정 열기", "Open System Settings")) {
                                            vm.openLoginItemsSettings()
                                        }
                                        .font(.system(size: 12.5))
                                    }
                                }
                            }
                        }

                        if vm.easterEggUnlocked {
                            GridRow {
                                Text(vm.tr("마스코트", "Mascot"))
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Toggle(vm.tr("배터리 대신 메뉴바에 표시", "Show in menu bar instead of battery"), isOn: $vm.menuBarMascotEnabled)
                                        .toggleStyle(.switch)
                                        .font(.system(size: 14))
                                    Image(nsImage: MenuBarMascotGlyph.image(
                                        percent: vm.currentBattery?.chargePercent ?? 80,
                                        isCharging: (vm.currentBattery?.isCharging == true)
                                            || (vm.currentBattery?.isPluggedIn == true)
                                            || ((vm.currentBattery?.adapterPowerW ?? 0) > 0.5)
                                    ))
                                        .resizable()
                                        .scaledToFit()
                                        .frame(height: 20)
                                }
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }

                        GridRow {
                            Text(vm.tr("기록 보관", "Keep History"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Picker("", selection: $vm.retentionDays) {
                                Text(vm.tr("7일", "7d")).tag(7)
                                Text(vm.tr("14일", "14d")).tag(14)
                                Text(vm.tr("30일", "30d")).tag(30)
                                Text(vm.tr("90일", "90d")).tag(90)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 260)
                        }

                        GridRow {
                            Text(vm.tr("데이터 관리", "Data"))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 10) {
                                Text(vm.databaseSizeText)
                                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button(vm.tr("배터리 CSV", "Battery CSV")) {
                                    vm.exportBatteryCSV()
                                }
                                Button(vm.tr("앱 CSV", "Apps CSV")) {
                                    vm.exportAppSummaryCSV()
                                }
                                Button(vm.tr("초기화", "Reset"), role: .destructive) {
                                    showClearConfirm = true
                                }
                            }
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))

                aboutFooter
            }
            .padding(18)
        }
        .onAppear { vm.refreshLaunchAtLoginStatus() }
        .overlay(alignment: .bottom) {
            if let toast = eggToast {
                Text(toast)
                    .font(.system(size: 13.5, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(AppTheme.accent.opacity(0.55), lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .alert(vm.tr("모든 배터리 및 앱 기록을 삭제할까요?", "Reset all recorded battery & app history?"), isPresented: $showClearConfirm) {
            Button(vm.tr("취소", "Cancel"), role: .cancel) {}
            Button(vm.tr("삭제", "Reset"), role: .destructive) {
                vm.clearAllHistory()
            }
        } message: {
            Text(vm.tr("수집된 시계열 로그만 초기화됩니다.", "All recorded time-series telemetry logs will be cleared."))
        }
    }

    // MARK: - About footer (hosts the easter egg: tap the icon 5 times)

    private var appVersionText: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.3.1"
    }

    private var aboutFooter: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 30, height: 30)
                .rotationEffect(.degrees(eggWiggle))
                .contentShape(Rectangle())
                .onTapGesture { handleEggTap() }
            Text("I bat you  v\(appVersionText)")
                .font(.system(size: 12.5))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
    }

    /// 5 taps (each within 2s of the previous one) on the footer app icon unlock the mascot option.
    private func handleEggTap() {
        let now = Date()
        eggTapCount = now.timeIntervalSince(eggLastTap) < 2.0 ? eggTapCount + 1 : 1
        eggLastTap = now

        withAnimation(.spring(response: 0.18, dampingFraction: 0.35)) {
            eggWiggle = eggTapCount % 2 == 0 ? 14 : -14
        }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.12)) {
            eggWiggle = 0
        }

        guard eggTapCount >= 5 else { return }
        eggTapCount = 0
        let message: String
        if vm.easterEggUnlocked {
            if !vm.menuBarMascotEnabled {
                vm.menuBarMascotEnabled = true
            }
            message = vm.tr("🎀 마스코트는 이미 깨어 있어요!", "🎀 The mascot is already awake!")
        } else {
            message = vm.tr("🎀 앗, 들켰다! 이제 메뉴바에 나를 데려갈 수 있어요", "🎀 You found me! I can ride in your menu bar now")
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                vm.easterEggUnlocked = true
                vm.menuBarMascotEnabled = true
            }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            eggToast = message
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            if eggToast == message {
                withAnimation(.easeOut(duration: 0.25)) { eggToast = nil }
            }
        }
    }

    private func specCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded).monospacedDigit())
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
