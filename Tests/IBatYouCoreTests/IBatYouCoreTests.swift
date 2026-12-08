import Foundation
import Testing
@testable import IBatYouCore

@Suite("IBatYouCore Tests")
struct IBatYouCoreTests {
    @Test("Parses Apple Silicon discharging battery properties with two's complement amperage")
    func parseDischargingAppleSilicon() throws {
        // -1250 mA represented as unsigned 64-bit two's complement
        let negAmperage = UInt64(bitPattern: Int64(-1250))
        let dict: [String: Any] = [
            "CycleCount": 148,
            "CurrentCapacity": 82,
            "MaxCapacity": 100,
            "AppleRawCurrentCapacity": 4200,
            "AppleRawMaxCapacity": 5100,
            "DesignCapacity": 5300,
            "Temperature": 3185, // 31.85°C
            "Voltage": 12200, // 12.2 V
            "InstantAmperage": NSNumber(value: negAmperage),
            "IsCharging": false,
            "ExternalConnected": false,
            "TimeRemaining": 310,
            "PowerTelemetryData": [
                "SystemLoad": 15250, // 15.25 W
                "SystemPowerIn": 0
            ]
        ]

        let snap = try #require(BatteryReader.parseBatteryProperties(dict))
        #expect(snap.cycleCount == 148)
        #expect(snap.chargePercent == 82)
        #expect(abs(snap.temperatureC - 31.85) < 0.01)
        #expect(abs(snap.voltageV - 12.2) < 0.001)
        #expect(abs(snap.amperageA - (-1.25)) < 0.001)
        #expect(abs(snap.batteryPowerW - (-15.25)) < 0.05)
        #expect(abs(snap.systemPowerW - 15.25) < 0.05)
        #expect(snap.adapterPowerW == 0)
        #expect(abs(snap.healthPercent - (5100.0 / 5300.0 * 100.0)) < 0.05)
        #expect(snap.timeRemainingMinutes == 310)
    }

    @Test("Parses charging battery with adapter telemetry and centi-Kelvin fallback")
    func parseChargingWithAdapter() throws {
        let dict: [String: Any] = [
            "CycleCount": 42,
            "CurrentCapacity": 64,
            "MaxCapacity": 100,
            "AppleRawCurrentCapacity": 3200,
            "AppleRawMaxCapacity": 5000,
            "DesignCapacity": 5000,
            "Temperature": 30815, // 35.0°C in centi-Kelvin
            "Voltage": 12500,
            "InstantAmperage": 2000, // +2.0 A -> +25 W into battery
            "IsCharging": true,
            "ExternalConnected": true,
            "AdapterDetails": [
                "Watts": 67
            ],
            "PowerTelemetryData": [
                "SystemLoad": 14500, // 14.5 W system consumption
                "SystemPowerIn": 39500 // 39.5 W from adapter
            ]
        ]

        let snap = try #require(BatteryReader.parseBatteryProperties(dict))
        #expect(snap.isCharging == true)
        #expect(snap.isPluggedIn == true)
        #expect(abs(snap.temperatureC - 35.0) < 0.05)
        #expect(abs(snap.batteryPowerW - 25.0) < 0.05)
        #expect(abs(snap.systemPowerW - 14.5) < 0.05)
        #expect(abs(snap.adapterPowerW - 39.5) < 0.05)
        #expect(snap.adapterMaxWatts == 67)
    }

    @Test("Reads temperature and capacities from child AppleSmartBatteryPack on macOS 27 Apple Silicon")
    func parseMacOS27PackHierarchy() throws {
        let mainDict: [String: Any] = [
            "CycleCount": 103,
            "CurrentCapacity": 37,
            "MaxCapacity": 100,
            "Voltage": 11401,
            "InstantAmperage": NSNumber(value: UInt64(bitPattern: Int64(-429))),
            "ExternalConnected": false,
            "BatteryData": [
                "AppleRawMaxCapacity": 4253,
                "AppleRawCurrentCapacity": 1523,
                "DesignCapacity": 4629,
                "AvgTimeToEmpty": 217
            ],
            "PowerTelemetryData": [
                "SystemLoad": 4891,
                "BatteryPower": NSNumber(value: UInt64(bitPattern: Int64(-4891)))
            ]
        ]
        let packDict: [String: Any] = [
            "BatteryData": [
                "Temperature": 2800,
                "VirtualTemperature": 2800,
                "CycleCount": 103
            ]
        ]

        let snap = try #require(BatteryReader.parseBatteryProperties(mainDict, packDict: packDict))
        #expect(snap.cycleCount == 103)
        #expect(abs(snap.temperatureC - 28.0) < 0.01)
        #expect(snap.designCapacityMAh == 4629)
        #expect(snap.maxCapacityMAh == 4253)
        #expect(snap.currentCapacityMAh == 1523)
        #expect(abs(snap.healthPercent - (4253.0 / 4629.0 * 100.0)) < 0.05)
        #expect(abs(snap.systemPowerW - 4.891) < 0.01)
        #expect(snap.timeRemainingMinutes == 217)

        // Verify live unaveraged AppleSMC PSTR/PDTR overrides stale 60s gas-gauge SystemLoad
        let liveSnap = try #require(
            BatteryReader.parseBatteryProperties(
                mainDict,
                packDict: packDict,
                liveSystemPowerW: 6.997,
                liveAdapterPowerW: 60.239
            )
        )
        #expect(abs(liveSnap.systemPowerW - 6.997) < 0.001)
        #expect(abs(liveSnap.adapterPowerW - 60.239) < 0.001)
        #expect(liveSnap.isPluggedIn == true)
    }

    @Test("Extracts parent .app bundle path from nested helper executable paths")
    func extractBundlePath() {
        let chromeHelper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/130/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        #expect(ProcessEnergyCollector.extractAppBundlePath(from: chromeHelper) == "/Applications/Google Chrome.app")

        let cliBinary = "/usr/bin/zsh"
        #expect(ProcessEnergyCollector.extractAppBundlePath(from: cliBinary) == nil)
    }

    @Test("Filters out low-power exec daemons, XPCs, AppEx, and Terminal while keeping user apps and heavy culprits")
    func filtersExecAndSystemDaemons() {
        // Real user apps -> included
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.google.Chrome", bundlePath: "/Applications/Google Chrome.app") == true)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.apple.Notes", bundlePath: "/System/Applications/Notes.app") == true)

        // Exec daemons, XPCs, AppEx, CoreServices, Terminal -> NOT primary user apps (rolled up into system.exec.total at bottom!)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "process.photoanalysisd", bundlePath: "/usr/libexec/photoanalysisd") == false)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.apple.WallpaperImageExtension", bundlePath: "/System/Library/ExtensionKit/Extensions/WallpaperImageExtension.appex") == false)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.apple.dock.helper", bundlePath: "/System/Library/CoreServices/Dock.app/Contents/XPCServices/DockHelper.xpc") == false)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.apple.notificationcenterui", bundlePath: "/System/Library/CoreServices/NotificationCenter.app") == false)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: "com.apple.Terminal", bundlePath: "/System/Applications/Utilities/Terminal.app") == false)
        #expect(AppClassification.isPrimaryUserApplication(bundleID: AppClassification.systemRollupBundleID, bundlePath: nil) == false)
    }

    @Test("SQLite database stores and aggregates battery history and tracked app energy over a period")
    func databaseStorageAndAggregation() throws {
        let db = try TelemetryDatabase(path: ":memory:")
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        // Insert 10 battery samples (every 60s)
        for i in 0..<10 {
            let snap = BatterySnapshot(
                timestamp: base.addingTimeInterval(Double(i) * 60),
                chargePercent: 90 - i,
                isCharging: false,
                isPluggedIn: false,
                cycleCount: 120,
                temperatureC: 30.0 + Double(i) * 0.5,
                voltageV: 12.1,
                amperageA: -1.0,
                batteryPowerW: -12.1,
                systemPowerW: 12.1 + Double(i) * 0.3,
                adapterPowerW: 0,
                healthPercent: 95.0,
                currentCapacityMAh: 4500,
                maxCapacityMAh: 5000,
                designCapacityMAh: 5263
            )
            try db.insertBatterySample(snap)
        }

        let fullHistory = try db.fetchBatteryHistory(from: base, to: base.addingTimeInterval(600), maxPoints: 100)
        #expect(fullHistory.count == 10)
        #expect(abs(fullHistory.last!.temperatureC - 34.5) < 0.01)

        // Downsampled query
        let bucketed = try db.fetchBatteryHistory(from: base, to: base.addingTimeInterval(600), maxPoints: 4)
        #expect(bucketed.count <= 5)
        #expect(bucketed.count >= 2)

        // Track two apps (one with data, one idle/unseen)
        try db.upsertTrackedApp(TrackedApp(bundleID: "com.google.Chrome", displayName: "Google Chrome", bundlePath: "/Applications/Google Chrome.app"))
        try db.upsertTrackedApp(TrackedApp(bundleID: "com.apple.Safari", displayName: "Safari", bundlePath: "/Applications/Safari.app"))

        let samples: [AppSample] = [
            AppSample(
                timestamp: base.addingTimeInterval(10),
                bundleID: "com.google.Chrome",
                appName: "Google Chrome",
                bundlePath: "/Applications/Google Chrome.app",
                processCount: 12,
                cpuPercent: 40.0,
                cpuTimeDeltaSeconds: 1.2,
                memoryBytes: 1_500_000_000,
                diskReadBytesDelta: 1024,
                diskWriteBytesDelta: 2048,
                wakeupsDelta: 300,
                energyImpact: 45.0,
                estimatedPowerW: 6.0,
                estimatedEnergyWh: 0.005
            ),
            AppSample(
                timestamp: base.addingTimeInterval(13),
                bundleID: "com.google.Chrome",
                appName: "Google Chrome",
                bundlePath: "/Applications/Google Chrome.app",
                processCount: 14,
                cpuPercent: 60.0,
                cpuTimeDeltaSeconds: 1.8,
                memoryBytes: 2_000_000_000,
                diskReadBytesDelta: 2048,
                diskWriteBytesDelta: 4096,
                wakeupsDelta: 500,
                energyImpact: 65.0,
                estimatedPowerW: 8.0,
                estimatedEnergyWh: 0.007
            ),
            AppSample(
                timestamp: base.addingTimeInterval(13),
                bundleID: "com.tinyspeck.slackmacgap",
                appName: "Slack",
                bundlePath: "/Applications/Slack.app",
                processCount: 6,
                cpuPercent: 10.0,
                cpuTimeDeltaSeconds: 0.3,
                memoryBytes: 600_000_000,
                diskReadBytesDelta: 0,
                diskWriteBytesDelta: 0,
                wakeupsDelta: 50,
                energyImpact: 11.0,
                estimatedPowerW: 1.5,
                estimatedEnergyWh: 0.0012
            )
        ]
        try db.insertAppSamples(samples)

        // All apps query
        let allSummaries = try db.fetchAppSummaries(from: base, to: base.addingTimeInterval(60), onlyTracked: false)
        #expect(allSummaries.count == 2)
        #expect(allSummaries[0].bundleID == "com.google.Chrome")
        #expect(abs(allSummaries[0].totalEnergyWh - 0.012) < 0.0001)
        #expect(abs(allSummaries[0].avgCPUPercent - 50.0) < 0.01)
        #expect(allSummaries[0].peakMemoryBytes == 2_000_000_000)
        #expect(allSummaries[0].isTracked == true)
        #expect(allSummaries[1].bundleID == "com.tinyspeck.slackmacgap")
        #expect(allSummaries[1].isTracked == false)

        // Tracked-only query includes idle Safari as well
        let trackedSummaries = try db.fetchAppSummaries(from: base, to: base.addingTimeInterval(60), onlyTracked: true)
        #expect(trackedSummaries.count == 2)
        #expect(trackedSummaries.contains { $0.bundleID == "com.apple.Safari" && $0.sampleCount == 0 })

        // Per-app time series
        let chromeSeries = try db.fetchAppTimeSeries(bundleID: "com.google.Chrome", from: base, to: base.addingTimeInterval(60))
        #expect(chromeSeries.count == 2)

        // CSV exports
        let batteryCSV = try db.exportBatteryCSV(from: base, to: base.addingTimeInterval(600))
        #expect(batteryCSV.contains("temperature_c"))
        #expect(batteryCSV.components(separatedBy: "\n").count == 11)

        let appCSV = try db.exportAppSummaryCSV(from: base, to: base.addingTimeInterval(60), onlyTracked: false)
        #expect(appCSV.contains("Google Chrome"))
    }

    @Test("Multi-day A/B comparison fairly normalizes hourly battery drain across different active durations")
    func multiDayABComparisonFairness() throws {
        let db = try TelemetryDatabase(path: ":memory:")
        let day0 = Date(timeIntervalSince1970: 1_700_000_000)
        let day3 = day0.addingTimeInterval(3 * 86_400)
        let day5 = day0.addingTimeInterval(5 * 86_400)

        // Days 0..3: Browser A used for 3 hours (18 samples * 10m = 3h) at 6.0 W -> 18.0 Wh total
        var batch: [AppSample] = []
        for i in 0..<18 {
            batch.append(
                AppSample(
                    timestamp: day0.addingTimeInterval(Double(i) * 3600),
                    bundleID: "com.google.Chrome",
                    appName: "Google Chrome",
                    bundlePath: "/Applications/Google Chrome.app",
                    processCount: 16,
                    cpuPercent: 40.0,
                    cpuTimeDeltaSeconds: 240.0,
                    memoryBytes: 2_000_000_000,
                    diskReadBytesDelta: 1_000_000,
                    diskWriteBytesDelta: 2_000_000,
                    wakeupsDelta: 500,
                    energyImpact: 44.0,
                    estimatedPowerW: 6.0,
                    estimatedEnergyWh: 1.0, // 6.0 W * (10m / 60m) = 1.0 Wh per sample -> 600s active
                    usedHardwareEnergy: true
                )
            )
        }

        // Days 3..5: Browser B used for 2 hours (12 samples * 10m = 2h) at 3.0 W -> 6.0 Wh total
        for i in 0..<12 {
            batch.append(
                AppSample(
                    timestamp: day3.addingTimeInterval(Double(i) * 3600 + 60),
                    bundleID: "com.apple.Safari",
                    appName: "Safari",
                    bundlePath: "/Applications/Safari.app",
                    processCount: 6,
                    cpuPercent: 15.0,
                    cpuTimeDeltaSeconds: 90.0,
                    memoryBytes: 1_000_000_000,
                    diskReadBytesDelta: 500_000,
                    diskWriteBytesDelta: 800_000,
                    wakeupsDelta: 200,
                    energyImpact: 16.0,
                    estimatedPowerW: 3.0,
                    estimatedEnergyWh: 0.5, // 3.0 W * (10m / 60m) = 0.5 Wh per sample -> 600s active
                    usedHardwareEnergy: true
                )
            )
        }
        try db.insertAppSamples(batch)

        // Recorded user apps list includes both browsers even if quit now
        let recorded = try db.fetchDistinctRecordedUserApps()
        #expect(recorded.count == 2)
        #expect(recorded.first?.bundleID == "com.google.Chrome")

        let metricsA = try db.fetchAppComparisonMetrics(
            bundleID: "com.google.Chrome",
            fallbackName: "Chrome",
            fallbackPath: nil,
            from: day0,
            to: day3
        )
        let metricsB = try db.fetchAppComparisonMetrics(
            bundleID: "com.apple.Safari",
            fallbackName: "Safari",
            fallbackPath: nil,
            from: day3,
            to: day5
        )

        #expect(abs(metricsA.activeHours - 3.0) < 0.01)
        #expect(abs(metricsB.activeHours - 2.0) < 0.01)
        #expect(abs(metricsA.avgPowerW - 6.0) < 0.01)
        #expect(abs(metricsB.avgPowerW - 3.0) < 0.01)

        // With a 60 Wh battery: Chrome drains 10%/hour, Safari drains 5%/hour (50% savings!)
        #expect(abs(metricsA.batteryPercentPerActiveHour(fullBatteryWh: 60.0) - 10.0) < 0.05)
        #expect(abs(metricsB.batteryPercentPerActiveHour(fullBatteryWh: 60.0) - 5.0) < 0.05)
    }

    @Test("Classifies any app offline: built-ins, LS category, URL-handler & keyword heuristics, paths")
    func classifiesAppsAndProcesses() {
        func cat(_ id: String, _ name: String, _ path: String?, _ plist: [String: Any] = [:]) -> AppCategory {
            AppCategoryResolver.classify(bundleID: id, name: name, bundlePath: path, infoPlist: plist).category
        }
        #expect(cat("com.apple.Safari", "Safari", "/Applications/Safari.app") == .browser)
        #expect(AppCategoryResolver.classify(bundleID: "com.apple.Notes", name: "메모", bundlePath: "/System/Applications/Notes.app", infoPlist: [:]).isAppleBuiltIn)
        #expect(cat("com.example.newbrowser", "Foo", "/Applications/Foo.app", ["CFBundleURLTypes": [["CFBundleURLSchemes": ["https", "http"]]]]) == .browser)
        #expect(cat("com.example.x", "Ardia", "/Applications/Ardia.app", ["LSApplicationCategoryType": "public.app-category.music"]) == .music)
        #expect(cat("com.example.y", "Tangerine", "/Applications/Tangerine.app", ["LSApplicationCategoryType": "public.app-category.social-networking"]) == .chat)
        #expect(cat("com.example.z", "SuperTalk", "/Applications/SuperTalk.app", ["NSMicrophoneUsageDescription": "x"]) == .chat)
        #expect(cat("com.example.gpt", "My GPT", "/Applications/My GPT.app") == .ai)
        #expect(cat("com.example.timeline", "Timeline", "/Applications/Timeline.app") == .other)
        #expect(cat("process.photoanalysisd", "photoanalysisd", "/usr/libexec/photoanalysisd") == .system)
        #expect(cat("process.zsh", "zsh", "/bin/zsh") == .developer)
        #expect(cat("process.foo", "foo", "/opt/homebrew/bin/foo") == .installedTool)
        #expect(cat("com.apple.XProtectFramework.XProtect", "XProtect", "/Library/Apple/System/Library/CoreServices/XProtect.app") == .security)
        #expect(AppCategory.fromLSCategoryType("public.app-category.puzzle-games") == .games)
    }

    @Test("Describes unfamiliar processes in plain language, including Electron helpers and path hints")
    func describesProcesses() {
        let d1 = ProcessCatalog.describe(bundleID: "process.WindowServer", name: "WindowServer", path: nil, category: .system, language: .korean)
        #expect(d1.contains("화면"))
        let d2 = ProcessCatalog.describe(bundleID: "process.Slack Helper (GPU)", name: "Slack Helper (GPU)", path: nil, category: .other, language: .korean)
        #expect(d2.contains("Slack") && d2.contains("GPU"))
        let d3 = ProcessCatalog.describe(bundleID: "process.weirdd", name: "weirdd", path: "/System/Library/PrivateFrameworks/X.framework/weirdd", category: .system, language: .korean)
        #expect(d3.contains("시스템 서비스"))
        let d4 = ProcessCatalog.describe(bundleID: "process.tool", name: "tool", path: "/opt/homebrew/bin/tool", category: .installedTool, language: .korean)
        #expect(d4.contains("설치"))
    }

    @Test("Process buckets fold the long tail and upsert additively into 10-minute rows")
    func processBucketsRoundTrip() throws {
        let db = try TelemetryDatabase(path: ":memory:")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var acc = ProcessBucketAccumulator(maxRowsPerFlush: 2)
        for i in 0..<4 {
            acc.add(AppSample(timestamp: t, bundleID: "process.p\(i)", appName: "p\(i)", bundlePath: nil, processCount: 1,
                              cpuPercent: Double(i), cpuTimeDeltaSeconds: 1, memoryBytes: 10, diskReadBytesDelta: 0,
                              diskWriteBytesDelta: 0, wakeupsDelta: 0, energyImpact: 1, estimatedPowerW: Double(i + 1),
                              estimatedEnergyWh: Double(i + 1) / 100))
        }
        let rows = acc.drain()
        #expect(rows.count == 3)
        #expect(rows.contains { $0.bundleID == ProcessBucketDelta.minorBundleID && abs($0.energyWh - 0.03) < 1e-9 })
        try db.upsertProcessBuckets(rows)
        try db.upsertProcessBuckets(rows)
        let sums = try db.fetchProcessBucketSummaries(from: t.addingTimeInterval(-60), to: t.addingTimeInterval(60), samplingIntervalSeconds: 4)
        let total = sums.reduce(0) { $0 + $1.totalEnergyWh }
        #expect(abs(total - 0.20) < 1e-9)
        #expect(sums.first?.bundleID == "process.p3")
        let series = try db.fetchProcessBucketSeries(bundleID: "process.p3", from: t.addingTimeInterval(-60), to: t.addingTimeInterval(60))
        #expect(series.count == 1)
    }

    @Test("Brightness notice only on battery at ≥ 75%")
    func brightnessEnergyRules() {
        #expect(BrightnessEnergyRule.isSignificant(brightness: 0.8, onBattery: true))
        #expect(!BrightnessEnergyRule.isSignificant(brightness: 0.8, onBattery: false))
        #expect(!BrightnessEnergyRule.isSignificant(brightness: 0.5, onBattery: true))
        #expect(!BrightnessEnergyRule.isSignificant(brightness: nil, onBattery: true))
    }

    @Test("Helpers with a bundle-ID-like name or a path inside an .app resolve to the parent app")
    func parentAppResolverMatchesHelpers() {
        let chrome = ParentAppMatch(bundleID: "com.google.Chrome", displayName: "Google Chrome", bundlePath: "/Applications/Google Chrome.app")
        let compresso = ParentAppMatch(bundleID: "com.compresso.app", displayName: "CompressO", bundlePath: "/Applications/CompressO.app")
        let catalog = [chrome, compresso]

        let byName = ParentAppResolver.match(name: "com.compresso", bundleID: "process.com.compresso", path: "/Users/me/Library/com.compresso", apps: catalog)
        #expect(byName?.displayName == "CompressO")
        #expect(byName?.helperTitle(in: .korean) == "CompressO의 보조 프로세스")

        let byPath = ParentAppResolver.match(
            name: "Google Chrome Helper",
            bundleID: "process.Google Chrome Helper",
            path: "/Applications/Google Chrome.app/Contents/Frameworks/X/Helpers/Google Chrome Helper",
            apps: catalog
        )
        #expect(byPath?.bundleID == "com.google.Chrome")

        let isTheApp = ParentAppResolver.match(name: "CompressO", bundleID: "com.compresso.app", path: "/Applications/CompressO.app", apps: catalog)
        #expect(isTheApp == nil)

        let appleHelper = ParentAppResolver.match(name: "com.apple.WebKit.WebContent", bundleID: "process.com.apple.WebKit.WebContent", path: nil, apps: catalog)
        #expect(appleHelper == nil)

        #expect(ParentAppResolver.looksLikeBundleID("com.compresso"))
        #expect(!ParentAppResolver.looksLikeBundleID("WindowServer"))
    }

    @Test("Paused intervals are cleanly excluded from A/B comparison metrics and time series")
    func comparisonExcludesPausedIntervals() throws {
        let db = try TelemetryDatabase(path: ":memory:")
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        var batch: [AppSample] = []
        // 6 samples at 0m, 10m, 20m, 30m, 40m, 50m (each 10m active = 600s, 3.0W -> 0.5Wh)
        for i in 0..<6 {
            let ts = start.addingTimeInterval(Double(i) * 600.0)
            batch.append(
                AppSample(
                    timestamp: ts,
                    bundleID: "com.example.Ardia",
                    appName: "Ardia",
                    bundlePath: "/Applications/Ardia.app",
                    processCount: 3,
                    cpuPercent: i >= 2 && i <= 3 ? 80.0 : 10.0,
                    cpuTimeDeltaSeconds: 60.0,
                    memoryBytes: 500_000_000,
                    diskReadBytesDelta: 0,
                    diskWriteBytesDelta: 0,
                    wakeupsDelta: 100,
                    energyImpact: 10.0,
                    estimatedPowerW: i >= 2 && i <= 3 ? 12.0 : 3.0,
                    estimatedEnergyWh: i >= 2 && i <= 3 ? 2.0 : 0.5,
                    usedHardwareEnergy: true
                )
            )
        }
        try db.insertAppSamples(batch)

        let end = start.addingTimeInterval(3600.0)
        let pauseStart = start.addingTimeInterval(1100.0).timeIntervalSince1970 // excludes i=2 (1200s) and i=3 (1800s)
        let pauseEnd = start.addingTimeInterval(1900.0).timeIntervalSince1970

        let metrics = try db.fetchAppComparisonMetrics(
            bundleID: "com.example.Ardia",
            fallbackName: "Ardia",
            fallbackPath: nil,
            from: start,
            to: end,
            excludedIntervals: [(start: pauseStart, end: pauseEnd)]
        )
        #expect(metrics.sampleCount == 4)
        #expect(abs(metrics.activeDurationSeconds - 2400.0) < 1.0)
        #expect(abs(metrics.avgPowerW - 3.0) < 0.01)
        #expect(abs(metrics.totalEnergyWh - 2.0) < 0.01)
        #expect(abs(metrics.periodAllAppsEnergyWh - 2.0) < 0.01)

        let series = try db.fetchAppTimeSeries(
            bundleID: "com.example.Ardia",
            from: start,
            to: end,
            maxPoints: 90,
            excludedIntervals: [(start: pauseStart, end: pauseEnd)]
        )
        #expect(series.count == 4)
    }
}
