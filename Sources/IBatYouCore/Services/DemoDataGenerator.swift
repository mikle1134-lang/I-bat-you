import Foundation

/// Generates realistic battery & per-app energy telemetry for live UI previews and `--demo` mode.
/// Always populates an in-memory database so real user telemetry is never polluted.
public enum DemoDataGenerator {
    /// Background / system / terminal processes, written the same way the live app does it:
    /// one hidden `system.exec.total` sample per tick + per-process 10-minute buckets.
    static func populateDemoSystemProcesses(_ db: TelemetryDatabase, start: Date, totalMinutes: Int) throws {
        let procs: [(id: String, name: String, path: String?, w: Double, cpu: Double, memMB: Double)] = [
            ("process.com.compresso", "com.compresso", "/Users/demo/Library/Application Support/CompressO/com.compresso", 2.0, 14.0, 220),
            ("process.com.google.Chrome.helper", "com.google.Chrome.helper", "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper", 0.18, 1.6, 140),
            ("process.WindowServer", "WindowServer", "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer", 0.95, 9.5, 410),
            ("process.mds_stores", "mds_stores", "/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Support/mds_stores", 0.42, 4.1, 120),
            ("process.intelligencetasksd", "intelligencetasksd", "/System/Library/PrivateFrameworks/IntelligencePlatformCore.framework/intelligencetasksd", 0.31, 2.8, 95),
            ("process.photoanalysisd", "photoanalysisd", "/usr/libexec/photoanalysisd", 0.27, 2.2, 260),
            ("process.node", "node", "/opt/homebrew/bin/node", 0.22, 2.0, 180),
            ("com.apple.controlcenter", "제어 센터", "/System/Library/CoreServices/ControlCenter.app", 0.12, 1.1, 70),
            ("process.corespotlightd", "corespotlightd", "/System/Library/Frameworks/CoreSpotlight.framework/corespotlightd", 0.09, 0.8, 40),
            ("process.searchpartyd", "searchpartyd", "/usr/libexec/searchpartyd", 0.05, 0.4, 30),
            ("process.zsh", "zsh", "/bin/zsh", 0.02, 0.2, 6),
            ("process.cfprefsd", "cfprefsd", "/usr/sbin/cfprefsd", 0.004, 0.05, 8)
        ]
        var acc = ProcessBucketAccumulator(maxRowsPerFlush: 40)
        var rollups: [AppSample] = []
        for step in 0...totalMinutes {
            let t = start.addingTimeInterval(Double(step) * 60.0)
            var sumW = 0.0
            for (i, p) in procs.enumerated() {
                let jitter = 1.0 + 0.3 * sin(Double(step + i * 5) * 0.4)
                let w = p.w * jitter
                sumW += w
                acc.add(AppSample(
                    timestamp: t, bundleID: p.id, appName: p.name, bundlePath: p.path, processCount: 1,
                    cpuPercent: p.cpu * jitter, cpuTimeDeltaSeconds: p.cpu * jitter * 0.6,
                    memoryBytes: UInt64(p.memMB * 1_048_576), diskReadBytesDelta: 0, diskWriteBytesDelta: 0,
                    wakeupsDelta: 30, energyImpact: p.cpu * jitter, estimatedPowerW: w,
                    estimatedEnergyWh: w * 60.0 / 3600.0, usedHardwareEnergy: true
                ))
            }
            rollups.append(AppSample(
                timestamp: t, bundleID: AppClassification.systemRollupBundleID, appName: AppClassification.systemRollupDisplayName,
                bundlePath: nil, processCount: procs.count, cpuPercent: 20, cpuTimeDeltaSeconds: 12,
                memoryBytes: 1_200 * 1_048_576, diskReadBytesDelta: 0, diskWriteBytesDelta: 0, wakeupsDelta: 300,
                energyImpact: 20, estimatedPowerW: sumW, estimatedEnergyWh: sumW * 60.0 / 3600.0, usedHardwareEnergy: true
            ))
        }
        try db.insertBatch(batteries: [], appSamples: rollups, processBuckets: acc.drain())
    }

    public static func populateDemoDatabase(_ db: TelemetryDatabase, now: Date = Date()) throws -> BatterySnapshot {
        let totalMinutes = 120
        let start = now.addingTimeInterval(-Double(totalMinutes) * 60)

        let apps: [(id: String, name: String, path: String, baseCPU: Double, baseMemMB: Double, basePowerW: Double, tracked: Bool)] = [
            ("com.google.Chrome", "Google Chrome", "/Applications/Google Chrome.app", 38.0, 2450, 5.8, true),
            ("com.microsoft.VSCode", "Visual Studio Code", "/Applications/Visual Studio Code.app", 24.0, 1680, 3.6, true),
            ("com.tinyspeck.slackmacgap", "Slack", "/Applications/Slack.app", 11.5, 920, 1.7, true),
            ("com.apple.Safari", "Safari", "/Applications/Safari.app", 9.0, 760, 1.3, false),
            ("com.spotify.client", "Spotify", "/Applications/Spotify.app", 5.5, 410, 0.8, false),
            ("process.com.compresso", "com.compresso", "/Users/demo/Library/Application Support/CompressO/com.compresso", 14.0, 220, 2.0, false),
            ("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app", 4.0, 180, 0.6, false)
        ]

        for app in apps where app.tracked {
            try db.upsertTrackedApp(
                TrackedApp(bundleID: app.id, displayName: app.name, bundlePath: app.path, addedAt: start)
            )
        }

        var latestBattery: BatterySnapshot?
        var appSamplesBatch: [AppSample] = []

        // 120 points (1 per minute) over the past 2 hours
        for step in 0...totalMinutes {
            let t = start.addingTimeInterval(Double(step) * 60.0)
            let progress = Double(step) / Double(totalMinutes)

            // Simulate realistic jagged, unsmoothed second-by-second power fluctuations & bursts
            let wave1 = sin(progress * .pi * 4.0) * 2.8
            let jagged = sin(Double(step) * 1.9) * 2.3 + cos(Double(step) * 3.7) * 1.6
            let burst = (step >= 62 && step <= 88) ? (11.5 * sin(Double(step - 62) / 26.0 * .pi) + (step.isMultiple(of: 3) ? 3.4 : -1.8)) : 0.0
            let systemPowerW = max(4.2, 10.6 + wave1 + jagged + burst)

            // Battery temperature responds to power load with subtle realistic sensor steps
            let tempC = 31.2 + (systemPowerW - 5.0) * 0.36 + sin(progress * .pi * 2.0) * 0.9

            // Plugged in for first 35 mins, then unplugged on battery
            let isPluggedIn = step < 35
            let isCharging = step < 32
            let chargePercent: Int
            if isPluggedIn {
                chargePercent = min(100, 74 + (step * 26) / 35)
            } else {
                chargePercent = max(48, 100 - ((step - 35) * 36) / 85)
            }

            let adapterPowerW = isPluggedIn ? (isCharging ? systemPowerW + 24.0 : systemPowerW) : 0.0
            let batteryPowerW = isCharging ? 24.0 : (isPluggedIn ? 0.0 : -systemPowerW)
            let voltageV = 11.85 + (Double(chargePercent) / 100.0) * 0.85
            let amperageA = batteryPowerW / voltageV

            let snap = BatterySnapshot(
                timestamp: t,
                chargePercent: chargePercent,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                cycleCount: 142,
                temperatureC: tempC,
                voltageV: voltageV,
                amperageA: amperageA,
                batteryPowerW: batteryPowerW,
                systemPowerW: systemPowerW,
                adapterPowerW: adapterPowerW,
                adapterMaxWatts: isPluggedIn ? 67 : nil,
                healthPercent: 95.8,
                currentCapacityMAh: Int(Double(chargePercent) * 50.8),
                maxCapacityMAh: 5080,
                designCapacityMAh: 5300,
                timeRemainingMinutes: isPluggedIn ? nil : 265
            )
            try db.insertBatterySample(snap)
            latestBattery = snap

            // Per-app samples for this minute (60s interval)
            for (idx, app) in apps.enumerated() {
                let jitter = 1.0 + 0.35 * sin(Double(step + idx * 7) * 0.35)
                let spikeBoost = (idx == 0 && step >= 62 && step <= 88) ? 2.1 : 1.0
                let cpu = max(0.2, app.baseCPU * jitter * spikeBoost)
                let memBytes = UInt64((app.baseMemMB * (0.92 + 0.14 * cos(Double(step + idx) * 0.12))) * 1024.0 * 1024.0)
                let powerW = max(0.05, app.basePowerW * jitter * spikeBoost)
                let energyWh = (powerW * 60.0) / 3600.0

                appSamplesBatch.append(
                    AppSample(
                        timestamp: t,
                        bundleID: app.id,
                        appName: app.name,
                        bundlePath: app.path,
                        processCount: idx == 0 ? 18 : (idx == 1 ? 9 : 4),
                        cpuPercent: cpu,
                        cpuTimeDeltaSeconds: (cpu / 100.0) * 60.0,
                        memoryBytes: memBytes,
                        diskReadBytesDelta: UInt64(180_000 * (idx + 1)),
                        diskWriteBytesDelta: UInt64(95_000 * (idx + 1)),
                        wakeupsDelta: UInt64(450 * jitter),
                        energyImpact: cpu * 1.12,
                        estimatedPowerW: powerW,
                        estimatedEnergyWh: energyWh,
                        usedHardwareEnergy: true
                    )
                )
            }
        }

        try db.insertAppSamples(appSamplesBatch)
        try populateDemoSystemProcesses(db, start: start, totalMinutes: totalMinutes)

        // Also seed a multi-day A/B Browser Experiment history:
        //   Days -4 .. -2 (Chrome-only period, ~12 hours of active browsing across 2 days)
        //   Days -2 .. -0.2 (Safari-only period, ~12 hours of active browsing across 2 days)
        var multiDayBatch: [AppSample] = []
        let periodAStart = now.addingTimeInterval(-4 * 86_400)
        for i in 0..<72 {
            // Each sample represents a 10-minute active slice -> 72 * 10m = 12 hours active!
            let t = periodAStart.addingTimeInterval(Double(i) * 1800.0)
            let wave = 1.0 + 0.28 * sin(Double(i) * 0.6)
            let powerW = 5.4 * wave
            let cpu = 36.5 * wave
            let mem = UInt64((2380.0 + 220.0 * cos(Double(i) * 0.3)) * 1024.0 * 1024.0)
            multiDayBatch.append(
                AppSample(
                    timestamp: t,
                    bundleID: "com.google.Chrome",
                    appName: "Google Chrome",
                    bundlePath: "/Applications/Google Chrome.app",
                    processCount: 18,
                    cpuPercent: cpu,
                    cpuTimeDeltaSeconds: (cpu / 100.0) * 600.0,
                    memoryBytes: mem,
                    diskReadBytesDelta: 4_200_000,
                    diskWriteBytesDelta: 2_800_000,
                    wakeupsDelta: 900,
                    energyImpact: cpu * 1.15,
                    estimatedPowerW: powerW,
                    estimatedEnergyWh: (powerW * 600.0) / 3600.0,
                    usedHardwareEnergy: true
                )
            )
            multiDayBatch.append(
                AppSample(
                    timestamp: t,
                    bundleID: AppClassification.systemRollupBundleID,
                    appName: AppClassification.systemRollupDisplayName,
                    bundlePath: nil,
                    processCount: 40,
                    cpuPercent: 8.0,
                    cpuTimeDeltaSeconds: 48.0,
                    memoryBytes: 600 * 1024 * 1024,
                    diskReadBytesDelta: 500_000,
                    diskWriteBytesDelta: 300_000,
                    wakeupsDelta: 200,
                    energyImpact: 9.0,
                    estimatedPowerW: 2.1,
                    estimatedEnergyWh: (2.1 * 600.0) / 3600.0,
                    usedHardwareEnergy: true
                )
            )
        }

        let periodBStart = now.addingTimeInterval(-2 * 86_400)
        for i in 0..<72 {
            // Safari-only period across the next 2 days (~12 hours active, much leaner!)
            let t = periodBStart.addingTimeInterval(Double(i) * 1650.0)
            guard t < start else { break }
            let wave = 1.0 + 0.24 * sin(Double(i + 3) * 0.55)
            let powerW = 2.85 * wave
            let cpu = 15.8 * wave
            let mem = UInt64((1120.0 + 130.0 * cos(Double(i) * 0.25)) * 1024.0 * 1024.0)
            multiDayBatch.append(
                AppSample(
                    timestamp: t,
                    bundleID: "com.apple.Safari",
                    appName: "Safari",
                    bundlePath: "/Applications/Safari.app",
                    processCount: 7,
                    cpuPercent: cpu,
                    cpuTimeDeltaSeconds: (cpu / 100.0) * 600.0,
                    memoryBytes: mem,
                    diskReadBytesDelta: 1_800_000,
                    diskWriteBytesDelta: 950_000,
                    wakeupsDelta: 320,
                    energyImpact: cpu * 1.08,
                    estimatedPowerW: powerW,
                    estimatedEnergyWh: (powerW * 600.0) / 3600.0,
                    usedHardwareEnergy: true
                )
            )
            multiDayBatch.append(
                AppSample(
                    timestamp: t,
                    bundleID: AppClassification.systemRollupBundleID,
                    appName: AppClassification.systemRollupDisplayName,
                    bundlePath: nil,
                    processCount: 40,
                    cpuPercent: 7.5,
                    cpuTimeDeltaSeconds: 45.0,
                    memoryBytes: 580 * 1024 * 1024,
                    diskReadBytesDelta: 450_000,
                    diskWriteBytesDelta: 250_000,
                    wakeupsDelta: 180,
                    energyImpact: 8.5,
                    estimatedPowerW: 2.0,
                    estimatedEnergyWh: (2.0 * 600.0) / 3600.0,
                    usedHardwareEnergy: true
                )
            )
        }
        try db.insertAppSamples(multiDayBatch)

        return latestBattery ?? BatterySnapshot(
            chargePercent: 64,
            isCharging: false,
            isPluggedIn: false,
            cycleCount: 142,
            temperatureC: 35.4,
            voltageV: 12.2,
            amperageA: -1.1,
            batteryPowerW: -13.4,
            systemPowerW: 13.4,
            adapterPowerW: 0,
            healthPercent: 95.8,
            currentCapacityMAh: 3250,
            maxCapacityMAh: 5080,
            designCapacityMAh: 5300
        )
    }
}
