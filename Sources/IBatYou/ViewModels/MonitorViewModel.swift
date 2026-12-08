import AppKit
import Foundation
import IBatYouCore
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import UserNotifications

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case wattsAndPercent = "전력 + 잔량"
    case wattsAndTemp = "전력 + 온도"
    case percentOnly = "잔량만"
    case iconOnly = "아이콘만"

    public var id: String { rawValue }

    public func title(in language: AppLanguage) -> String {
        guard language == .english else { return rawValue }
        switch self {
        case .wattsAndPercent: return "Watts + %"
        case .wattsAndTemp: return "Watts + Temp"
        case .percentOnly: return "% Only"
        case .iconOnly: return "Icon Only"
        }
    }

    /// True when the menu bar text already displays the numeric battery percentage.
    public var showsBatteryPercentInMenuBar: Bool {
        switch self {
        case .wattsAndPercent, .percentOnly: return true
        case .wattsAndTemp, .iconOnly: return false
        }
    }

    /// True when the menu bar displays live wattage/temperature requiring 5s background refreshes.
    public var showsLiveWattsInMenuBar: Bool {
        switch self {
        case .wattsAndPercent, .wattsAndTemp: return true
        case .percentOnly, .iconOnly: return false
        }
    }
}

/// Off-MainActor telemetry worker so IOKit, `libproc`, and SQLite writes/queries NEVER block UI or scrolling.
private actor TelemetryWorker {
    let batteryReader = BatteryReader()
    let processCollector = ProcessEnergyCollector()
    let database: TelemetryDatabase?
    let categoryResolver = AppCategoryResolver()
    let brightnessReader = DisplayBrightnessReader(minInterval: 20)
    private var processBuckets = ProcessBucketAccumulator(maxRowsPerFlush: 40)

    private var pendingBatteries: [BatterySnapshot] = []
    private var pendingAppSamples: [AppSample] = []
    private var lastFlushUptime: TimeInterval = ProcessInfo.processInfo.systemUptime

    init(database: TelemetryDatabase?) {
        self.database = database
        pendingBatteries.reserveCapacity(16)
        pendingAppSamples.reserveCapacity(128)
    }

    func flushPendingWrites() {
        guard !pendingBatteries.isEmpty || !pendingAppSamples.isEmpty || !processBuckets.isEmpty else { return }
        let buckets = processBuckets.drain()
        try? database?.insertBatch(batteries: pendingBatteries, appSamples: pendingAppSamples, processBuckets: buckets)
        pendingBatteries.removeAll(keepingCapacity: true)
        pendingAppSamples.removeAll(keepingCapacity: true)
        lastFlushUptime = ProcessInfo.processInfo.systemUptime
    }

    func discardPendingWrites() {
        _ = processBuckets.drain()
        pendingBatteries.removeAll(keepingCapacity: true)
        pendingAppSamples.removeAll(keepingCapacity: true)
        lastFlushUptime = ProcessInfo.processInfo.systemUptime
    }

    func resetAfterSleep() {
        processCollector.resetBaselineAfterSleep()
    }

    /// Ultra-lightweight battery-only read for `IOPSNotificationCreateRunLoopSource` plug/unplug events:
    /// skips process scanning, SQLite writes, and SELECT queries entirely.
    func sampleBatteryOnly(now: Date = Date()) -> BatterySnapshot? {
        batteryReader.readCurrentSnapshot(now: now, allowCachedGasGauge: false)
    }

    func sampleAndPersist(
        trackedIDs: Set<String>,
        includeProcesses: Bool,
        flushImmediately: Bool,
        computeLiveTopApps: Bool,
        now: Date = Date()
    ) -> (battery: BatterySnapshot?, liveTopApps: [AppSample]?) {
        let battery = batteryReader.readCurrentSnapshot(now: now, allowCachedGasGauge: !flushImmediately)
        if let battery {
            pendingBatteries.append(battery)
        }

        let uptime = ProcessInfo.processInfo.systemUptime
        guard includeProcesses else {
            if flushImmediately || pendingBatteries.count >= 12 || (uptime - lastFlushUptime) >= 60.0 {
                flushPendingWrites()
            }
            return (battery, nil)
        }

        let sysW = battery?.systemPowerW ?? 0.0
        let appSamples = processCollector.sample(systemPowerW: sysW, now: now)

        // Roll up all untracked non-user-facing processes (`exec`, daemons, XPCs, AppEx, Terminal)
        // into ONE single `system.exec.total` sample! Cuts SQLite row writes by ~80% while preserving 100% of Watts!
        var primarySamples: [AppSample] = []
        primarySamples.reserveCapacity(16)
        var sysProcCount = 0
        var sysCPUPercent = 0.0
        var sysCPUTimeDelta = 0.0
        var sysMemBytes: UInt64 = 0
        var sysDiskRead: UInt64 = 0
        var sysDiskWrite: UInt64 = 0
        var sysWakeups: UInt64 = 0
        var sysImpact = 0.0
        var sysPowerW = 0.0
        var sysEnergyWh = 0.0
        var sysUsedHW = false

        for s in appSamples {
            let isTracked = trackedIDs.contains(s.bundleID)
            if isTracked || AppClassification.isPrimaryUserApplication(bundleID: s.bundleID, bundlePath: s.bundlePath) {
                if isTracked || s.cpuPercent >= 0.04 || s.estimatedPowerW >= 0.01 || s.memoryBytes >= 30 * 1024 * 1024 {
                    primarySamples.append(s)
                }
            } else {
                // Per-process detail for the ranking (10-minute buckets, written with the next batch).
                processBuckets.add(s)
                sysProcCount += s.processCount
                sysCPUPercent += s.cpuPercent
                sysCPUTimeDelta += s.cpuTimeDeltaSeconds
                sysMemBytes &+= s.memoryBytes
                sysDiskRead &+= s.diskReadBytesDelta
                sysDiskWrite &+= s.diskWriteBytesDelta
                sysWakeups &+= s.wakeupsDelta
                sysImpact += s.energyImpact
                sysPowerW += s.estimatedPowerW
                sysEnergyWh += s.estimatedEnergyWh
                sysUsedHW = sysUsedHW || s.usedHardwareEnergy
            }
        }

        pendingAppSamples.append(contentsOf: primarySamples)
        if sysProcCount > 0 {
            pendingAppSamples.append(
                AppSample(
                    timestamp: now,
                    bundleID: AppClassification.systemRollupBundleID,
                    appName: AppClassification.systemRollupDisplayName,
                    bundlePath: nil,
                    processCount: sysProcCount,
                    cpuPercent: sysCPUPercent,
                    cpuTimeDeltaSeconds: sysCPUTimeDelta,
                    memoryBytes: sysMemBytes,
                    diskReadBytesDelta: sysDiskRead,
                    diskWriteBytesDelta: sysDiskWrite,
                    wakeupsDelta: sysWakeups,
                    energyImpact: sysImpact,
                    estimatedPowerW: sysPowerW,
                    estimatedEnergyWh: sysEnergyWh,
                    usedHardwareEnergy: sysUsedHW
                )
            )
        }

        if flushImmediately || pendingBatteries.count >= 12 || (uptime - lastFlushUptime) >= 60.0 {
            flushPendingWrites()
        }

        guard computeLiveTopApps else {
            return (battery, nil)
        }

        let top = primarySamples
            .filter { $0.estimatedPowerW > 0.01 || $0.cpuPercent > 0.1 }
            .sorted { lhs, rhs in
                if abs(lhs.estimatedPowerW - rhs.estimatedPowerW) > 0.01 {
                    return lhs.estimatedPowerW > rhs.estimatedPowerW
                }
                return lhs.cpuPercent > rhs.cpuPercent
            }

        return (battery, Array(top.prefix(6)))
    }

    /// Built-in display brightness (0...1), cached ≥20 s inside the reader. Only called while the
    /// App Energy screen is visible.
    func readDisplayBrightness() -> Double? {
        brightnessReader.read()
    }

    /// Resolves categories off the main actor (first sight reads the app's Info.plist; then cached).
    func resolveCategories(for rows: [AppPeriodSummary]) -> [String: AppCategoryInfo] {
        var out: [String: AppCategoryInfo] = [:]
        out.reserveCapacity(rows.count)
        for r in rows {
            out[r.bundleID] = categoryResolver.resolve(bundleID: r.bundleID, name: r.appName, bundlePath: r.bundlePath)
        }
        return out
    }

    /// Replaces the hidden `system.exec.total` rollup with one row per background / system / terminal
    /// process (from `process_buckets`), interleaved with apps by energy. Bucket rows are rescaled so
    /// their sum matches the exact rollup energy of the range; pre-v1.3 history with no breakdown shows
    /// up as one "이전 기록" row.
    static func expandProcessRows(
        raw: [AppPeriodSummary],
        buckets: [AppPeriodSummary]
    ) -> (rows: [AppPeriodSummary], totalWh: Double, bucketBackedIDs: Set<String>) {
        var rows: [AppPeriodSummary] = []
        var rollupWh = 0.0
        var rollupRow: AppPeriodSummary?
        var seen = Set<String>()
        for item in raw {
            if item.bundleID == AppClassification.systemRollupBundleID {
                rollupWh += item.totalEnergyWh
                rollupRow = item
            } else {
                rows.append(item)
                seen.insert(item.bundleID)
            }
        }
        let totalWh = raw.reduce(0.0) { $0 + $1.totalEnergyWh }
        let bucketWh = buckets.reduce(0.0) { $0 + $1.totalEnergyWh }
        var scale = 1.0
        var legacyWh = 0.0
        if rollupWh > 0 {
            if bucketWh >= rollupWh * 0.5 {
                scale = rollupWh / max(bucketWh, 1e-9)
            } else {
                legacyWh = rollupWh - bucketWh
            }
        }
        var backed = Set<String>()
        for b in buckets where !seen.contains(b.bundleID) {
            backed.insert(b.bundleID)
            rows.append(scale == 1.0 ? b : b.scaledEnergy(by: scale))
        }
        if legacyWh > 1e-6, let r = rollupRow {
            rows.append(
                AppPeriodSummary(
                    bundleID: ProcessBucketDelta.legacyBundleID,
                    appName: "이전 기록 (프로세스 구분 없음)",
                    bundlePath: nil, isTracked: false,
                    sampleCount: r.sampleCount, activeDurationSeconds: r.activeDurationSeconds,
                    avgCPUPercent: r.avgCPUPercent, peakCPUPercent: r.peakCPUPercent,
                    totalCPUTimeSeconds: r.totalCPUTimeSeconds, avgMemoryBytes: r.avgMemoryBytes,
                    peakMemoryBytes: r.peakMemoryBytes, totalDiskReadBytes: r.totalDiskReadBytes,
                    totalDiskWriteBytes: r.totalDiskWriteBytes, totalWakeups: r.totalWakeups,
                    avgEnergyImpact: r.avgEnergyImpact, totalEnergyImpact: r.totalEnergyImpact,
                    avgPowerW: r.avgPowerW * (legacyWh / max(rollupWh, 1e-9)), peakPowerW: r.peakPowerW,
                    totalEnergyWh: legacyWh
                )
            )
        }
        rows.sort { $0.totalEnergyWh > $1.totalEnergyWh }
        return (rows, totalWh, backed)
    }

    func fetchPopoverSparkline(now: Date = Date()) -> [BatterySnapshot] {
        flushPendingWrites()
        guard let database else { return [] }
        return (try? database.fetchBatteryHistory(from: now.addingTimeInterval(-15 * 60), to: now, maxPoints: 240)) ?? []
    }

    /// Reads the exact active (running) duration for the active A/B experiment slot from SQLite,
    /// matching the Dashboard's `AppComparisonView` duration 1:1 (excluding Mac sleep / closed / paused time).
    func fetchActiveExperimentDuration(
        bundleID: String,
        from start: Date,
        to end: Date,
        defaultInterval: Double,
        excludedIntervals: [(start: Double, end: Double)] = []
    ) -> Double? {
        guard let database, !bundleID.isEmpty else { return nil }
        return (try? database.fetchAppComparisonMetrics(
            bundleID: bundleID,
            fallbackName: bundleID,
            fallbackPath: nil,
            from: start,
            to: end,
            defaultIntervalSeconds: defaultInterval,
            excludedIntervals: excludedIntervals
        ))?.activeDurationSeconds
    }

    /// Merges any non-primary (`exec` / daemon / Terminal / system) rows in `[AppPeriodSummary]`
    /// into a single `터미널 · exec · 시스템 합계` entry placed cleanly at the very bottom!
    static func groupNonPrimarySummariesAtBottom(_ raw: [AppPeriodSummary], includeSystemRollupRow: Bool) -> (rows: [AppPeriodSummary], totalWh: Double) {
        var primary: [AppPeriodSummary] = []
        var backgroundItems: [AppPeriodSummary] = []

        for item in raw {
            if item.isTracked || AppClassification.isPrimaryUserApplication(bundleID: item.bundleID, bundlePath: item.bundlePath) {
                primary.append(item)
            } else {
                backgroundItems.append(item)
            }
        }

        primary.sort { $0.totalEnergyWh > $1.totalEnergyWh }
        let totalWh = raw.reduce(0.0) { $0 + $1.totalEnergyWh }

        if includeSystemRollupRow, !backgroundItems.isEmpty {
            let maxSamples = backgroundItems.map(\.sampleCount).max() ?? 0
            let maxActiveSec = backgroundItems.map(\.activeDurationSeconds).max() ?? 0
            let totalBackgroundWh = backgroundItems.reduce(0.0) { $0 + $1.totalEnergyWh }
            let avgPower: Double
            if maxActiveSec > 0 {
                avgPower = (totalBackgroundWh * 3600.0) / maxActiveSec
            } else {
                avgPower = backgroundItems.reduce(0.0) { $0 + $1.avgPowerW }
            }

            let rollup = AppPeriodSummary(
                bundleID: AppClassification.systemRollupBundleID,
                appName: AppClassification.systemRollupDisplayName,
                bundlePath: nil,
                isTracked: false,
                sampleCount: maxSamples,
                activeDurationSeconds: maxActiveSec,
                avgCPUPercent: backgroundItems.reduce(0.0) { $0 + $1.avgCPUPercent },
                peakCPUPercent: backgroundItems.map(\.peakCPUPercent).max() ?? 0,
                totalCPUTimeSeconds: backgroundItems.reduce(0.0) { $0 + $1.totalCPUTimeSeconds },
                avgMemoryBytes: backgroundItems.reduce(UInt64(0)) { $0 &+ $1.avgMemoryBytes },
                peakMemoryBytes: backgroundItems.reduce(UInt64(0)) { $0 &+ $1.peakMemoryBytes },
                totalDiskReadBytes: backgroundItems.reduce(UInt64(0)) { $0 &+ $1.totalDiskReadBytes },
                totalDiskWriteBytes: backgroundItems.reduce(UInt64(0)) { $0 &+ $1.totalDiskWriteBytes },
                totalWakeups: backgroundItems.reduce(UInt64(0)) { $0 &+ $1.totalWakeups },
                avgEnergyImpact: backgroundItems.reduce(0.0) { $0 + $1.avgEnergyImpact },
                totalEnergyImpact: backgroundItems.reduce(0.0) { $0 + $1.totalEnergyImpact },
                avgPowerW: avgPower,
                peakPowerW: backgroundItems.map(\.peakPowerW).max() ?? avgPower,
                totalEnergyWh: totalBackgroundWh
            )
            primary.append(rollup) // Always pinned at the very bottom!
        }

        return (primary, totalWh)
    }

    func fetchOverviewData(interval: DateInterval, samplingInterval: Double) -> (history: [BatterySnapshot], topApps: [AppPeriodSummary], totalEnergyWh: Double, dbSize: String) {
        flushPendingWrites()
        guard let database else { return ([], [], 0, "0 KB") }
        let history = (try? database.fetchBatteryHistory(from: interval.start, to: interval.end, maxPoints: 540)) ?? []
        let rawApps = (try? database.fetchAppSummaries(
            from: interval.start,
            to: interval.end,
            onlyTracked: false,
            samplingIntervalSeconds: samplingInterval
        )) ?? []
        let grouped = Self.groupNonPrimarySummariesAtBottom(rawApps, includeSystemRollupRow: false)
        let size = MetricFormatter.formatBytes(database.databaseFileSizeBytes())
        return (history, Array(grouped.rows.prefix(5)), grouped.totalWh, size)
    }

    func fetchAppInspectorData(
        interval: DateInterval,
        onlyTracked: Bool,
        selectedBundleID: String?,
        samplingInterval: Double
    ) -> (summaries: [AppPeriodSummary], totalAllAppsWh: Double, resolvedSelectedID: String?, series: [AppSample], dbSize: String, categories: [String: AppCategoryInfo], bucketBackedIDs: Set<String>) {
        flushPendingWrites()
        guard let database else { return ([], 0, nil, [], "0 KB", [:], []) }
        let allRangeSummaries = (try? database.fetchAppSummaries(
            from: interval.start,
            to: interval.end,
            onlyTracked: false,
            samplingIntervalSeconds: samplingInterval
        )) ?? []
        let buckets = (try? database.fetchProcessBucketSummaries(
            from: interval.start,
            to: interval.end,
            samplingIntervalSeconds: samplingInterval
        )) ?? []
        let grouped = Self.expandProcessRows(raw: allRangeSummaries, buckets: buckets)

        let summaries: [AppPeriodSummary]
        if onlyTracked {
            summaries = (try? database.fetchAppSummaries(
                from: interval.start,
                to: interval.end,
                onlyTracked: true,
                samplingIntervalSeconds: samplingInterval
            )) ?? []
        } else {
            summaries = grouped.rows
        }

        let resolvedID: String?
        if let sel = selectedBundleID, summaries.contains(where: { $0.bundleID == sel }) {
            resolvedID = sel
        } else {
            resolvedID = summaries.first?.bundleID
        }

        let series: [AppSample]
        if let resolvedID {
            series = Self.series(database: database, bundleID: resolvedID, interval: interval,
                                 fromBuckets: grouped.bucketBackedIDs.contains(resolvedID))
        } else {
            series = []
        }

        let size = MetricFormatter.formatBytes(database.databaseFileSizeBytes())
        let categories = resolveCategories(for: summaries)
        return (summaries, grouped.totalWh, resolvedID, series, size, categories, grouped.bucketBackedIDs)
    }

    private static func series(database: TelemetryDatabase, bundleID: String, interval: DateInterval, fromBuckets: Bool) -> [AppSample] {
        if fromBuckets {
            return (try? database.fetchProcessBucketSeries(bundleID: bundleID, from: interval.start, to: interval.end)) ?? []
        }
        let id = bundleID == ProcessBucketDelta.legacyBundleID ? AppClassification.systemRollupBundleID : bundleID
        return (try? database.fetchAppTimeSeries(bundleID: id, from: interval.start, to: interval.end, maxPoints: 240)) ?? []
    }

    func fetchSeriesOnly(bundleID: String, interval: DateInterval, fromBuckets: Bool) -> [AppSample] {
        flushPendingWrites()
        guard let database else { return [] }
        return Self.series(database: database, bundleID: bundleID, interval: interval, fromBuckets: fromBuckets)
    }

    func discoverApps() -> [RunningAppInfo] {
        processCollector.discoverRunningApps()
    }

    func fetchComparisonData(
        appA: (bundleID: String, name: String, path: String?),
        intervalA: DateInterval,
        excludedA: [(start: Double, end: Double)] = [],
        appB: (bundleID: String, name: String, path: String?),
        intervalB: DateInterval,
        excludedB: [(start: Double, end: Double)] = [],
        defaultIntervalSeconds: Double
    ) -> (
        candidates: [RunningAppInfo],
        metricsA: AppComparisonMetrics,
        metricsB: AppComparisonMetrics,
        overlayPoints: [NormalizedComparisonPoint],
        dbSize: String
    ) {
        flushPendingWrites()
        let running = processCollector.discoverRunningApps()
        guard let database else {
            let emptyA = AppComparisonMetrics(
                bundleID: appA.bundleID, appName: appA.name, bundlePath: appA.path,
                periodStart: intervalA.start, periodEnd: intervalA.end,
                sampleCount: 0, activeDurationSeconds: 0, avgCPUPercent: 0, peakCPUPercent: 0,
                totalCPUTimeSeconds: 0, avgMemoryBytes: 0, peakMemoryBytes: 0,
                totalDiskReadBytes: 0, totalDiskWriteBytes: 0, avgEnergyImpact: 0,
                avgPowerW: 0, peakPowerW: 0, totalEnergyWh: 0, periodAllAppsEnergyWh: 0
            )
            let emptyB = AppComparisonMetrics(
                bundleID: appB.bundleID, appName: appB.name, bundlePath: appB.path,
                periodStart: intervalB.start, periodEnd: intervalB.end,
                sampleCount: 0, activeDurationSeconds: 0, avgCPUPercent: 0, peakCPUPercent: 0,
                totalCPUTimeSeconds: 0, avgMemoryBytes: 0, peakMemoryBytes: 0,
                totalDiskReadBytes: 0, totalDiskWriteBytes: 0, avgEnergyImpact: 0,
                avgPowerW: 0, peakPowerW: 0, totalEnergyWh: 0, periodAllAppsEnergyWh: 0
            )
            return (running, emptyA, emptyB, [], "0 KB")
        }

        let recorded = (try? database.fetchDistinctRecordedUserApps()) ?? []
        let tracked = (try? database.fetchTrackedApps()) ?? []

        // Merge recorded + tracked + currently running apps without duplicates so quit apps from days ago remain selectable!
        var seen = Set<String>()
        var merged: [RunningAppInfo] = []
        let runningIDs = Set(running.map(\.bundleID))

        for item in recorded where !item.bundleID.isEmpty && seen.insert(item.bundleID).inserted {
            merged.append(
                RunningAppInfo(
                    bundleID: item.bundleID,
                    displayName: item.displayName,
                    bundlePath: item.bundlePath,
                    isRunning: runningIDs.contains(item.bundleID)
                )
            )
        }
        for t in tracked where !t.bundleID.isEmpty && seen.insert(t.bundleID).inserted {
            merged.append(
                RunningAppInfo(
                    bundleID: t.bundleID,
                    displayName: t.displayName,
                    bundlePath: t.bundlePath,
                    isRunning: runningIDs.contains(t.bundleID)
                )
            )
        }
        for r in running where !r.bundleID.isEmpty && seen.insert(r.bundleID).inserted {
            merged.append(r)
        }

        let metricsA = (try? database.fetchAppComparisonMetrics(
            bundleID: appA.bundleID,
            fallbackName: appA.name,
            fallbackPath: appA.path,
            from: intervalA.start,
            to: intervalA.end,
            defaultIntervalSeconds: defaultIntervalSeconds,
            excludedIntervals: excludedA
        )) ?? AppComparisonMetrics(
            bundleID: appA.bundleID, appName: appA.name, bundlePath: appA.path,
            periodStart: intervalA.start, periodEnd: intervalA.end,
            sampleCount: 0, activeDurationSeconds: 0, avgCPUPercent: 0, peakCPUPercent: 0,
            totalCPUTimeSeconds: 0, avgMemoryBytes: 0, peakMemoryBytes: 0,
            totalDiskReadBytes: 0, totalDiskWriteBytes: 0, avgEnergyImpact: 0,
            avgPowerW: 0, peakPowerW: 0, totalEnergyWh: 0, periodAllAppsEnergyWh: 0
        )

        let metricsB = (try? database.fetchAppComparisonMetrics(
            bundleID: appB.bundleID,
            fallbackName: appB.name,
            fallbackPath: appB.path,
            from: intervalB.start,
            to: intervalB.end,
            defaultIntervalSeconds: defaultIntervalSeconds,
            excludedIntervals: excludedB
        )) ?? AppComparisonMetrics(
            bundleID: appB.bundleID, appName: appB.name, bundlePath: appB.path,
            periodStart: intervalB.start, periodEnd: intervalB.end,
            sampleCount: 0, activeDurationSeconds: 0, avgCPUPercent: 0, peakCPUPercent: 0,
            totalCPUTimeSeconds: 0, avgMemoryBytes: 0, peakMemoryBytes: 0,
            totalDiskReadBytes: 0, totalDiskWriteBytes: 0, avgEnergyImpact: 0,
            avgPowerW: 0, peakPowerW: 0, totalEnergyWh: 0, periodAllAppsEnergyWh: 0
        )

        let seriesA = appA.bundleID.isEmpty ? [] : ((try? database.fetchAppTimeSeries(
            bundleID: appA.bundleID,
            from: intervalA.start,
            to: intervalA.end,
            maxPoints: 90,
            excludedIntervals: excludedA
        )) ?? [])

        let seriesB = appB.bundleID.isEmpty ? [] : ((try? database.fetchAppTimeSeries(
            bundleID: appB.bundleID,
            from: intervalB.start,
            to: intervalB.end,
            maxPoints: 90,
            excludedIntervals: excludedB
        )) ?? [])

        let overlay = Self.buildNormalizedOverlay(seriesA: seriesA, seriesB: seriesB)
        let size = MetricFormatter.formatBytes(database.databaseFileSizeBytes())
        return (merged, metricsA, metricsB, overlay, size)
    }

    static func buildNormalizedOverlay(seriesA: [AppSample], seriesB: [AppSample]) -> [NormalizedComparisonPoint] {
        var points: [NormalizedComparisonPoint] = []
        points.reserveCapacity(seriesA.count + seriesB.count)
        var nextID = 0

        if seriesA.count >= 2 {
            let denom = Double(seriesA.count - 1)
            for (idx, s) in seriesA.enumerated() {
                points.append(
                    NormalizedComparisonPoint(
                        id: nextID,
                        side: "A",
                        progressPercent: (Double(idx) / denom) * 100.0,
                        powerW: s.estimatedPowerW,
                        cpuPercent: s.cpuPercent,
                        memoryMB: s.memoryMB
                    )
                )
                nextID += 1
            }
        }

        if seriesB.count >= 2 {
            let denom = Double(seriesB.count - 1)
            for (idx, s) in seriesB.enumerated() {
                points.append(
                    NormalizedComparisonPoint(
                        id: nextID,
                        side: "B",
                        progressPercent: (Double(idx) / denom) * 100.0,
                        powerW: s.estimatedPowerW,
                        cpuPercent: s.cpuPercent,
                        memoryMB: s.memoryMB
                    )
                )
                nextID += 1
            }
        }

        return points
    }
}

@MainActor
@Observable
public final class MonitorViewModel {
    // Live telemetry
    public var currentBattery: BatterySnapshot?
    public var recentBatterySamples: [BatterySnapshot] = []
    public var liveTopApps: [AppSample] = []
    /// Built-in display brightness 0...1 (nil = unknown / no built-in display). Updated only while popover or App Energy screen is visible.
    public var displayBrightness: Double?
    public var showHighBrightnessNotice: Bool {
        BrightnessEnergyRule.isSignificant(
            brightness: displayBrightness,
            onBattery: !(currentBattery?.isPluggedIn ?? true)
        )
    }
    /// Auto-detected categories per bundle ID for the current ranking.
    public var appCategories: [String: AppCategoryInfo] = [:]
    /// User-chosen category overrides (bundle ID → category), persisted in UserDefaults.
    public var categoryOverrides: [String: AppCategory] = [:]
    @ObservationIgnored private var bucketBackedIDs: Set<String> = []

    // Event-driven hook for NSStatusItem (replaces separate 1.5s RunLoop timer!)
    @ObservationIgnored public var onMenuBarUpdate: (() -> Void)?
    @ObservationIgnored private var cachedTrackedIDs: Set<String> = []
    @ObservationIgnored private var latestSilentBattery: BatterySnapshot?
    @ObservationIgnored private var latestSilentTopApps: [AppSample]?

    // Visibility state for ultra-low background battery consumption
    public var isPopoverVisible: Bool = false {
        didSet {
            guard isPopoverVisible != oldValue else { return }
            if isPopoverVisible {
                syncSilentTelemetryToObservable()
                refreshVisibleUIImmediately()
            } else {
                releaseUIDataIfHidden()
            }
            if isMonitoring { startMonitoringLoop() }
        }
    }
    public var isDashboardVisible: Bool = false {
        didSet {
            guard isDashboardVisible != oldValue else { return }
            if isDashboardVisible {
                syncSilentTelemetryToObservable()
                refreshVisibleUIImmediately()
            } else {
                releaseUIDataIfHidden()
            }
            if isMonitoring { startMonitoringLoop() }
        }
    }

    /// True while every built-in display is asleep (menu bar invisible) — background polling slows to 30 s.
    @ObservationIgnored public var isDisplayAsleep: Bool = false
    @ObservationIgnored private var lastProcessSampleUptime: TimeInterval = 0

    /// Frees chart/ranking arrays and icon bitmaps once both the popover and dashboard are closed.
    /// Everything is re-queried from SQLite the next time a window opens, so nothing is lost.
    private func releaseUIDataIfHidden() {
        guard !isDemoMode, !isAnyUIVisible else { return }
        recentBatterySamples = []
        liveTopApps = []
        // Keep `latestSilentTopApps` (just 3 tiny structs, <1 KB) so reopening the popover
        // renders the top-3 rows on frame 1 with zero empty flash or height jump!
        batteryHistory = []
        overviewTopApps = []
        appSummaries = []
        selectedAppSeries = []
        runningAppCandidates = []
        comparisonCandidates = []
        comparisonOverlayPoints = []
        iconCache.removeAll()
    }
    public var activeSectionName: String = "overview" {
        didSet {
            if activeSectionName != oldValue && isDashboardVisible {
                refreshVisibleUIImmediately()
            }
        }
    }

    // Independent time range for Overview (Power & Temperature charts)
    public var overviewRange: TimeRangePreset = .last1Hour {
        didSet { refreshOverviewAnalytics() }
    }
    public var overviewCustomStart: Date = Date().addingTimeInterval(-3600) {
        didSet {
            if overviewRange == .custom { refreshOverviewAnalytics() }
        }
    }
    public var overviewCustomEnd: Date = Date() {
        didSet {
            if overviewRange == .custom { refreshOverviewAnalytics() }
        }
    }

    // Independent time range for App Energy Inspector
    public var appInspectorRange: TimeRangePreset = .last1Hour {
        didSet { refreshAppInspectorAnalytics() }
    }
    public var appInspectorCustomStart: Date = Date().addingTimeInterval(-3600) {
        didSet {
            if appInspectorRange == .custom { refreshAppInspectorAnalytics() }
        }
    }
    public var appInspectorCustomEnd: Date = Date() {
        didSet {
            if appInspectorRange == .custom { refreshAppInspectorAnalytics() }
        }
    }

    public var onlyShowTrackedApps: Bool = false {
        didSet { refreshAppInspectorAnalytics() }
    }
    public var batteryHistory: [BatterySnapshot] = []
    public var overviewTopApps: [AppPeriodSummary] = []
    public var overviewTotalAppEnergyWh: Double = 0
    public var appSummaries: [AppPeriodSummary] = []
    public var appInspectorTotalEnergyWh: Double = 0
    public var trackedApps: [TrackedApp] = [] {
        didSet {
            cachedTrackedIDs = Set(trackedApps.map(\.bundleID))
        }
    }
    public var runningAppCandidates: [RunningAppInfo] = []

    public var selectedAppBundleID: String? {
        didSet {
            if selectedAppBundleID != oldValue {
                refreshSelectedAppSeries()
            }
        }
    }
    public var selectedAppSeries: [AppSample] = []

    // Multi-Day A/B Application Comparison State
    public var comparisonCandidates: [RunningAppInfo] = []
    public var compareAppABundleID: String = "" {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareAppABundleID, forKey: "IBatYou.compareAppA")
            }
            if compareAppABundleID != oldValue { refreshComparisonAnalytics() }
        }
    }
    public var compareAppBBundleID: String = "" {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareAppBBundleID, forKey: "IBatYou.compareAppB")
            }
            if compareAppBBundleID != oldValue { refreshComparisonAnalytics() }
        }
    }
    public var comparePresetA: ComparisonPeriodPreset = .last3Days {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(comparePresetA.rawValue, forKey: "IBatYou.comparePresetA")
            }
            if comparePresetA != oldValue { refreshComparisonAnalytics() }
        }
    }
    public var comparePresetB: ComparisonPeriodPreset = .today {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(comparePresetB.rawValue, forKey: "IBatYou.comparePresetB")
            }
            if comparePresetB != oldValue { refreshComparisonAnalytics() }
        }
    }
    public var compareStartA: Date = Date().addingTimeInterval(-4 * 86_400) {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareStartA.timeIntervalSince1970, forKey: "IBatYou.compareStartA")
            }
            if comparePresetA == .custom { refreshComparisonAnalytics() }
        }
    }
    public var compareEndA: Date = Date().addingTimeInterval(-2 * 86_400) {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareEndA.timeIntervalSince1970, forKey: "IBatYou.compareEndA")
            }
            if comparePresetA == .custom { refreshComparisonAnalytics() }
        }
    }
    public var compareStartB: Date = Date().addingTimeInterval(-2 * 86_400) {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareStartB.timeIntervalSince1970, forKey: "IBatYou.compareStartB")
            }
            if comparePresetB == .custom { refreshComparisonAnalytics() }
        }
    }
    public var compareEndB: Date = Date() {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(compareEndB.timeIntervalSince1970, forKey: "IBatYou.compareEndB")
            }
            if comparePresetB == .custom { refreshComparisonAnalytics() }
        }
    }
    /// Active multi-day experiment recording slot (`"A"` or `"B"`), persisted across app restarts.
    public var activeExperimentSlot: String? = nil {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(activeExperimentSlot, forKey: "IBatYou.activeExperimentSlot")
            }
        }
    }
    /// Non-nil when the active experiment slot is currently paused; persisted across app restarts.
    public var activeExperimentPausedAt: Date? = nil {
        didSet {
            if !isDemoMode {
                if let pausedAt = activeExperimentPausedAt {
                    UserDefaults.standard.set(pausedAt.timeIntervalSince1970, forKey: "IBatYou.activeExperimentPausedAt")
                } else {
                    UserDefaults.standard.removeObject(forKey: "IBatYou.activeExperimentPausedAt")
                }
            }
        }
    }
    /// Completed paused time windows excluded from slot A aggregation.
    public var comparePausedIntervalsA: [DateInterval] = [] {
        didSet {
            if !isDemoMode {
                Self.savePausedIntervals(comparePausedIntervalsA, forKey: "IBatYou.comparePausedIntervalsA")
            }
        }
    }
    /// Completed paused time windows excluded from slot B aggregation.
    public var comparePausedIntervalsB: [DateInterval] = [] {
        didSet {
            if !isDemoMode {
                Self.savePausedIntervals(comparePausedIntervalsB, forKey: "IBatYou.comparePausedIntervalsB")
            }
        }
    }
    public var comparisonMetricsA: AppComparisonMetrics?
    public var comparisonMetricsB: AppComparisonMetrics?
    public var activeExperimentDurationSeconds: Double?
    /// When recording slot `"B"`, holds slot `"A"`'s actual active duration so we can show remaining time
    /// and notify 5 minutes before completion and upon completion.
    public var activeExperimentTargetSeconds: Double?
    public var comparisonOverlayPoints: [NormalizedComparisonPoint] = []
    @ObservationIgnored private var didNotifyB5MinLeft: Bool = false
    @ObservationIgnored private var didNotifyBComplete: Bool = false

    // Status & settings
    public var isMonitoring: Bool = true {
        didSet {
            if isMonitoring {
                startMonitoringLoop()
            } else {
                stopMonitoringLoop()
            }
        }
    }
    public var samplingIntervalSeconds: Double {
        didSet {
            UserDefaults.standard.set(samplingIntervalSeconds, forKey: "IBatYou.samplingIntervalV2")
            if isMonitoring {
                startMonitoringLoop()
            }
        }
    }
    public var menuBarStyle: MenuBarDisplayStyle {
        didSet {
            UserDefaults.standard.set(menuBarStyle.rawValue, forKey: "IBatYou.menuBarStyle")
            onMenuBarUpdate?()
        }
    }
    /// Hides the Dock icon (`NSApp.setActivationPolicy(.accessory)`); the menu bar item stays the way in.
    public var onDockIconPolicyChange: ((Bool) -> Void)?
    public var hideDockIcon: Bool {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(hideDockIcon, forKey: "IBatYou.hideDockIcon")
            }
            onDockIconPolicyChange?(hideDockIcon)
        }
    }
    /// Easter egg: unlocked by tapping the app icon in Preferences 5 times.
    /// Persisted in UserDefaults so relaunching the app keeps the unlocked state and mascot icon.
    public var easterEggUnlocked: Bool {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(easterEggUnlocked, forKey: "IBatYou.easterEggUnlocked")
            }
            if !easterEggUnlocked { menuBarMascotEnabled = false }
        }
    }
    /// Shows the mascot glyph in the menu bar instead of the battery symbol (persisted across launches).
    public var menuBarMascotEnabled: Bool {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(menuBarMascotEnabled, forKey: "IBatYou.menuBarMascot")
            }
            onMenuBarUpdate?()
        }
    }
    /// True only when the easter egg is unlocked AND switched on.
    public var usesMascotMenuBarIcon: Bool { easterEggUnlocked && menuBarMascotEnabled }

    /// Launch at Login via `SMAppService.mainApp`. Reflects the real system status, not a preference.
    public var launchAtLoginEnabled: Bool = false
    public var launchAtLoginHint: String?
    public var launchAtLoginNeedsSettings: Bool = false

    public func refreshLaunchAtLoginStatus() {
        guard !isDemoMode else { return }
        applyLaunchAtLogin(status: SMAppService.mainApp.status, error: nil)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard !isDemoMode else { return }
        var caught: Error?
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else if SMAppService.mainApp.status != .notRegistered {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            caught = error
        }
        applyLaunchAtLogin(status: SMAppService.mainApp.status, error: caught)
    }

    public func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func applyLaunchAtLogin(status: SMAppService.Status, error: Error?) {
        launchAtLoginEnabled = (status == .enabled)
        launchAtLoginNeedsSettings = (status == .requiresApproval)
        if let error {
            if status == .requiresApproval {
                launchAtLoginHint = tr(
                    "시스템 설정 > 로그인 항목에서 이 앱을 허용해 주세요.",
                    "Allow this app in System Settings → Login Items."
                )
                launchAtLoginNeedsSettings = true
            } else if status == .notFound {
                launchAtLoginHint = tr(
                    "응용 프로그램 폴더에 설치된 앱에서만 설정할 수 있어요.",
                    "This can only be set from the app installed in Applications."
                )
            } else {
                launchAtLoginHint = tr(
                    "로그인 시 자동 실행을 바꾸지 못했어요. \(error.localizedDescription)",
                    "Couldn't update Launch at Login. \(error.localizedDescription)"
                )
            }
            return
        }
        switch status {
        case .enabled, .notRegistered:
            launchAtLoginHint = nil
        case .requiresApproval:
            launchAtLoginHint = tr(
                "시스템 설정 > 로그인 항목에서 이 앱을 허용해 주세요.",
                "Allow this app in System Settings → Login Items."
            )
        case .notFound:
            // Fresh ad-hoc builds often report `.notFound` until the first successful
            // `register()`, which still works — don't discourage the user on open.
            launchAtLoginHint = nil
        @unknown default:
            launchAtLoginHint = nil
        }
    }
    public var retentionDays: Int {
        didSet {
            UserDefaults.standard.set(retentionDays, forKey: "IBatYou.retentionDays")
            pruneHistory()
        }
    }
    public var onLanguageChange: ((AppLanguage) -> Void)?
    public var language: AppLanguage {
        didSet {
            if !isDemoMode {
                UserDefaults.standard.set(language.rawValue, forKey: "IBatYou.language")
            }
            onMenuBarUpdate?()
            onLanguageChange?(language)
        }
    }
    @inlinable
    public func tr(_ ko: String, _ en: String) -> String {
        language == .korean ? ko : en
    }
    public var statusMessage: String?
    public var batteryReadWarning: String?
    public var databaseSizeText: String = "0 KB"

    private let database: TelemetryDatabase?
    private let worker: TelemetryWorker
    private var monitoringTask: Task<Void, Never>?
    private var powerSourceRefreshTask: Task<Void, Never>?
    private var iconCache: [String: NSImage] = [:]
    private var loopTick: Int = 0
    public let isDemoMode: Bool

    public init(demoMode: Bool = false) {
        self.isDemoMode = demoMode

        let savedInterval = UserDefaults.standard.double(forKey: "IBatYou.samplingIntervalV2")
        self.samplingIntervalSeconds = savedInterval > 0 ? savedInterval : 2.0

        if let rawStyle = UserDefaults.standard.string(forKey: "IBatYou.menuBarStyle"),
           let parsedStyle = MenuBarDisplayStyle(rawValue: rawStyle) {
            self.menuBarStyle = parsedStyle
        } else {
            self.menuBarStyle = .wattsAndPercent
        }

        self.hideDockIcon = !demoMode && UserDefaults.standard.bool(forKey: "IBatYou.hideDockIcon")
        let savedUnlock = !demoMode && UserDefaults.standard.bool(forKey: "IBatYou.easterEggUnlocked")
        let savedMascot = savedUnlock && UserDefaults.standard.bool(forKey: "IBatYou.menuBarMascot")
        self.easterEggUnlocked = savedUnlock
        self.menuBarMascotEnabled = savedMascot

        if !demoMode, let raw = UserDefaults.standard.dictionary(forKey: "IBatYou.categoryOverrides") as? [String: String] {
            self.categoryOverrides = raw.compactMapValues { AppCategory(rawValue: $0) }
        }

        let savedRetention = UserDefaults.standard.integer(forKey: "IBatYou.retentionDays")
        self.retentionDays = savedRetention > 0 ? savedRetention : 30

        let initialLang: AppLanguage
        if !demoMode,
           let rawLang = UserDefaults.standard.string(forKey: "IBatYou.language"),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            initialLang = parsedLang
        } else {
            initialLang = demoMode ? .korean : AppLanguage.systemDefault
        }
        self.language = initialLang

        if demoMode {
            let memDB = try? TelemetryDatabase(path: ":memory:")
            self.database = memDB
            self.worker = TelemetryWorker(database: memDB)
            if let memDB, let latest = try? DemoDataGenerator.populateDemoDatabase(memDB) {
                self.currentBattery = latest
                self.trackedApps = (try? memDB.fetchTrackedApps()) ?? []
                self.isMonitoring = false
                self.statusMessage = initialLang == .english
                    ? "Demo Preview Mode (does not affect live data)"
                    : "데모 미리보기 모드 (실제 데이터에 영향 없음)"

                let interval15 = TimeRangePreset.last15Minutes.dateInterval()
                self.recentBatterySamples = (try? memDB.fetchBatteryHistory(from: interval15.start, to: interval15.end, maxPoints: 240)) ?? []
                let ovInterval = overviewRange.dateInterval()
                self.batteryHistory = (try? memDB.fetchBatteryHistory(from: ovInterval.start, to: ovInterval.end, maxPoints: 540)) ?? []
                let rawOvApps = (try? memDB.fetchAppSummaries(from: ovInterval.start, to: ovInterval.end, onlyTracked: false, samplingIntervalSeconds: 60.0)) ?? []
                let ovGrouped = TelemetryWorker.groupNonPrimarySummariesAtBottom(rawOvApps, includeSystemRollupRow: false)
                let demoBuckets = (try? memDB.fetchProcessBucketSummaries(from: ovInterval.start, to: ovInterval.end, samplingIntervalSeconds: 60.0)) ?? []
                let inspGrouped = TelemetryWorker.expandProcessRows(raw: rawOvApps, buckets: demoBuckets)
                self.appCategories = Self.demoCategories(for: inspGrouped.rows)
                self.bucketBackedIDs = inspGrouped.bucketBackedIDs
                self.displayBrightness = 0.88
                let ovApps = ovGrouped.rows
                self.overviewTopApps = ovApps
                self.overviewTotalAppEnergyWh = ovGrouped.totalWh
                self.appSummaries = inspGrouped.rows
                self.appInspectorTotalEnergyWh = inspGrouped.totalWh
                self.selectedAppBundleID = ovApps.first?.bundleID
                if let firstID = ovApps.first?.bundleID {
                    self.selectedAppSeries = (try? memDB.fetchAppTimeSeries(bundleID: firstID, from: ovInterval.start, to: ovInterval.end, maxPoints: 240)) ?? []
                }
                self.liveTopApps = ovApps.map { s in
                    AppSample(
                        timestamp: latest.timestamp,
                        bundleID: s.bundleID,
                        appName: s.appName,
                        bundlePath: s.bundlePath,
                        processCount: 6,
                        cpuPercent: s.avgCPUPercent,
                        cpuTimeDeltaSeconds: s.totalCPUTimeSeconds,
                        memoryBytes: s.avgMemoryBytes,
                        diskReadBytesDelta: s.totalDiskReadBytes,
                        diskWriteBytesDelta: s.totalDiskWriteBytes,
                        wakeupsDelta: s.totalWakeups,
                        energyImpact: s.avgEnergyImpact,
                        estimatedPowerW: s.avgPowerW,
                        estimatedEnergyWh: s.totalEnergyWh,
                        usedHardwareEnergy: true
                    )
                }
                self.runningAppCandidates = ovApps.map {
                    RunningAppInfo(bundleID: $0.bundleID, displayName: $0.appName, bundlePath: $0.bundlePath, isRunning: true)
                }
                self.comparisonCandidates = self.runningAppCandidates
                self.compareAppABundleID = "com.google.Chrome"
                self.compareAppBBundleID = "com.apple.Safari"
                self.comparePresetA = .custom
                self.compareStartA = latest.timestamp.addingTimeInterval(-4 * 86_400)
                self.compareEndA = latest.timestamp.addingTimeInterval(-2 * 86_400)
                self.comparePresetB = .custom
                self.compareStartB = latest.timestamp.addingTimeInterval(-2 * 86_400)
                self.compareEndB = latest.timestamp.addingTimeInterval(-2.1 * 3600)
                self.refreshComparisonAnalytics()
            }
            return
        }

        // Restore persisted A/B experiment state in live mode
        let defaults = UserDefaults.standard
        if let savedA = defaults.string(forKey: "IBatYou.compareAppA") {
            self.compareAppABundleID = savedA
        }
        if let savedB = defaults.string(forKey: "IBatYou.compareAppB") {
            self.compareAppBBundleID = savedB
        }
        if let rawPA = defaults.string(forKey: "IBatYou.comparePresetA"),
           let pA = ComparisonPeriodPreset(rawValue: rawPA) {
            self.comparePresetA = pA
        }
        if let rawPB = defaults.string(forKey: "IBatYou.comparePresetB"),
           let pB = ComparisonPeriodPreset(rawValue: rawPB) {
            self.comparePresetB = pB
        }
        let tsStartA = defaults.double(forKey: "IBatYou.compareStartA")
        let tsEndA = defaults.double(forKey: "IBatYou.compareEndA")
        if tsStartA > 0 { self.compareStartA = Date(timeIntervalSince1970: tsStartA) }
        if tsEndA > 0 { self.compareEndA = Date(timeIntervalSince1970: tsEndA) }

        let tsStartB = defaults.double(forKey: "IBatYou.compareStartB")
        let tsEndB = defaults.double(forKey: "IBatYou.compareEndB")
        if tsStartB > 0 { self.compareStartB = Date(timeIntervalSince1970: tsStartB) }
        if tsEndB > 0 { self.compareEndB = Date(timeIntervalSince1970: tsEndB) }

        let savedSlot = defaults.string(forKey: "IBatYou.activeExperimentSlot")
        self.activeExperimentSlot = savedSlot
        let tsPausedAt = defaults.double(forKey: "IBatYou.activeExperimentPausedAt")
        if tsPausedAt > 0, savedSlot != nil {
            self.activeExperimentPausedAt = Date(timeIntervalSince1970: tsPausedAt)
        }
        self.comparePausedIntervalsA = Self.loadPausedIntervals(forKey: "IBatYou.comparePausedIntervalsA")
        self.comparePausedIntervalsB = Self.loadPausedIntervals(forKey: "IBatYou.comparePausedIntervalsB")
        self.didNotifyB5MinLeft = defaults.bool(forKey: "IBatYou.didNotifyB5MinLeft")
        self.didNotifyBComplete = defaults.bool(forKey: "IBatYou.didNotifyBComplete")

        var openedDB: TelemetryDatabase?
        do {
            let dbURL = try TelemetryDatabase.defaultDatabaseURL()
            openedDB = try TelemetryDatabase(path: dbURL.path)
            self.trackedApps = (try? openedDB?.fetchTrackedApps()) ?? []
        } catch {
            openedDB = nil
            self.statusMessage = initialLang == .english
                ? "Database init error: \(error.localizedDescription)"
                : "데이터베이스 초기화 오류: \(error.localizedDescription)"
        }
        self.database = openedDB
        self.worker = TelemetryWorker(database: openedDB)

        // Seed initial reading asynchronously off the main thread
        Task { [weak self] in
            await self?.runBackgroundTick(forceProcessSample: true, forceUIRefresh: true)
        }
        startMonitoringLoop()
    }

    public var menuBarBattery: BatterySnapshot? { latestSilentBattery ?? currentBattery }

    public var menuBarLabel: String {
        formatMenuBarLabel(for: menuBarBattery)
    }

    public var menuBarIconName: String {
        formatMenuBarIcon(for: menuBarBattery)
    }

    private func formatMenuBarLabel(for bat: BatterySnapshot?) -> String {
        guard let bat else { return "I bat you" }
        switch menuBarStyle {
        case .wattsAndPercent:
            return String(format: "%.1fW · %d%%", bat.systemPowerW, bat.chargePercent)
        case .wattsAndTemp:
            return String(format: "%.1fW · %.1f°C", bat.systemPowerW, bat.temperatureC)
        case .percentOnly:
            return "\(bat.chargePercent)%"
        case .iconOnly:
            return ""
        }
    }

    private func formatMenuBarIcon(for bat: BatterySnapshot?) -> String {
        guard let bat else { return "bolt.batteryblock" }
        if bat.isCharging || bat.isPluggedIn || bat.adapterPowerW > 0.5 { return "battery.100percent.bolt" }
        switch bat.chargePercent {
        case 85...100: return "battery.100percent"
        case 60..<85: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func syncSilentTelemetryToObservable() {
        if let bat = latestSilentBattery {
            currentBattery = bat
        }
        if let top = latestSilentTopApps {
            liveTopApps = top
        }
    }

    public var overviewDateInterval: DateInterval {
        overviewRange.dateInterval(now: Date(), customStart: overviewCustomStart, customEnd: overviewCustomEnd)
    }

    public var appInspectorDateInterval: DateInterval {
        appInspectorRange.dateInterval(now: Date(), customStart: appInspectorCustomStart, customEnd: appInspectorCustomEnd)
    }

    public var compareDateIntervalA: DateInterval {
        let now = Date()
        let end = (activeExperimentSlot == "A") ? now : compareEndA
        return comparePresetA.dateInterval(now: now, customStart: compareStartA, customEnd: end)
    }

    public var compareDateIntervalB: DateInterval {
        let now = Date()
        let end = (activeExperimentSlot == "B") ? now : compareEndB
        return comparePresetB.dateInterval(now: now, customStart: compareStartB, customEnd: end)
    }

    public var isActiveExperimentPaused: Bool {
        activeExperimentSlot != nil && activeExperimentPausedAt != nil
    }

    public func isSlotPaused(_ slot: String) -> Bool {
        activeExperimentSlot == slot && activeExperimentPausedAt != nil
    }

    public func effectiveExcludedIntervals(for slot: String, now: Date = Date()) -> [(start: Double, end: Double)] {
        let base = (slot == "A") ? comparePausedIntervalsA : comparePausedIntervalsB
        var result = base.map { (start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970) }
        if activeExperimentSlot == slot, let pausedAt = activeExperimentPausedAt {
            let pStart = pausedAt.timeIntervalSince1970
            let pEnd = max(pStart, now.timeIntervalSince1970)
            result.append((start: pStart, end: pEnd))
        }
        return result
    }

    private static func savePausedIntervals(_ intervals: [DateInterval], forKey key: String) {
        let raw: [[Double]] = intervals.map { [$0.start.timeIntervalSince1970, $0.end.timeIntervalSince1970] }
        UserDefaults.standard.set(raw, forKey: key)
    }

    private static func loadPausedIntervals(forKey key: String) -> [DateInterval] {
        guard let raw = UserDefaults.standard.array(forKey: key) as? [[Double]] else { return [] }
        return raw.compactMap { pair in
            guard pair.count == 2, pair[1] > pair[0] else { return nil }
            return DateInterval(
                start: Date(timeIntervalSince1970: pair[0]),
                end: Date(timeIntervalSince1970: pair[1])
            )
        }
    }

    /// Summary of the currently active A/B measurement slot (`"A"` or `"B"`), if any,
    /// for compact display inside the menu bar popover (using actual running duration, not wall-clock time).
    public var activeExperimentSummary: (slot: String, bundleID: String, appName: String, bundlePath: String?, activeDurationSeconds: Double?, targetDurationSeconds: Double?, livePowerW: Double?, isPaused: Bool)? {
        guard let slot = activeExperimentSlot, slot == "A" || slot == "B" else { return nil }
        let bundleID = (slot == "A") ? compareAppABundleID : compareAppBBundleID
        guard !bundleID.isEmpty else { return nil }
        let liveMatch = liveTopApps.first(where: { $0.bundleID == bundleID })
            ?? latestSilentTopApps?.first(where: { $0.bundleID == bundleID })
        let trackedMatch = trackedApps.first(where: { $0.bundleID == bundleID })
        let infoMatch = comparisonAppInfo(for: bundleID)
        let appName = liveMatch?.appName
            ?? infoMatch?.displayName
            ?? trackedMatch?.displayName
            ?? bundleID.components(separatedBy: ".").last
            ?? bundleID
        let bundlePath = liveMatch?.bundlePath ?? infoMatch?.bundlePath ?? trackedMatch?.bundlePath
        let activeSec = activeExperimentDurationSeconds
            ?? ((slot == "A") ? comparisonMetricsA?.activeDurationSeconds : comparisonMetricsB?.activeDurationSeconds)
        let targetSec: Double? = (slot == "B")
            ? (activeExperimentTargetSeconds ?? comparisonMetricsA?.activeDurationSeconds)
            : nil
        return (slot, bundleID, appName, bundlePath, activeSec, targetSec, liveMatch?.estimatedPowerW, isActiveExperimentPaused)
    }

    public var fullBatteryWh: Double {
        currentBattery?.fullBatteryCapacityWh ?? 58.0
    }

    private var isAnyUIVisible: Bool {
        isPopoverVisible || isDashboardVisible
    }

    // MARK: - Low-Energy Visibility-Aware Monitoring Loop

    public func startMonitoringLoop() {
        stopMonitoringLoop()
        guard !isDemoMode, isMonitoring else { return }

        let uiVisible = isAnyUIVisible
        // Schedule strictly onto Apple Silicon Efficiency Cores (.background) when all windows are closed!
        let taskPriority: TaskPriority = uiVisible ? .utility : .background

        monitoringTask = Task(priority: taskPriority) { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let visible = self.isAnyUIVisible
                // Foreground: responsive 2s live refresh.
                // Background: 5s E-core wakeup if showing live Watts/Temp, or 10s coalesced wakeup if showing %/Icon only.
                // Display asleep → 30s; Low Power Mode → 2x slower. Plug/unplug is event-driven, so nothing is missed.
                let baseBg: Double = self.menuBarStyle.showsLiveWattsInMenuBar ? 5.0 : 10.0
                var bgInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? baseBg * 2.0 : baseBg
                if self.isDisplayAsleep { bgInterval = max(bgInterval, 30.0) }
                let sleepSec = visible ? max(1.5, self.samplingIntervalSeconds) : max(bgInterval, self.samplingIntervalSeconds)
                let toleranceMs = visible ? 180 : Int(min(5000.0, sleepSec * 250.0))
                try? await Task.sleep(for: .seconds(sleepSec), tolerance: .milliseconds(toleranceMs))
                guard !Task.isCancelled else { break }
                await self.runBackgroundTick(forceProcessSample: false, forceUIRefresh: false)
            }
        }
    }

    public func stopMonitoringLoop() {
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    /// Flushes buffered SQLite samples and pauses background wakeups while the Mac sleeps.
    public func handleSystemWillSleep() {
        guard !isDemoMode else { return }
        stopMonitoringLoop()
        Task { [worker] in
            await worker.flushPendingWrites()
        }
    }

    /// Resets process delta baseline on wake and resumes monitoring if enabled.
    public func handleSystemDidWake() {
        guard !isDemoMode else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.worker.resetAfterSleep()
            if self.isMonitoring {
                await self.runBackgroundTick(forceProcessSample: true, forceUIRefresh: self.isAnyUIVisible)
                self.startMonitoringLoop()
            }
        }
    }

    public func flushBeforeTermination() {
        guard !isDemoMode else { return }
        let sem = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { [worker] in
            await worker.flushPendingWrites()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
    }

    private func runBackgroundTick(forceProcessSample: Bool, forceUIRefresh: Bool) async {
        guard !isDemoMode else { return }
        loopTick += 1

        let uiVisible = isAnyUIVisible
        // Cumulative kernel counters (`ri_user_time`, `ri_energy_nj`) lose 0% accuracy over longer intervals!
        // Foreground: sample processes every 2 ticks (~4s). Background (hidden): time-based ~30s cadence
        // (60s with display asleep, 45s in Low Power Mode) — the scan walks ~1000 PIDs, so it is the costliest step.
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let bgProcessTarget: TimeInterval = isDisplayAsleep ? 60 : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 45 : 30)
        let shouldSampleProcesses = forceProcessSample
            || loopTick <= 2
            || (uiVisible ? (loopTick % 2 == 0) : (nowUptime - lastProcessSampleUptime >= bgProcessTarget - 1.5))
        if shouldSampleProcesses { lastProcessSampleUptime = nowUptime }

        let result = await worker.sampleAndPersist(
            trackedIDs: cachedTrackedIDs,
            includeProcesses: shouldSampleProcesses,
            flushImmediately: uiVisible || forceUIRefresh,
            computeLiveTopApps: shouldSampleProcesses
        )

        let prevLabel = menuBarLabel
        let prevIcon = menuBarIconName
        let prevPercent = latestSilentBattery?.chargePercent
        let prevOnPower = (latestSilentBattery?.isCharging == true)
            || (latestSilentBattery?.isPluggedIn == true)
            || ((latestSilentBattery?.adapterPowerW ?? 0) > 0.5)

        latestSilentBattery = result.battery
        if let top = result.liveTopApps {
            latestSilentTopApps = top
        }

        let newOnPower = (result.battery?.isCharging == true)
            || (result.battery?.isPluggedIn == true)
            || ((result.battery?.adapterPowerW ?? 0) > 0.5)
        let mascotNeedsRedraw = usesMascotMenuBarIcon
            && (result.battery?.chargePercent != prevPercent || newOnPower != prevOnPower)

        // Only notify NSStatusItem if the visible menu bar text or icon actually changed!
        if menuBarLabel != prevLabel || menuBarIconName != prevIcon || mascotNeedsRedraw || forceUIRefresh {
            onMenuBarUpdate?()
        }

        // When recording slot B, check progress against A's measured duration on each process tick
        // (~30s in background, 0 extra wakeups) to fire 5-min-left and completion notifications.
        if shouldSampleProcesses, activeExperimentSlot == "B" {
            await checkActiveBProgressAndNotify()
        }

        // When all windows are hidden, perform ZERO @Observable SwiftUI property mutations and ZERO SELECT queries!
        guard uiVisible || forceUIRefresh else {
            if loopTick % 300 == 0 { pruneHistory() }
            return
        }

        if let bat = result.battery {
            currentBattery = bat
            batteryReadWarning = nil
        } else {
            batteryReadWarning = tr("내장 배터리 정보를 읽을 수 없습니다.", "Unable to read built-in battery telemetry.")
        }
        if let top = result.liveTopApps {
            liveTopApps = top
        }
        if isPopoverVisible || (isDashboardVisible && activeSectionName == "apps") {
            let b = await worker.readDisplayBrightness()
            if b != displayBrightness { displayBrightness = b }
        }

        if isPopoverVisible || forceUIRefresh {
            recentBatterySamples = await worker.fetchPopoverSparkline()
        }

        if isDashboardVisible || forceUIRefresh {
            if shouldSampleProcesses || forceUIRefresh {
                if activeSectionName == "overview" || forceUIRefresh {
                    await refreshOverviewAsync()
                }
                if activeSectionName == "apps" || forceUIRefresh {
                    await refreshAppInspectorAsync()
                }
                if activeSectionName == "compare" {
                    await refreshComparisonAsync()
                }
            } else if activeSectionName == "overview", let bat = result.battery {
                // Append the 2s live wattage reading directly in-memory without a full SQLite query!
                batteryHistory.append(bat)
                if batteryHistory.count > 600 {
                    batteryHistory.removeFirst(batteryHistory.count - 540)
                }
            }
        }

        if loopTick % 300 == 0 {
            pruneHistory()
        }
    }

    public func performSingleSample() {
        Task { [weak self] in
            await self?.runBackgroundTick(forceProcessSample: true, forceUIRefresh: true)
        }
    }

    /// Ultra-low-energy handler for macOS `IOPSNotificationCreateRunLoopSource` callbacks.
    /// Debounces USB-C PD negotiation bursts (120 ms) and performs a battery-only read —
    /// no process scanning, no SQLite disk flushes, and no UI queries when windows are hidden.
    public func handlePowerSourceChange() {
        guard !isDemoMode else { return }
        powerSourceRefreshTask?.cancel()
        powerSourceRefreshTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            guard let bat = await self.worker.sampleBatteryOnly() else { return }

            let prevLabel = self.menuBarLabel
            let prevIcon = self.menuBarIconName
            let prevPercent = self.latestSilentBattery?.chargePercent
            let prevOnPower = (self.latestSilentBattery?.isCharging == true)
                || (self.latestSilentBattery?.isPluggedIn == true)
                || ((self.latestSilentBattery?.adapterPowerW ?? 0) > 0.5)

            self.latestSilentBattery = bat
            if self.isAnyUIVisible {
                self.currentBattery = bat
            }

            let newOnPower = bat.isCharging || bat.isPluggedIn || bat.adapterPowerW > 0.5
            let mascotNeedsRedraw = self.usesMascotMenuBarIcon
                && (bat.chargePercent != prevPercent || newOnPower != prevOnPower)

            if self.menuBarLabel != prevLabel || self.menuBarIconName != prevIcon || mascotNeedsRedraw {
                self.onMenuBarUpdate?()
            }
        }
    }

    public func refreshVisibleUIImmediately() {
        if isDemoMode {
            refreshOverviewAnalytics()
            refreshAppInspectorAnalytics()
            refreshComparisonAnalytics()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            if self.isPopoverVisible {
                self.recentBatterySamples = await self.worker.fetchPopoverSparkline()
                if let slot = self.activeExperimentSlot, slot == "A" || slot == "B" {
                    let bid = (slot == "A") ? self.compareAppABundleID : self.compareAppBBundleID
                    let interval = (slot == "A") ? self.compareDateIntervalA : self.compareDateIntervalB
                    let excluded = self.effectiveExcludedIntervals(for: slot)
                    let defInt = max(4.0, self.samplingIntervalSeconds * 2.0)
                    if let sec = await self.worker.fetchActiveExperimentDuration(
                        bundleID: bid,
                        from: interval.start,
                        to: interval.end,
                        defaultInterval: defInt,
                        excludedIntervals: excluded
                    ) {
                        self.activeExperimentDurationSeconds = sec
                    }
                    if slot == "B", !self.compareAppABundleID.isEmpty {
                        let intA = self.compareDateIntervalA
                        let excludedA = self.effectiveExcludedIntervals(for: "A")
                        if let secA = await self.worker.fetchActiveExperimentDuration(
                            bundleID: self.compareAppABundleID,
                            from: intA.start,
                            to: intA.end,
                            defaultInterval: defInt,
                            excludedIntervals: excludedA
                        ), secA > 0 {
                            self.activeExperimentTargetSeconds = secA
                        }
                    } else {
                        self.activeExperimentTargetSeconds = nil
                    }
                } else {
                    self.activeExperimentDurationSeconds = nil
                    self.activeExperimentTargetSeconds = nil
                }
                let prevNotice = self.showHighBrightnessNotice
                let b = await self.worker.readDisplayBrightness()
                if b != self.displayBrightness {
                    self.displayBrightness = b
                }
                if self.showHighBrightnessNotice != prevNotice {
                    self.onMenuBarUpdate?()
                }
            }
            if self.isDashboardVisible {
                switch self.activeSectionName {
                case "overview":
                    await self.refreshOverviewAsync()
                case "apps":
                    await self.refreshAppInspectorAsync()
                case "compare":
                    await self.refreshComparisonAsync()
                default:
                    if let db = self.database {
                        self.databaseSizeText = MetricFormatter.formatBytes(db.databaseFileSizeBytes())
                    }
                }
            }
        }
    }

    public func refreshAnalytics() {
        refreshOverviewAnalytics()
        refreshAppInspectorAnalytics()
        if activeSectionName == "compare" || isDemoMode {
            refreshComparisonAnalytics()
        }
    }

    public func refreshOverviewAnalytics() {
        if isDemoMode, let database {
            let interval = overviewDateInterval
            batteryHistory = (try? database.fetchBatteryHistory(from: interval.start, to: interval.end, maxPoints: 540)) ?? []
            let apps = (try? database.fetchAppSummaries(from: interval.start, to: interval.end, onlyTracked: false, samplingIntervalSeconds: 60.0)) ?? []
            let grouped = TelemetryWorker.groupNonPrimarySummariesAtBottom(apps, includeSystemRollupRow: false)
            overviewTopApps = grouped.rows
            overviewTotalAppEnergyWh = grouped.totalWh
            return
        }
        Task { [weak self] in
            await self?.refreshOverviewAsync()
        }
    }

    private func refreshOverviewAsync() async {
        let interval = overviewDateInterval
        let effectiveSampleSec = isAnyUIVisible ? max(4.0, samplingIntervalSeconds * 2) : 12.0
        let res = await worker.fetchOverviewData(interval: interval, samplingInterval: effectiveSampleSec)
        batteryHistory = res.history
        overviewTopApps = res.topApps
        overviewTotalAppEnergyWh = res.totalEnergyWh
        databaseSizeText = res.dbSize
    }

    public func refreshAppInspectorAnalytics() {
        if isDemoMode, let database {
            let interval = appInspectorDateInterval
            let allApps = (try? database.fetchAppSummaries(from: interval.start, to: interval.end, onlyTracked: false, samplingIntervalSeconds: 60.0)) ?? []
            let demoBuckets = (try? database.fetchProcessBucketSummaries(from: interval.start, to: interval.end, samplingIntervalSeconds: 60.0)) ?? []
            let grouped = TelemetryWorker.expandProcessRows(raw: allApps, buckets: demoBuckets)
            bucketBackedIDs = grouped.bucketBackedIDs
            appCategories = Self.demoCategories(for: grouped.rows)
            if onlyShowTrackedApps {
                appSummaries = (try? database.fetchAppSummaries(from: interval.start, to: interval.end, onlyTracked: true, samplingIntervalSeconds: 60.0)) ?? []
            } else {
                appSummaries = grouped.rows
            }
            appInspectorTotalEnergyWh = grouped.totalWh
            if selectedAppBundleID == nil { selectedAppBundleID = appSummaries.first?.bundleID }
            refreshSelectedAppSeries()
            return
        }
        Task { [weak self] in
            await self?.refreshAppInspectorAsync()
        }
    }

    private func refreshAppInspectorAsync() async {
        let interval = appInspectorDateInterval
        let effectiveSampleSec = isAnyUIVisible ? max(4.0, samplingIntervalSeconds * 2) : 12.0
        let res = await worker.fetchAppInspectorData(
            interval: interval,
            onlyTracked: onlyShowTrackedApps,
            selectedBundleID: selectedAppBundleID,
            samplingInterval: effectiveSampleSec
        )
        bucketBackedIDs = res.bucketBackedIDs
        if appCategories != res.categories {
            appCategories = res.categories
        }
        appSummaries = res.summaries
        appInspectorTotalEnergyWh = res.totalAllAppsWh
        if selectedAppBundleID != res.resolvedSelectedID {
            selectedAppBundleID = res.resolvedSelectedID
        }
        selectedAppSeries = res.series
        databaseSizeText = res.dbSize
    }

    public func refreshSelectedAppSeries() {
        guard let bundleID = selectedAppBundleID else {
            selectedAppSeries = []
            return
        }
        let interval = appInspectorDateInterval
        let fromBuckets = bucketBackedIDs.contains(bundleID)
        if isDemoMode, let database {
            selectedAppSeries = fromBuckets
                ? ((try? database.fetchProcessBucketSeries(bundleID: bundleID, from: interval.start, to: interval.end)) ?? [])
                : ((try? database.fetchAppTimeSeries(bundleID: bundleID, from: interval.start, to: interval.end, maxPoints: 240)) ?? [])
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let series = await self.worker.fetchSeriesOnly(bundleID: bundleID, interval: interval, fromBuckets: fromBuckets)
            if self.selectedAppBundleID == bundleID {
                self.selectedAppSeries = series
            }
        }
    }

    public func refreshRunningCandidates() {
        if isDemoMode { return }
        Task { [weak self] in
            guard let self else { return }
            self.runningAppCandidates = await self.worker.discoverApps()
        }
    }

    // MARK: - Multi-Day A/B Comparison

    public func comparisonAppInfo(for bundleID: String) -> RunningAppInfo? {
        if let found = comparisonCandidates.first(where: { $0.bundleID == bundleID }) {
            return found
        }
        if let tracked = trackedApps.first(where: { $0.bundleID == bundleID }) {
            return RunningAppInfo(bundleID: tracked.bundleID, displayName: tracked.displayName, bundlePath: tracked.bundlePath, isRunning: false)
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let bundle = Bundle(url: url)
            let fallback = url.deletingPathExtension().lastPathComponent
            let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? fallback
            return RunningAppInfo(bundleID: bundleID, displayName: name, bundlePath: url.path, isRunning: false)
        }
        return nil
    }

    public func refreshComparisonAnalytics() {
        if isDemoMode, let database {
            let recorded = (try? database.fetchDistinctRecordedUserApps()) ?? []
            if !recorded.isEmpty {
                comparisonCandidates = recorded
            }
            let intA = compareDateIntervalA
            let intB = compareDateIntervalB
            let excludedA = effectiveExcludedIntervals(for: "A")
            let excludedB = effectiveExcludedIntervals(for: "B")
            let infoA = comparisonAppInfo(for: compareAppABundleID)
            let infoB = comparisonAppInfo(for: compareAppBBundleID)

            if !compareAppABundleID.isEmpty {
                comparisonMetricsA = try? database.fetchAppComparisonMetrics(
                    bundleID: compareAppABundleID,
                    fallbackName: infoA?.displayName ?? compareAppABundleID,
                    fallbackPath: infoA?.bundlePath,
                    from: intA.start,
                    to: intA.end,
                    defaultIntervalSeconds: 60.0,
                    excludedIntervals: excludedA
                )
            }
            if !compareAppBBundleID.isEmpty {
                comparisonMetricsB = try? database.fetchAppComparisonMetrics(
                    bundleID: compareAppBBundleID,
                    fallbackName: infoB?.displayName ?? compareAppBBundleID,
                    fallbackPath: infoB?.bundlePath,
                    from: intB.start,
                    to: intB.end,
                    defaultIntervalSeconds: 60.0,
                    excludedIntervals: excludedB
                )
            }
            let sA = compareAppABundleID.isEmpty ? [] : ((try? database.fetchAppTimeSeries(bundleID: compareAppABundleID, from: intA.start, to: intA.end, maxPoints: 90, excludedIntervals: excludedA)) ?? [])
            let sB = compareAppBBundleID.isEmpty ? [] : ((try? database.fetchAppTimeSeries(bundleID: compareAppBBundleID, from: intB.start, to: intB.end, maxPoints: 90, excludedIntervals: excludedB)) ?? [])
            comparisonOverlayPoints = TelemetryWorker.buildNormalizedOverlay(seriesA: sA, seriesB: sB)
            return
        }

        Task { [weak self] in
            await self?.refreshComparisonAsync()
        }
    }

    private func refreshComparisonAsync() async {
        let intA = compareDateIntervalA
        let intB = compareDateIntervalB
        let excludedA = effectiveExcludedIntervals(for: "A")
        let excludedB = effectiveExcludedIntervals(for: "B")
        let infoA = comparisonAppInfo(for: compareAppABundleID)
        let infoB = comparisonAppInfo(for: compareAppBBundleID)
        let defaultSec = isAnyUIVisible ? max(4.0, samplingIntervalSeconds * 2) : 12.0

        let res = await worker.fetchComparisonData(
            appA: (compareAppABundleID, infoA?.displayName ?? compareAppABundleID, infoA?.bundlePath),
            intervalA: intA,
            excludedA: excludedA,
            appB: (compareAppBBundleID, infoB?.displayName ?? compareAppBBundleID, infoB?.bundlePath),
            intervalB: intB,
            excludedB: excludedB,
            defaultIntervalSeconds: defaultSec
        )

        comparisonCandidates = res.candidates

        // Auto-populate initial sensible A/B defaults on first open when unset
        if compareAppABundleID.isEmpty, let first = res.candidates.first {
            compareAppABundleID = first.bundleID
            return
        }
        if compareAppBBundleID.isEmpty, res.candidates.count >= 2 {
            if let second = res.candidates.first(where: { $0.bundleID != compareAppABundleID }) {
                compareAppBBundleID = second.bundleID
                return
            }
        }

        comparisonMetricsA = compareAppABundleID.isEmpty ? nil : res.metricsA
        comparisonMetricsB = compareAppBBundleID.isEmpty ? nil : res.metricsB
        if activeExperimentSlot == "A" {
            activeExperimentDurationSeconds = comparisonMetricsA?.activeDurationSeconds
            activeExperimentTargetSeconds = nil
        } else if activeExperimentSlot == "B" {
            activeExperimentDurationSeconds = comparisonMetricsB?.activeDurationSeconds
            if let secA = comparisonMetricsA?.activeDurationSeconds, secA > 0 {
                activeExperimentTargetSeconds = secA
            }
        }
        comparisonOverlayPoints = res.overlayPoints
        databaseSizeText = res.dbSize
    }

    /// Starts a live multi-day experiment recording window for `"A"` or `"B"` starting right now.
    /// Automatically closes the opposite slot if it was recording (perfect for switching from Browser A days to Browser B days!).
    public func startExperimentSession(slot: String) {
        let now = Date()
        if let active = activeExperimentSlot, active != slot {
            finalizeOpenPauseInterval(for: active, at: now)
            if active == "A" {
                compareEndA = max(compareStartA.addingTimeInterval(60), now)
            } else if active == "B" {
                compareEndB = max(compareStartB.addingTimeInterval(60), now)
            }
        }
        activeExperimentPausedAt = nil

        if slot == "A" {
            if let info = comparisonAppInfo(for: compareAppABundleID), !isTracked(bundleID: info.bundleID) {
                addTrackedApp(bundleID: info.bundleID, displayName: info.displayName, bundlePath: info.bundlePath)
            }
            comparePausedIntervalsA = []
            compareStartA = now
            compareEndA = now.addingTimeInterval(60)
            comparePresetA = .custom
            activeExperimentSlot = "A"
        } else {
            if let info = comparisonAppInfo(for: compareAppBBundleID), !isTracked(bundleID: info.bundleID) {
                addTrackedApp(bundleID: info.bundleID, displayName: info.displayName, bundlePath: info.bundlePath)
            }
            comparePausedIntervalsB = []
            compareStartB = now
            compareEndB = now.addingTimeInterval(60)
            comparePresetB = .custom
            activeExperimentSlot = "B"
            activeExperimentDurationSeconds = 0
            if let secA = comparisonMetricsA?.activeDurationSeconds, secA > 0 {
                activeExperimentTargetSeconds = secA
            } else {
                activeExperimentTargetSeconds = nil
            }
            didNotifyB5MinLeft = false
            didNotifyBComplete = false
            if !isDemoMode {
                UserDefaults.standard.set(false, forKey: "IBatYou.didNotifyB5MinLeft")
                UserDefaults.standard.set(false, forKey: "IBatYou.didNotifyBComplete")
            }
            requestExperimentNotificationPermission()
        }
        refreshComparisonAnalytics()
    }

    private func finalizeOpenPauseInterval(for slot: String, at end: Date) {
        guard let pausedAt = activeExperimentPausedAt else { return }
        if end > pausedAt {
            let interval = DateInterval(start: pausedAt, end: end)
            if slot == "A" {
                comparePausedIntervalsA.append(interval)
            } else if slot == "B" {
                comparePausedIntervalsB.append(interval)
            }
        }
        activeExperimentPausedAt = nil
    }

    public func pauseExperimentSession() {
        guard activeExperimentSlot != nil, activeExperimentPausedAt == nil else { return }
        activeExperimentPausedAt = Date()
        refreshComparisonAnalytics()
    }

    public func resumeExperimentSession() {
        guard let slot = activeExperimentSlot, activeExperimentPausedAt != nil else { return }
        finalizeOpenPauseInterval(for: slot, at: Date())
        refreshComparisonAnalytics()
    }

    public func togglePauseExperimentSession() {
        if isActiveExperimentPaused {
            resumeExperimentSession()
        } else {
            pauseExperimentSession()
        }
    }

    private var canUseUserNotifications: Bool {
        !isDemoMode && Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private func requestExperimentNotificationPermission() {
        guard canUseUserNotifications else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendExperimentNotification(id: String, title: String, body: String) {
        guard canUseUserNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    private func checkActiveBProgressAndNotify() async {
        guard !isDemoMode, activeExperimentSlot == "B", !isActiveExperimentPaused, !compareAppBBundleID.isEmpty, !compareAppABundleID.isEmpty else { return }
        let defInt = max(4.0, samplingIntervalSeconds * 2.0)

        let targetA: Double
        if let cachedA = activeExperimentTargetSeconds, cachedA > 0 {
            targetA = cachedA
        } else {
            let intA = compareDateIntervalA
            let excludedA = effectiveExcludedIntervals(for: "A")
            guard let fetchedA = await worker.fetchActiveExperimentDuration(
                bundleID: compareAppABundleID,
                from: intA.start,
                to: intA.end,
                defaultInterval: defInt,
                excludedIntervals: excludedA
            ), fetchedA > 0 else { return }
            activeExperimentTargetSeconds = fetchedA
            targetA = fetchedA
        }

        let intB = compareDateIntervalB
        let excludedB = effectiveExcludedIntervals(for: "B")
        guard let activeB = await worker.fetchActiveExperimentDuration(
            bundleID: compareAppBBundleID,
            from: intB.start,
            to: intB.end,
            defaultInterval: defInt,
            excludedIntervals: excludedB
        ) else { return }

        if isAnyUIVisible {
            activeExperimentDurationSeconds = activeB
        }

        let remaining = max(0, targetA - activeB)
        let appName = comparisonAppInfo(for: compareAppBBundleID)?.displayName
            ?? trackedApps.first(where: { $0.bundleID == compareAppBBundleID })?.displayName
            ?? compareAppBBundleID
        let targetText = MetricFormatter.formatDuration(seconds: targetA, language: language)

        if targetA > 360, remaining > 0, remaining <= 300, !didNotifyB5MinLeft {
            didNotifyB5MinLeft = true
            UserDefaults.standard.set(true, forKey: "IBatYou.didNotifyB5MinLeft")
            sendExperimentNotification(
                id: "IBatYou.B.5min",
                title: tr("I bat you · B 측정 완료 5분 전", "I bat you · 5 min left for B"),
                body: tr(
                    "\(appName) 측정이 약 5분 뒤 A와 같은 시간(\(targetText))에 도달합니다.",
                    "\(appName) will match A's active time (\(targetText)) in about 5 minutes."
                )
            )
        }

        if remaining <= 0, !didNotifyBComplete {
            didNotifyBComplete = true
            UserDefaults.standard.set(true, forKey: "IBatYou.didNotifyBComplete")
            sendExperimentNotification(
                id: "IBatYou.B.complete",
                title: tr("I bat you · B 측정 완료!", "I bat you · B measurement complete!"),
                body: tr(
                    "\(appName) 측정이 A와 동일한 시간(\(targetText))에 도달했습니다. 대시보드에서 A/B 결과를 비교해 보세요.",
                    "\(appName) reached A's active time (\(targetText)). Open Dashboard to compare A vs B."
                )
            )
        }
    }

    public func stopExperimentSession(slot: String) {
        let now = Date()
        if activeExperimentSlot == slot {
            finalizeOpenPauseInterval(for: slot, at: now)
            activeExperimentSlot = nil
        }
        if slot == "A" {
            compareEndA = max(compareStartA.addingTimeInterval(60), now)
        } else if slot == "B" {
            compareEndB = max(compareStartB.addingTimeInterval(60), now)
        }
        refreshComparisonAnalytics()
    }

    public func swapComparisonApps() {
        let tmpID = compareAppABundleID
        let tmpPreset = comparePresetA
        let tmpStart = compareStartA
        let tmpEnd = compareEndA
        let tmpPaused = comparePausedIntervalsA

        compareAppABundleID = compareAppBBundleID
        comparePresetA = comparePresetB
        compareStartA = compareStartB
        compareEndA = compareEndB
        comparePausedIntervalsA = comparePausedIntervalsB

        compareAppBBundleID = tmpID
        comparePresetB = tmpPreset
        compareStartB = tmpStart
        compareEndB = tmpEnd
        comparePausedIntervalsB = tmpPaused

        if activeExperimentSlot == "A" {
            activeExperimentSlot = "B"
        } else if activeExperimentSlot == "B" {
            activeExperimentSlot = "A"
        }
        refreshComparisonAnalytics()
    }

    public func pickComparisonAppFromFinder(forSlot slot: String) {
        let panel = NSOpenPanel()
        panel.title = tr("비교할 앱 \(slot) 선택", "Select App \(slot) to Compare")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK, let url = panel.url {
            let bundle = Bundle(url: url)
            let fallbackName = url.deletingPathExtension().lastPathComponent
            let bundleID = bundle?.bundleIdentifier ?? "app.\(fallbackName)"
            let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? fallbackName

            let info = RunningAppInfo(bundleID: bundleID, displayName: displayName, bundlePath: url.path, isRunning: false)
            if !comparisonCandidates.contains(where: { $0.bundleID == bundleID }) {
                comparisonCandidates.insert(info, at: 0)
            }
            if !isTracked(bundleID: bundleID) {
                addTrackedApp(bundleID: bundleID, displayName: displayName, bundlePath: url.path)
            }
            if slot == "A" {
                compareAppABundleID = bundleID
            } else {
                compareAppBBundleID = bundleID
            }
        }
    }

    // MARK: - Tracked App Management

    public func isTracked(bundleID: String) -> Bool {
        trackedApps.contains { $0.bundleID == bundleID }
    }

    public func toggleTrackedApp(bundleID: String, displayName: String, bundlePath: String?) {
        if isTracked(bundleID: bundleID) {
            removeTrackedApp(bundleID: bundleID)
        } else {
            addTrackedApp(bundleID: bundleID, displayName: displayName, bundlePath: bundlePath)
        }
    }

    public func addTrackedApp(bundleID: String, displayName: String, bundlePath: String?) {
        let app = TrackedApp(bundleID: bundleID, displayName: displayName, bundlePath: bundlePath)
        do {
            try database?.upsertTrackedApp(app)
            trackedApps = (try? database?.fetchTrackedApps()) ?? trackedApps
            refreshAppInspectorAnalytics()
            statusMessage = tr("'\(displayName)' 추적을 시작했습니다.", "Started tracking '\(displayName)'.")
        } catch {
            statusMessage = tr("앱 추가 실패: \(error.localizedDescription)", "Failed to add app: \(error.localizedDescription)")
        }
    }

    public func removeTrackedApp(bundleID: String) {
        do {
            try database?.removeTrackedApp(bundleID: bundleID)
            trackedApps = (try? database?.fetchTrackedApps()) ?? []
            refreshAppInspectorAnalytics()
        } catch {
            statusMessage = tr("앱 제거 실패: \(error.localizedDescription)", "Failed to remove app: \(error.localizedDescription)")
        }
    }

    public func pickAppFromFinder() {
        let panel = NSOpenPanel()
        panel.title = tr("추적할 macOS 애플리케이션 선택", "Select macOS Applications to Track")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")

        if panel.runModal() == .OK {
            for url in panel.urls {
                let bundle = Bundle(url: url)
                let fallbackName = url.deletingPathExtension().lastPathComponent
                let bundleID = bundle?.bundleIdentifier ?? "app.\(fallbackName)"
                let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? fallbackName
                addTrackedApp(bundleID: bundleID, displayName: displayName, bundlePath: url.path)
            }
        }
    }

    // MARK: - Categories & descriptions

    /// Installed app this row is a helper of (`com.compresso` → CompressO), or `nil` for a standalone app/process.
    public func parentApp(for summary: AppPeriodSummary) -> ParentAppMatch? {
        parentApp(bundleID: summary.bundleID, name: summary.appName, path: summary.bundlePath)
    }

    public func parentApp(bundleID: String, name: String, path: String?) -> ParentAppMatch? {
        if bundleID == ProcessBucketDelta.minorBundleID
            || bundleID == ProcessBucketDelta.legacyBundleID
            || bundleID == AppClassification.systemRollupBundleID {
            return nil
        }
        if AppClassification.isPrimaryUserApplication(bundleID: bundleID, bundlePath: path) {
            return nil
        }
        return InstalledAppIndex.shared.match(name: name, bundleID: bundleID, path: path)
    }

    /// Effective category for a row: manual override first, then the parent app's category, then auto-detect.
    public func categoryInfo(for summary: AppPeriodSummary) -> AppCategoryInfo {
        if summary.bundleID == ProcessBucketDelta.minorBundleID || summary.bundleID == ProcessBucketDelta.legacyBundleID {
            return AppCategoryInfo(category: .system, isAppleBuiltIn: true)
        }
        if let manual = categoryOverrides[summary.bundleID] {
            let apple = appCategories[summary.bundleID]?.isAppleBuiltIn ?? false
            return AppCategoryInfo(category: manual, isAppleBuiltIn: apple, isUserOverride: true)
        }
        if let parent = parentApp(for: summary) {
            if let cached = appCategories[parent.bundleID] { return cached }
            return AppCategoryResolver.classify(bundleID: parent.bundleID, name: parent.displayName, bundlePath: parent.bundlePath)
        }
        return appCategories[summary.bundleID]
            ?? AppCategoryInfo(category: summary.bundleID.hasPrefix("process.") ? .system : .other, isAppleBuiltIn: false)
    }

    public func setCategoryOverride(_ category: AppCategory?, for bundleID: String) {
        if let category {
            categoryOverrides[bundleID] = category
        } else {
            categoryOverrides.removeValue(forKey: bundleID)
        }
        guard !isDemoMode else { return }
        UserDefaults.standard.set(categoryOverrides.mapValues(\.rawValue), forKey: "IBatYou.categoryOverrides")
    }

    public func processDescription(for summary: AppPeriodSummary) -> String {
        if summary.bundleID == ProcessBucketDelta.minorBundleID {
            return tr("각각은 거의 0%인 백그라운드 프로세스 수백 개의 합 — 대부분 macOS 기본 대기 전력이에요", "Hundreds of near-0% background processes added up — mostly macOS idle baseline")
        }
        if summary.bundleID == ProcessBucketDelta.legacyBundleID {
            return tr("v1.3 이전에는 시스템 프로세스를 한 줄로만 저장해서 나눌 수 없는 기록", "Recorded before v1.3, when system processes were stored as one total")
        }
        if let parent = parentApp(for: summary) {
            return parent.helperDescription(in: language)
        }
        return ProcessCatalog.describe(
            bundleID: summary.bundleID,
            name: summary.appName,
            path: summary.bundlePath,
            category: categoryInfo(for: summary).category,
            language: language
        )
    }

    public func displayName(for summary: AppPeriodSummary) -> String {
        switch summary.bundleID {
        case ProcessBucketDelta.minorBundleID: return tr("기타 백그라운드 프로세스", "Other background processes")
        case ProcessBucketDelta.legacyBundleID: return tr("이전 기록 (프로세스 구분 없음)", "Earlier history (not split by process)")
        case AppClassification.systemRollupBundleID: return AppClassification.systemRollupName(in: language)
        default:
            if let parent = parentApp(for: summary) {
                return parent.helperTitle(in: language)
            }
            return summary.appName
        }
    }

    static func demoCategories(for rows: [AppPeriodSummary]) -> [String: AppCategoryInfo] {
        var out: [String: AppCategoryInfo] = [:]
        for r in rows {
            out[r.bundleID] = AppCategoryResolver.classify(bundleID: r.bundleID, name: r.appName, bundlePath: r.bundlePath, infoPlist: [:])
        }
        return out
    }

    // MARK: - Icons (Downscaled 40x40 Retina Cache to Minimize Texture RAM)

    public func appIcon(bundleID: String, bundlePath: String?, appName: String? = nil) -> NSImage {
        if let cached = iconCache[bundleID] {
            return cached
        }
        let rawImage: NSImage
        if let parent = parentApp(bundleID: bundleID, name: appName ?? bundleID, path: bundlePath),
           FileManager.default.fileExists(atPath: parent.bundlePath) {
            rawImage = NSWorkspace.shared.icon(forFile: parent.bundlePath)
        } else if bundleID == AppClassification.systemRollupBundleID || bundleID.hasPrefix("process.") {
            let symbol: String
            if bundleID == ProcessBucketDelta.minorBundleID || bundleID == ProcessBucketDelta.legacyBundleID {
                symbol = "square.stack.3d.down.right"
            } else if let p = bundlePath, p.hasPrefix("/bin/") || p.hasPrefix("/usr/bin/") || p.hasPrefix("/opt/homebrew/") || p.hasPrefix("/usr/local/") {
                symbol = "terminal"
            } else {
                symbol = "gearshape.2"
            }
            rawImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .application)
        } else if let bundlePath, bundlePath.contains(".app"),
                  let r = bundlePath.range(of: ".app", options: .backwards),
                  FileManager.default.fileExists(atPath: String(bundlePath[..<r.upperBound])) {
            rawImage = NSWorkspace.shared.icon(forFile: String(bundlePath[..<r.upperBound]))
        } else if let bundlePath, FileManager.default.fileExists(atPath: bundlePath) {
            rawImage = NSWorkspace.shared.icon(forFile: bundlePath)
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            rawImage = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            rawImage = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
                ?? NSWorkspace.shared.icon(for: .application)
        }

        let targetSize = NSSize(width: 40, height: 40)
        let compact = NSImage(size: targetSize, flipped: false) { rect in
            rawImage.draw(in: rect)
            return true
        }
        if iconCache.count > 256 {
            iconCache.removeAll(keepingCapacity: true)
        }
        iconCache[bundleID] = compact
        return compact
    }

    // MARK: - Maintenance & Export

    public func pruneHistory() {
        let days = retentionDays
        let db = database
        Task.detached(priority: .background) {
            try? db?.pruneOldData(olderThanDays: days)
        }
    }

    public func clearAllHistory() {
        Task { [weak self] in
            guard let self else { return }
            await self.worker.discardPendingWrites()
            do {
                try self.database?.clearAllHistory()
                self.recentBatterySamples = []
                self.batteryHistory = []
                self.overviewTopApps = []
                self.overviewTotalAppEnergyWh = 0
                self.appSummaries = []
                self.appInspectorTotalEnergyWh = 0
                self.selectedAppSeries = []
                self.comparisonMetricsA = nil
                self.comparisonMetricsB = nil
                self.comparisonOverlayPoints = []
                self.refreshAnalytics()
                self.statusMessage = self.tr("수집된 기록을 모두 삭제했습니다.", "Cleared all recorded history.")
            } catch {
                self.statusMessage = self.tr("기록 삭제 실패: \(error.localizedDescription)", "Failed to clear history: \(error.localizedDescription)")
            }
        }
    }

    public func exportBatteryCSV() {
        Task { [weak self] in
            guard let self, let database = self.database else { return }
            await self.worker.flushPendingWrites()
            let interval = self.overviewDateInterval
            guard let csv = try? database.exportBatteryCSV(from: interval.start, to: interval.end) else { return }
            self.saveCSV(csv, suggestedName: "I_bat_you_Battery_\(self.overviewRange.title(in: self.language)).csv")
        }
    }

    public func exportAppSummaryCSV() {
        Task { [weak self] in
            guard let self, let database = self.database else { return }
            await self.worker.flushPendingWrites()
            let interval = self.appInspectorDateInterval
            guard let csv = try? database.exportAppSummaryCSV(
                from: interval.start,
                to: interval.end,
                onlyTracked: self.onlyShowTrackedApps
            ) else { return }
            self.saveCSV(csv, suggestedName: "I_bat_you_Apps_\(self.appInspectorRange.title(in: self.language)).csv")
        }
    }

    private func saveCSV(_ content: String, suggestedName: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = suggestedName
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                statusMessage = tr("CSV 저장 완료: \(url.lastPathComponent)", "Saved CSV: \(url.lastPathComponent)")
            } catch {
                statusMessage = tr("CSV 저장 실패: \(error.localizedDescription)", "Failed to save CSV: \(error.localizedDescription)")
            }
        }
    }
}
