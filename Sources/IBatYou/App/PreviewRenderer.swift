import AppKit
import Foundation
import IBatYouCore
import SwiftUI

/// Renders live SwiftUI screens of IBatYou! to crisp Retina PNG files via an offscreen AppKit
/// `NSHostingView` + `NSWindow`, ensuring native controls (`ScrollView`, `Picker`, `Button`,
/// `TextField`, and `Swift Charts`) render pixel-for-pixel identically to the running app.
@MainActor
enum PreviewRenderer {
    static func renderAll(to outputDirectory: String) throws {
        // Initialize NSApplication in accessory/prohibited mode so AppKit & CoreGraphics render cleanly.
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let dirURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let vm = MonitorViewModel(demoMode: true)
        vm.overviewRange = .last30Minutes
        vm.appInspectorRange = .last24Hours
        do {
            let dump = vm.appSummaries.map { r -> String in
                let info = vm.categoryInfo(for: r)
                return "\(vm.displayName(for: r))\t\(info.label(in: .korean))\t\(vm.processDescription(for: r))\t\(String(format: "%.3f", r.totalEnergyWh * 1000))mWh"
            }.joined(separator: "\n")
            try dump.write(to: dirURL.appendingPathComponent("demo_rows.tsv"), atomically: true, encoding: .utf8)
        } catch { }

        // 1. Menu bar popover rendered through the exact GlassPopoverHostView AppKit container
        // on a light wallpaper backdrop (matching Light Mode!) to verify 4 corners & bottom clearance.
        try renderPopoverHostPreview(
            vm: vm,
            to: dirURL.appendingPathComponent("1_menubar_popover.png"),
            lightMode: true
        )

        // 1b. Charging state popover preview (Light + Dark, KO) to showcase 3rd tile charging W + %
        if let origBat = vm.currentBattery {
            vm.currentBattery = BatterySnapshot(
                timestamp: origBat.timestamp,
                chargePercent: 64,
                isCharging: true,
                isPluggedIn: true,
                cycleCount: origBat.cycleCount,
                temperatureC: 31.4,
                voltageV: origBat.voltageV,
                amperageA: 2.8,
                batteryPowerW: 28.5,
                systemPowerW: 6.7,
                adapterPowerW: 35.2,
                adapterMaxWatts: 67,
                healthPercent: origBat.healthPercent,
                currentCapacityMAh: origBat.currentCapacityMAh,
                maxCapacityMAh: origBat.maxCapacityMAh,
                designCapacityMAh: origBat.designCapacityMAh,
                timeRemainingMinutes: 42
            )
            try renderPopoverHostPreview(
                vm: vm,
                to: dirURL.appendingPathComponent("1_menubar_popover_charging.png"),
                lightMode: true
            )
            try renderPopoverHostPreview(
                vm: vm,
                to: dirURL.appendingPathComponent("1_menubar_popover_charging_dark.png"),
                lightMode: false
            )
            // Also preview active A/B measurement banner under the power sparkline
            let prevSlot = vm.activeExperimentSlot
            let prevDur = vm.activeExperimentDurationSeconds
            vm.activeExperimentSlot = "A"
            vm.activeExperimentDurationSeconds = 4980 // 1h 23m
            try renderPopoverHostPreview(
                vm: vm,
                to: dirURL.appendingPathComponent("1_menubar_popover_recording.png"),
                lightMode: true
            )
            vm.activeExperimentSlot = prevSlot
            vm.activeExperimentDurationSeconds = prevDur
            vm.currentBattery = origBat
        }

        // 2. Dashboard Overview (Power W & Temp °C charts) — rendered in Light Mode at min-width 940
        try renderView(
            DashboardView(vm: vm, initialSection: .overview, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 760),
            to: dirURL.appendingPathComponent("2_dashboard_overview.png"),
            lightMode: true
        )

        // 3. App Energy Inspector — rendered at EXACT minimum window size (940 x 640) in Light Mode to verify zero clipping!
        try renderView(
            DashboardView(vm: vm, initialSection: .apps, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 640),
            to: dirURL.appendingPathComponent("3_app_inspector.png"),
            lightMode: true
        )

        // 4. Battery Health & Settings
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 640),
            to: dirURL.appendingPathComponent("4_health_settings.png"),
            lightMode: true
        )

        // 5. Multi-Day App A/B Comparison — rendered at minimum width 940 in Light Mode to verify zero horizontal clipping!
        try renderView(
            DashboardView(vm: vm, initialSection: .compare, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 1060),
            to: dirURL.appendingPathComponent("5_app_comparison.png"),
            lightMode: true
        )

        // 6. Large Easy-to-Click Calendar Date Range Picker Popover
        try renderView(
            EasyDateRangePopoverView(
                title: "Google Chrome 측정 구간",
                startDate: .constant(vm.compareStartA),
                endDate: .constant(vm.compareEndA),
                accent: AppTheme.accent,
                language: vm.language,
                onApply: {}
            )
            .background(Color(nsColor: .windowBackgroundColor)),
            size: CGSize(width: 396, height: 432),
            to: dirURL.appendingPathComponent("6_date_picker_popover.png"),
            lightMode: true
        )

        // 7. English mode verification & English README screenshots
        vm.language = .english
        try renderPopoverHostPreview(
            vm: vm,
            to: dirURL.appendingPathComponent("1_menubar_popover_en.png"),
            lightMode: true
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .overview, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 760),
            to: dirURL.appendingPathComponent("2_dashboard_overview_en.png"),
            lightMode: true
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .apps, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 640),
            to: dirURL.appendingPathComponent("3_app_inspector_en.png"),
            lightMode: true
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 640),
            to: dirURL.appendingPathComponent("4_health_settings_en.png"),
            lightMode: true
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .compare, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 1060),
            to: dirURL.appendingPathComponent("5_app_comparison_en.png"),
            lightMode: true
        )

        // Dark-mode popover + dashboard (EN/KO) for the README hero
        try renderPopoverHostPreview(
            vm: vm,
            to: dirURL.appendingPathComponent("1_menubar_popover_en_dark.png"),
            lightMode: false
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .overview, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 760),
            to: dirURL.appendingPathComponent("2_dashboard_overview_en_dark.png"),
            lightMode: false
        )
        vm.language = .korean
        try renderPopoverHostPreview(
            vm: vm,
            to: dirURL.appendingPathComponent("1_menubar_popover_dark.png"),
            lightMode: false
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .overview, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 760),
            to: dirURL.appendingPathComponent("2_dashboard_overview_dark.png"),
            lightMode: false
        )
        vm.language = .english

        // 8. Easter-egg mascot menu bar glyph (large, light + dark) and unlocked Preferences (KO/EN)
        try MenuBarMascotGlyph.renderPreviews(to: dirURL)
        vm.easterEggUnlocked = true
        vm.menuBarMascotEnabled = true
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 900),
            to: dirURL.appendingPathComponent("9_health_settings_unlocked_en.png"),
            lightMode: true
        )
        vm.language = .korean
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 900),
            to: dirURL.appendingPathComponent("9_health_settings_unlocked.png"),
            lightMode: true
        )

        // 10. v1.2.0 Preferences (Launch at Login row, egg locked) at min width, KO/EN
        vm.easterEggUnlocked = false
        vm.menuBarMascotEnabled = false
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 860),
            to: dirURL.appendingPathComponent("10_settings_v120.png"),
            lightMode: true
        )
        vm.language = .english
        try renderView(
            DashboardView(vm: vm, initialSection: .healthAndSettings, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 860),
            to: dirURL.appendingPathComponent("10_settings_v120_en.png"),
            lightMode: true
        )
    }

    private static func renderPopoverHostPreview(vm: MonitorViewModel, to url: URL, lightMode: Bool = true) throws {
        let appearance = NSAppearance(named: lightMode ? .aqua : .darkAqua)
        let host = GlassPopoverHostView(rootView: MenuBarPopoverView(vm: vm, isPreview: true), blendingMode: .withinWindow)
        host.appearance = appearance
        let hostSize = host.updateLayoutForFittingSize()

        let backdropColors: [Color] = lightMode
            ? [
                Color(red: 0.90, green: 0.92, blue: 0.95),
                Color(red: 0.78, green: 0.83, blue: 0.90),
                Color(red: 0.88, green: 0.86, blue: 0.84)
            ]
            : [
                Color(red: 0.10, green: 0.11, blue: 0.14),
                Color(red: 0.16, green: 0.18, blue: 0.22),
                Color(red: 0.12, green: 0.13, blue: 0.16)
            ]

        let backdrop = NSHostingView(
            rootView: ZStack {
                LinearGradient(
                    colors: backdropColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Circle()
                    .fill(Color.orange.opacity(0.28))
                    .frame(width: 220, height: 220)
                    .blur(radius: 40)
                    .offset(x: -90, y: -130)
                Circle()
                    .fill(Color.blue.opacity(0.28))
                    .frame(width: 240, height: 240)
                    .blur(radius: 45)
                    .offset(x: 110, y: 150)
            }
            .frame(width: hostSize.width, height: hostSize.height)
        )
        backdrop.frame = NSRect(origin: .zero, size: hostSize)

        let canvas = NSView(frame: NSRect(origin: .zero, size: hostSize))
        canvas.wantsLayer = true
        canvas.addSubview(backdrop)
        canvas.addSubview(host)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: hostSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.contentView = canvas
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        _ = host.updateLayoutForFittingSize()
        canvas.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(hostSize.width * scale),
            pixelsHigh: Int(hostSize.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "PreviewRenderer", code: 1, userInfo: nil)
        }
        rep.size = hostSize
        canvas.cacheDisplay(in: canvas.bounds, to: rep)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "PreviewRenderer", code: 2, userInfo: nil)
        }
        try png.write(to: url)
    }

    /// Dev-only: renders the App Energy screen from LIVE telemetry (run with a throwaway HOME).
    static func renderLiveApps(to outputDirectory: String, warmupSeconds: Double) throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let dirURL = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let vm = MonitorViewModel(demoMode: false)
        vm.appInspectorRange = .last15Minutes
        vm.activeSectionName = "apps"
        vm.isDashboardVisible = true
        RunLoop.main.run(until: Date().addingTimeInterval(warmupSeconds))
        vm.refreshAppInspectorAnalytics()
        RunLoop.main.run(until: Date().addingTimeInterval(2.0))
        try renderView(
            DashboardView(vm: vm, initialSection: .apps, flatSnapshotLayout: true),
            size: CGSize(width: 940, height: 640),
            to: dirURL.appendingPathComponent("live_app_inspector_940x640.png"),
            lightMode: true
        )
        try renderView(
            DashboardView(vm: vm, initialSection: .apps, flatSnapshotLayout: true),
            size: CGSize(width: 1180, height: 1400),
            to: dirURL.appendingPathComponent("live_app_inspector_tall.png"),
            lightMode: true
        )
        let dump = vm.appSummaries.map { s -> String in
            let info = vm.categoryInfo(for: s)
            return "\(vm.displayName(for: s))\t\(info.label(in: .korean))\t\(vm.processDescription(for: s))\t\(String(format: "%.3f", s.totalEnergyWh * 1000))mWh"
        }.joined(separator: "\n")
        try dump.write(to: dirURL.appendingPathComponent("live_rows.tsv"), atomically: true, encoding: .utf8)
        let b = vm.displayBrightness.map { String(format: "%.2f", $0) } ?? "nil"
        print("LIVE brightness=\(b) onBattery=\(!(vm.currentBattery?.isPluggedIn ?? true)) rows=\(vm.appSummaries.count)")
    }

    private static func renderView<V: View>(_ view: V, size: CGSize, to url: URL, lightMode: Bool = false) throws {
        let rootView = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, lightMode ? .light : .dark)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)
        hostingView.appearance = NSAppearance(named: lightMode ? .aqua : .darkAqua)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: lightMode ? .aqua : .darkAqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hostingView
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()

        // Allow one short RunLoop turn so Swift Charts & ScrollViews complete layout
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        hostingView.layoutSubtreeIfNeeded()

        let scale: CGFloat = 2.0
        let pxW = Int(size.width * scale)
        let pxH = Int(size.height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "PreviewRenderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = size

        hostingView.cacheDisplay(in: hostingView.bounds, to: rep)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "PreviewRenderer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try png.write(to: url)
    }
}
