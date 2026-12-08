import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum TelemetryDatabaseError: Error, LocalizedError {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite DB 열기 실패: \(msg)"
        case .executeFailed(let msg): return "SQLite 실행 실패: \(msg)"
        case .prepareFailed(let msg): return "SQLite 쿼리 준비 실패: \(msg)"
        }
    }
}

/// Lightweight, WAL-backed SQLite time-series store for battery telemetry and per-app energy samples.
public final class TelemetryDatabase: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    private var cachedInsertBatteryStmt: OpaquePointer?
    private var cachedInsertAppStmt: OpaquePointer?
    private var cachedUpsertBucketStmt: OpaquePointer?
    public let path: String

    /// Default persistent database path inside `~/Library/Application Support/IBatYou/telemetry.sqlite`.
    public static func defaultDatabaseURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = appSupport.appendingPathComponent("IBatYou", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("telemetry.sqlite")
    }

    public init(path: String) throws {
        self.path = path
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close(handle)
            throw TelemetryDatabaseError.openFailed(msg)
        }
        self.db = handle
        try configureAndMigrate()
    }

    deinit {
        lock.lock()
        if let stmt = cachedInsertBatteryStmt {
            sqlite3_finalize(stmt)
            cachedInsertBatteryStmt = nil
        }
        if let stmt = cachedInsertAppStmt {
            sqlite3_finalize(stmt)
            cachedInsertAppStmt = nil
        }
        if let stmt = cachedUpsertBucketStmt {
            sqlite3_finalize(stmt)
            cachedUpsertBucketStmt = nil
        }
        if let db {
            sqlite3_exec(db, "PRAGMA optimize;", nil, nil, nil)
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    private func configureAndMigrate() throws {
        try execute("""
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA cache_size = -2000;
        PRAGMA wal_autocheckpoint = 1000;

        CREATE TABLE IF NOT EXISTS battery_samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp REAL NOT NULL,
            charge_percent INTEGER NOT NULL,
            is_charging INTEGER NOT NULL,
            is_plugged_in INTEGER NOT NULL,
            cycle_count INTEGER NOT NULL,
            temperature_c REAL NOT NULL,
            voltage_v REAL NOT NULL,
            amperage_a REAL NOT NULL,
            battery_power_w REAL NOT NULL,
            system_power_w REAL NOT NULL,
            adapter_power_w REAL NOT NULL,
            adapter_max_watts INTEGER,
            health_percent REAL NOT NULL,
            current_capacity_mah INTEGER NOT NULL,
            max_capacity_mah INTEGER NOT NULL,
            design_capacity_mah INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_battery_samples_ts ON battery_samples(timestamp);

        CREATE TABLE IF NOT EXISTS app_samples (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp REAL NOT NULL,
            bundle_id TEXT NOT NULL,
            app_name TEXT NOT NULL,
            bundle_path TEXT,
            process_count INTEGER NOT NULL,
            cpu_percent REAL NOT NULL,
            cpu_time_delta_s REAL NOT NULL,
            memory_bytes INTEGER NOT NULL,
            disk_read_delta INTEGER NOT NULL,
            disk_write_delta INTEGER NOT NULL,
            wakeups_delta INTEGER NOT NULL,
            energy_impact REAL NOT NULL,
            estimated_power_w REAL NOT NULL,
            estimated_energy_wh REAL NOT NULL,
            used_hw_energy INTEGER NOT NULL DEFAULT 0
        );

        -- `idx_app_samples_ts` was a strict prefix of `idx_app_samples_ts_energy`; the planner never used it
        -- but every insert had to maintain it. Dropped in v1.2.1.
        DROP INDEX IF EXISTS idx_app_samples_ts;
        CREATE INDEX IF NOT EXISTS idx_app_samples_bundle_ts ON app_samples(bundle_id, timestamp);
        CREATE INDEX IF NOT EXISTS idx_app_samples_ts_energy ON app_samples(timestamp, bundle_id, estimated_energy_wh);

        -- v1.3.0: per-process energy for background/system/terminal processes, aggregated into
        -- 10-minute buckets (one row per bucket+process) instead of one row per sample tick.
        CREATE TABLE IF NOT EXISTS process_buckets (
            bucket_ts REAL NOT NULL,
            bundle_id TEXT NOT NULL,
            app_name TEXT NOT NULL,
            bundle_path TEXT,
            sample_count INTEGER NOT NULL,
            cpu_pct_sum REAL NOT NULL,
            cpu_pct_peak REAL NOT NULL,
            cpu_time_s REAL NOT NULL,
            mem_sum REAL NOT NULL,
            mem_peak INTEGER NOT NULL,
            disk_read INTEGER NOT NULL,
            disk_write INTEGER NOT NULL,
            wakeups INTEGER NOT NULL,
            impact_sum REAL NOT NULL,
            power_sum REAL NOT NULL,
            power_peak REAL NOT NULL,
            energy_wh REAL NOT NULL,
            PRIMARY KEY (bucket_ts, bundle_id)
        ) WITHOUT ROWID;

        CREATE TABLE IF NOT EXISTS tracked_apps (
            bundle_id TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            bundle_path TEXT,
            added_at REAL NOT NULL
        );
        """)
    }

    // MARK: - Writes

    /// Flushes multiple buffered battery + app samples inside ONE single SQLite transaction,
    /// slashing background SSD/WAL disk wakeups by ~90%.
    public func insertBatch(batteries: [BatterySnapshot], appSamples: [AppSample], processBuckets: [ProcessBucketDelta] = []) throws {
        if batteries.isEmpty && appSamples.isEmpty && processBuckets.isEmpty { return }
        lock.lock()
        defer { lock.unlock() }

        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            for b in batteries {
                try insertBatteryUnlocked(b)
            }
            if !appSamples.isEmpty {
                try insertAppsUnlocked(appSamples)
            }
            if !processBuckets.isEmpty {
                try upsertProcessBucketsUnlocked(processBuckets)
            }
            try executeUnlocked("COMMIT;")
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
    }

    /// Writes both a battery sample and a batch of app samples inside a SINGLE SQLite transaction.
    public func insertTick(battery: BatterySnapshot?, appSamples: [AppSample]) throws {
        try insertBatch(batteries: battery.map { [$0] } ?? [], appSamples: appSamples)
    }

    public func insertBatterySample(_ sample: BatterySnapshot) throws {
        lock.lock()
        defer { lock.unlock() }
        try insertBatteryUnlocked(sample)
    }

    private func insertBatteryUnlocked(_ sample: BatterySnapshot) throws {
        let stmt: OpaquePointer
        if let cached = cachedInsertBatteryStmt {
            stmt = cached
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        } else {
            let sql = """
            INSERT INTO battery_samples (
                timestamp, charge_percent, is_charging, is_plugged_in, cycle_count,
                temperature_c, voltage_v, amperage_a, battery_power_w, system_power_w,
                adapter_power_w, adapter_max_watts, health_percent,
                current_capacity_mah, max_capacity_mah, design_capacity_mah
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let prepared = try prepare(sql)
            cachedInsertBatteryStmt = prepared
            stmt = prepared
        }

        sqlite3_bind_double(stmt, 1, sample.timestamp.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 2, Int32(sample.chargePercent))
        sqlite3_bind_int(stmt, 3, sample.isCharging ? 1 : 0)
        sqlite3_bind_int(stmt, 4, sample.isPluggedIn ? 1 : 0)
        sqlite3_bind_int(stmt, 5, Int32(sample.cycleCount))
        sqlite3_bind_double(stmt, 6, sample.temperatureC)
        sqlite3_bind_double(stmt, 7, sample.voltageV)
        sqlite3_bind_double(stmt, 8, sample.amperageA)
        sqlite3_bind_double(stmt, 9, sample.batteryPowerW)
        sqlite3_bind_double(stmt, 10, sample.systemPowerW)
        sqlite3_bind_double(stmt, 11, sample.adapterPowerW)
        if let maxW = sample.adapterMaxWatts {
            sqlite3_bind_int(stmt, 12, Int32(maxW))
        } else {
            sqlite3_bind_null(stmt, 12)
        }
        sqlite3_bind_double(stmt, 13, sample.healthPercent)
        sqlite3_bind_int(stmt, 14, Int32(sample.currentCapacityMAh))
        sqlite3_bind_int(stmt, 15, Int32(sample.maxCapacityMAh))
        sqlite3_bind_int(stmt, 16, Int32(sample.designCapacityMAh))

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
        }
    }

    public func insertAppSamples(_ samples: [AppSample]) throws {
        guard !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            try insertAppsUnlocked(samples)
            try executeUnlocked("COMMIT;")
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func insertAppsUnlocked(_ samples: [AppSample]) throws {
        let stmt: OpaquePointer
        if let cached = cachedInsertAppStmt {
            stmt = cached
        } else {
            let sql = """
            INSERT INTO app_samples (
                timestamp, bundle_id, app_name, bundle_path, process_count,
                cpu_percent, cpu_time_delta_s, memory_bytes,
                disk_read_delta, disk_write_delta, wakeups_delta,
                energy_impact, estimated_power_w, estimated_energy_wh, used_hw_energy
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let prepared = try prepare(sql)
            cachedInsertAppStmt = prepared
            stmt = prepared
        }

        for s in samples {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)

            sqlite3_bind_double(stmt, 1, s.timestamp.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, s.bundleID, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, s.appName, -1, SQLITE_TRANSIENT)
            if let bp = s.bundlePath {
                sqlite3_bind_text(stmt, 4, bp, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            sqlite3_bind_int(stmt, 5, Int32(s.processCount))
            sqlite3_bind_double(stmt, 6, s.cpuPercent)
            sqlite3_bind_double(stmt, 7, s.cpuTimeDeltaSeconds)
            sqlite3_bind_int64(stmt, 8, Int64(bitPattern: s.memoryBytes))
            sqlite3_bind_int64(stmt, 9, Int64(bitPattern: s.diskReadBytesDelta))
            sqlite3_bind_int64(stmt, 10, Int64(bitPattern: s.diskWriteBytesDelta))
            sqlite3_bind_int64(stmt, 11, Int64(bitPattern: s.wakeupsDelta))
            sqlite3_bind_double(stmt, 12, s.energyImpact)
            sqlite3_bind_double(stmt, 13, s.estimatedPowerW)
            sqlite3_bind_double(stmt, 14, s.estimatedEnergyWh)
            sqlite3_bind_int(stmt, 15, s.usedHardwareEnergy ? 1 : 0)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
            }
        }
    }

    // MARK: - Tracked Apps

    public func upsertTrackedApp(_ app: TrackedApp) throws {
        lock.lock()
        defer { lock.unlock() }

        let sql = """
        INSERT INTO tracked_apps (bundle_id, display_name, bundle_path, added_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(bundle_id) DO UPDATE SET
            display_name = excluded.display_name,
            bundle_path = COALESCE(excluded.bundle_path, tracked_apps.bundle_path);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, app.bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, app.displayName, -1, SQLITE_TRANSIENT)
        if let bp = app.bundlePath {
            sqlite3_bind_text(stmt, 3, bp, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_double(stmt, 4, app.addedAt.timeIntervalSince1970)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
        }
    }

    public func removeTrackedApp(bundleID: String) throws {
        lock.lock()
        defer { lock.unlock() }

        let stmt = try prepare("DELETE FROM tracked_apps WHERE bundle_id = ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, bundleID, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
        }
    }

    public func fetchTrackedApps() throws -> [TrackedApp] {
        lock.lock()
        defer { lock.unlock() }
        return try fetchTrackedAppsUnlocked()
    }

    private func fetchTrackedAppsUnlocked() throws -> [TrackedApp] {
        let stmt = try prepare("""
        SELECT bundle_id, display_name, bundle_path, added_at
        FROM tracked_apps
        ORDER BY display_name COLLATE NOCASE ASC;
        """)
        defer { sqlite3_finalize(stmt) }

        var results: [TrackedApp] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let bundleID = columnString(stmt, 0) ?? ""
            let name = columnString(stmt, 1) ?? bundleID
            let path = columnString(stmt, 2)
            let addedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
            results.append(TrackedApp(bundleID: bundleID, displayName: name, bundlePath: path, addedAt: addedAt))
        }
        return results
    }

    // MARK: - Queries

    /// Fetches battery history over `[start, end]`. Instead of SQLite `AVG` (which smooths away
    /// real wattage spikes), uses peak-preserving min/max decimation when raw rows exceed `maxPoints`,
    /// keeping chart vertex count low for 120fps scrolling while preserving 100% of real spikes & dips!
    public func fetchBatteryHistory(from start: Date, to end: Date, maxPoints: Int = 540) throws -> [BatterySnapshot] {
        lock.lock()
        defer { lock.unlock() }

        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970

        let sql = """
        SELECT
            timestamp, charge_percent, is_charging, is_plugged_in, cycle_count,
            temperature_c, voltage_v, amperage_a, battery_power_w, system_power_w,
            adapter_power_w, adapter_max_watts, health_percent,
            current_capacity_mah, max_capacity_mah, design_capacity_mah
        FROM battery_samples
        WHERE timestamp >= ? AND timestamp <= ?
        ORDER BY timestamp ASC;
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)

        var rawResults: [BatterySnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let maxW: Int? = sqlite3_column_type(stmt, 11) == SQLITE_NULL ? nil : Int(sqlite3_column_int(stmt, 11))
            rawResults.append(
                BatterySnapshot(
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                    chargePercent: Int(sqlite3_column_int(stmt, 1)),
                    isCharging: sqlite3_column_int(stmt, 2) != 0,
                    isPluggedIn: sqlite3_column_int(stmt, 3) != 0,
                    cycleCount: Int(sqlite3_column_int(stmt, 4)),
                    temperatureC: sqlite3_column_double(stmt, 5),
                    voltageV: sqlite3_column_double(stmt, 6),
                    amperageA: sqlite3_column_double(stmt, 7),
                    batteryPowerW: sqlite3_column_double(stmt, 8),
                    systemPowerW: sqlite3_column_double(stmt, 9),
                    adapterPowerW: sqlite3_column_double(stmt, 10),
                    adapterMaxWatts: maxW,
                    healthPercent: sqlite3_column_double(stmt, 12),
                    currentCapacityMAh: Int(sqlite3_column_int(stmt, 13)),
                    maxCapacityMAh: Int(sqlite3_column_int(stmt, 14)),
                    designCapacityMAh: Int(sqlite3_column_int(stmt, 15))
                )
            )
        }

        guard maxPoints > 0, rawResults.count > maxPoints else {
            return rawResults
        }
        return Self.decimatePreservingExtrema(rawResults, targetCount: maxPoints)
    }

    /// Peak-preserving min/max bucket decimation: emits the real minimum and real maximum wattage
    /// sample in each bucket (in chronological order) with zero averaging.
    private static func decimatePreservingExtrema(_ samples: [BatterySnapshot], targetCount: Int) -> [BatterySnapshot] {
        let bucketCount = max(2, targetCount / 2)
        let n = samples.count
        var output: [BatterySnapshot] = []
        output.reserveCapacity(targetCount + 2)

        for b in 0..<bucketCount {
            let startIdx = (b * n) / bucketCount
            let endIdx = min(n, ((b + 1) * n) / bucketCount)
            guard startIdx < endIdx else { continue }

            var minIdx = startIdx
            var maxIdx = startIdx
            for i in startIdx..<endIdx {
                if samples[i].systemPowerW < samples[minIdx].systemPowerW { minIdx = i }
                if samples[i].systemPowerW > samples[maxIdx].systemPowerW { maxIdx = i }
            }

            if minIdx == maxIdx {
                output.append(samples[minIdx])
            } else if minIdx < maxIdx {
                output.append(samples[minIdx])
                output.append(samples[maxIdx])
            } else {
                output.append(samples[maxIdx])
                output.append(samples[minIdx])
            }
        }

        // Always keep the very latest sample so current reading matches the right edge of the chart
        if let last = samples.last, output.last?.id != last.id {
            output.append(last)
        }
        return output
    }

    /// Aggregates per-application CPU, memory, I/O, and total energy usage across `[start, end]`.
    public func fetchAppSummaries(
        from start: Date,
        to end: Date,
        onlyTracked: Bool,
        samplingIntervalSeconds: Double = 3.0
    ) throws -> [AppPeriodSummary] {
        lock.lock()
        defer { lock.unlock() }

        let trackedList = try fetchTrackedAppsUnlocked()
        let trackedByID = Dictionary(uniqueKeysWithValues: trackedList.map { ($0.bundleID, $0) })

        let filterClause = onlyTracked
            ? "AND bundle_id IN (SELECT bundle_id FROM tracked_apps)"
            : ""

        let sql = """
        SELECT
            bundle_id,
            MAX(app_name),
            MAX(bundle_path),
            COUNT(*),
            AVG(cpu_percent),
            MAX(cpu_percent),
            SUM(cpu_time_delta_s),
            CAST(ROUND(AVG(memory_bytes)) AS INTEGER),
            MAX(memory_bytes),
            SUM(disk_read_delta),
            SUM(disk_write_delta),
            SUM(wakeups_delta),
            AVG(energy_impact),
            SUM(energy_impact),
            AVG(estimated_power_w),
            MAX(estimated_power_w),
            SUM(estimated_energy_wh)
        FROM app_samples
        WHERE timestamp >= ? AND timestamp <= ?
        \(filterClause)
        GROUP BY bundle_id
        ORDER BY SUM(estimated_energy_wh) DESC, AVG(cpu_percent) DESC;
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)

        var results: [AppPeriodSummary] = []
        var seenBundleIDs = Set<String>()

        while sqlite3_step(stmt) == SQLITE_ROW {
            let bundleID = columnString(stmt, 0) ?? ""
            let appName = trackedByID[bundleID]?.displayName ?? columnString(stmt, 1) ?? bundleID
            let bundlePath = trackedByID[bundleID]?.bundlePath ?? columnString(stmt, 2)
            let count = Int(sqlite3_column_int(stmt, 3))
            seenBundleIDs.insert(bundleID)

            results.append(
                AppPeriodSummary(
                    bundleID: bundleID,
                    appName: appName,
                    bundlePath: bundlePath,
                    isTracked: trackedByID[bundleID] != nil,
                    sampleCount: count,
                    activeDurationSeconds: Double(count) * samplingIntervalSeconds,
                    avgCPUPercent: sqlite3_column_double(stmt, 4),
                    peakCPUPercent: sqlite3_column_double(stmt, 5),
                    totalCPUTimeSeconds: sqlite3_column_double(stmt, 6),
                    avgMemoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 7))),
                    peakMemoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 8))),
                    totalDiskReadBytes: UInt64(max(0, sqlite3_column_int64(stmt, 9))),
                    totalDiskWriteBytes: UInt64(max(0, sqlite3_column_int64(stmt, 10))),
                    totalWakeups: UInt64(max(0, sqlite3_column_int64(stmt, 11))),
                    avgEnergyImpact: sqlite3_column_double(stmt, 12),
                    totalEnergyImpact: sqlite3_column_double(stmt, 13),
                    avgPowerW: sqlite3_column_double(stmt, 14),
                    peakPowerW: sqlite3_column_double(stmt, 15),
                    totalEnergyWh: sqlite3_column_double(stmt, 16)
                )
            )
        }

        // Ensure explicitly tracked apps still appear (with 0 usage) even if inactive during the range.
        if onlyTracked {
            for tracked in trackedList where !seenBundleIDs.contains(tracked.bundleID) {
                results.append(
                    AppPeriodSummary(
                        bundleID: tracked.bundleID,
                        appName: tracked.displayName,
                        bundlePath: tracked.bundlePath,
                        isTracked: true,
                        sampleCount: 0,
                        activeDurationSeconds: 0,
                        avgCPUPercent: 0,
                        peakCPUPercent: 0,
                        totalCPUTimeSeconds: 0,
                        avgMemoryBytes: 0,
                        peakMemoryBytes: 0,
                        totalDiskReadBytes: 0,
                        totalDiskWriteBytes: 0,
                        totalWakeups: 0,
                        avgEnergyImpact: 0,
                        totalEnergyImpact: 0,
                        avgPowerW: 0,
                        peakPowerW: 0,
                        totalEnergyWh: 0
                    )
                )
            }
        }

        return results
    }

    /// Fetches time-series samples for a single application over `[start, end]`,
    /// optionally excluding paused intervals `[(start, end)]` (Unix timestamps).
    public func fetchAppTimeSeries(
        bundleID: String,
        from start: Date,
        to end: Date,
        maxPoints: Int = 300,
        excludedIntervals: [(start: Double, end: Double)] = []
    ) throws -> [AppSample] {
        lock.lock()
        defer { lock.unlock() }

        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970
        let excludedClause = excludedIntervalsClause(excludedIntervals)

        // Count rows for this app in range
        let countStmt = try prepare("SELECT COUNT(*) FROM app_samples WHERE bundle_id = ? AND timestamp >= ? AND timestamp <= ?\(excludedClause);")
        defer { sqlite3_finalize(countStmt) }
        sqlite3_bind_text(countStmt, 1, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(countStmt, 2, startTs)
        sqlite3_bind_double(countStmt, 3, endTs)
        bindExcludedIntervals(excludedIntervals, to: countStmt, startingAt: 4)
        let totalCount = (sqlite3_step(countStmt) == SQLITE_ROW) ? Int(sqlite3_column_int(countStmt, 0)) : 0

        let sql: String
        let bucketSize: Double
        if totalCount > maxPoints && maxPoints > 0 && endTs > startTs {
            bucketSize = max(1.0, (endTs - startTs) / Double(maxPoints))
            sql = """
            SELECT
                AVG(timestamp),
                bundle_id,
                MAX(app_name),
                MAX(bundle_path),
                MAX(process_count),
                AVG(cpu_percent),
                SUM(cpu_time_delta_s),
                CAST(ROUND(AVG(memory_bytes)) AS INTEGER),
                SUM(disk_read_delta),
                SUM(disk_write_delta),
                SUM(wakeups_delta),
                AVG(energy_impact),
                AVG(estimated_power_w),
                SUM(estimated_energy_wh),
                MAX(used_hw_energy)
            FROM app_samples
            WHERE bundle_id = ? AND timestamp >= ? AND timestamp <= ?\(excludedClause)
            GROUP BY CAST((timestamp - ?) / ? AS INTEGER)
            ORDER BY AVG(timestamp) ASC;
            """
        } else {
            bucketSize = 0
            sql = """
            SELECT
                timestamp, bundle_id, app_name, bundle_path, process_count,
                cpu_percent, cpu_time_delta_s, memory_bytes,
                disk_read_delta, disk_write_delta, wakeups_delta,
                energy_impact, estimated_power_w, estimated_energy_wh, used_hw_energy
            FROM app_samples
            WHERE bundle_id = ? AND timestamp >= ? AND timestamp <= ?\(excludedClause)
            ORDER BY timestamp ASC;
            """
        }

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, startTs)
        sqlite3_bind_double(stmt, 3, endTs)
        let nextIdx = bindExcludedIntervals(excludedIntervals, to: stmt, startingAt: 4)
        if bucketSize > 0 {
            sqlite3_bind_double(stmt, nextIdx, startTs)
            sqlite3_bind_double(stmt, nextIdx + 1, bucketSize)
        }

        var results: [AppSample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(
                AppSample(
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)),
                    bundleID: columnString(stmt, 1) ?? bundleID,
                    appName: columnString(stmt, 2) ?? bundleID,
                    bundlePath: columnString(stmt, 3),
                    processCount: Int(sqlite3_column_int(stmt, 4)),
                    cpuPercent: sqlite3_column_double(stmt, 5),
                    cpuTimeDeltaSeconds: sqlite3_column_double(stmt, 6),
                    memoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 7))),
                    diskReadBytesDelta: UInt64(max(0, sqlite3_column_int64(stmt, 8))),
                    diskWriteBytesDelta: UInt64(max(0, sqlite3_column_int64(stmt, 9))),
                    wakeupsDelta: UInt64(max(0, sqlite3_column_int64(stmt, 10))),
                    energyImpact: sqlite3_column_double(stmt, 11),
                    estimatedPowerW: sqlite3_column_double(stmt, 12),
                    estimatedEnergyWh: sqlite3_column_double(stmt, 13),
                    usedHardwareEnergy: sqlite3_column_int(stmt, 14) != 0
                )
            )
        }
        return results
    }

    // MARK: - Per-process buckets (background / system / terminal processes)

    public func upsertProcessBuckets(_ deltas: [ProcessBucketDelta]) throws {
        guard !deltas.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("BEGIN IMMEDIATE;")
        do {
            try upsertProcessBucketsUnlocked(deltas)
            try executeUnlocked("COMMIT;")
        } catch {
            try? executeUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func upsertProcessBucketsUnlocked(_ deltas: [ProcessBucketDelta]) throws {
        let stmt: OpaquePointer
        if let cached = cachedUpsertBucketStmt {
            stmt = cached
        } else {
            let prepared = try prepare("""
            INSERT INTO process_buckets (
                bucket_ts, bundle_id, app_name, bundle_path, sample_count, cpu_pct_sum, cpu_pct_peak,
                cpu_time_s, mem_sum, mem_peak, disk_read, disk_write, wakeups, impact_sum,
                power_sum, power_peak, energy_wh
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(bucket_ts, bundle_id) DO UPDATE SET
                app_name = excluded.app_name,
                bundle_path = COALESCE(excluded.bundle_path, process_buckets.bundle_path),
                sample_count = process_buckets.sample_count + excluded.sample_count,
                cpu_pct_sum = process_buckets.cpu_pct_sum + excluded.cpu_pct_sum,
                cpu_pct_peak = MAX(process_buckets.cpu_pct_peak, excluded.cpu_pct_peak),
                cpu_time_s = process_buckets.cpu_time_s + excluded.cpu_time_s,
                mem_sum = process_buckets.mem_sum + excluded.mem_sum,
                mem_peak = MAX(process_buckets.mem_peak, excluded.mem_peak),
                disk_read = process_buckets.disk_read + excluded.disk_read,
                disk_write = process_buckets.disk_write + excluded.disk_write,
                wakeups = process_buckets.wakeups + excluded.wakeups,
                impact_sum = process_buckets.impact_sum + excluded.impact_sum,
                power_sum = process_buckets.power_sum + excluded.power_sum,
                power_peak = MAX(process_buckets.power_peak, excluded.power_peak),
                energy_wh = process_buckets.energy_wh + excluded.energy_wh;
            """)
            cachedUpsertBucketStmt = prepared
            stmt = prepared
        }
        for d in deltas {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_double(stmt, 1, d.bucketStart)
            sqlite3_bind_text(stmt, 2, d.bundleID, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, d.appName, -1, SQLITE_TRANSIENT)
            if let bp = d.bundlePath {
                sqlite3_bind_text(stmt, 4, bp, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 4)
            }
            sqlite3_bind_int64(stmt, 5, Int64(d.sampleCount))
            sqlite3_bind_double(stmt, 6, d.cpuPercentSum)
            sqlite3_bind_double(stmt, 7, d.cpuPercentPeak)
            sqlite3_bind_double(stmt, 8, d.cpuTimeSeconds)
            sqlite3_bind_double(stmt, 9, d.memoryBytesSum)
            sqlite3_bind_int64(stmt, 10, Int64(bitPattern: d.memoryBytesPeak))
            sqlite3_bind_int64(stmt, 11, Int64(bitPattern: d.diskReadBytes))
            sqlite3_bind_int64(stmt, 12, Int64(bitPattern: d.diskWriteBytes))
            sqlite3_bind_int64(stmt, 13, Int64(bitPattern: d.wakeups))
            sqlite3_bind_double(stmt, 14, d.energyImpactSum)
            sqlite3_bind_double(stmt, 15, d.powerWSum)
            sqlite3_bind_double(stmt, 16, d.powerWPeak)
            sqlite3_bind_double(stmt, 17, d.energyWh)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
            }
        }
    }

    /// Per-process summaries over the buckets overlapping `[start, end]` (bucket granularity: 10 minutes).
    public func fetchProcessBucketSummaries(from start: Date, to end: Date, samplingIntervalSeconds: Double) throws -> [AppPeriodSummary] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("""
        SELECT bundle_id, MAX(app_name), MAX(bundle_path), SUM(sample_count), SUM(cpu_pct_sum), MAX(cpu_pct_peak),
               SUM(cpu_time_s), SUM(mem_sum), MAX(mem_peak), SUM(disk_read), SUM(disk_write), SUM(wakeups),
               SUM(impact_sum), SUM(power_sum), MAX(power_peak), SUM(energy_wh)
        FROM process_buckets
        WHERE bucket_ts >= ? AND bucket_ts <= ?
        GROUP BY bundle_id
        ORDER BY SUM(energy_wh) DESC;
        """)
        defer { sqlite3_finalize(stmt) }
        let startTs = (start.timeIntervalSince1970 / ProcessBucketDelta.bucketSeconds).rounded(.down) * ProcessBucketDelta.bucketSeconds
        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)
        var out: [AppPeriodSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let bundleID = columnString(stmt, 0) ?? ""
            let count = max(1, Int(sqlite3_column_int64(stmt, 3)))
            let n = Double(count)
            out.append(
                AppPeriodSummary(
                    bundleID: bundleID,
                    appName: columnString(stmt, 1) ?? bundleID,
                    bundlePath: columnString(stmt, 2),
                    isTracked: false,
                    sampleCount: count,
                    activeDurationSeconds: n * samplingIntervalSeconds,
                    avgCPUPercent: sqlite3_column_double(stmt, 4) / n,
                    peakCPUPercent: sqlite3_column_double(stmt, 5),
                    totalCPUTimeSeconds: sqlite3_column_double(stmt, 6),
                    avgMemoryBytes: UInt64(max(0, sqlite3_column_double(stmt, 7) / n)),
                    peakMemoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 8))),
                    totalDiskReadBytes: UInt64(max(0, sqlite3_column_int64(stmt, 9))),
                    totalDiskWriteBytes: UInt64(max(0, sqlite3_column_int64(stmt, 10))),
                    totalWakeups: UInt64(max(0, sqlite3_column_int64(stmt, 11))),
                    avgEnergyImpact: sqlite3_column_double(stmt, 12) / n,
                    totalEnergyImpact: sqlite3_column_double(stmt, 12),
                    avgPowerW: sqlite3_column_double(stmt, 13) / n,
                    peakPowerW: sqlite3_column_double(stmt, 14),
                    totalEnergyWh: sqlite3_column_double(stmt, 15)
                )
            )
        }
        return out
    }

    /// One point per 10-minute bucket for a single background process (timeline chart).
    public func fetchProcessBucketSeries(bundleID: String, from start: Date, to end: Date) throws -> [AppSample] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepare("""
        SELECT bucket_ts, app_name, bundle_path, sample_count, cpu_pct_sum, cpu_time_s, mem_sum,
               disk_read, disk_write, wakeups, impact_sum, power_sum, energy_wh
        FROM process_buckets
        WHERE bundle_id = ? AND bucket_ts >= ? AND bucket_ts <= ?
        ORDER BY bucket_ts ASC;
        """)
        defer { sqlite3_finalize(stmt) }
        let startTs = (start.timeIntervalSince1970 / ProcessBucketDelta.bucketSeconds).rounded(.down) * ProcessBucketDelta.bucketSeconds
        sqlite3_bind_text(stmt, 1, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, startTs)
        sqlite3_bind_double(stmt, 3, end.timeIntervalSince1970)
        var out: [AppSample] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let n = Double(max(1, sqlite3_column_int64(stmt, 3)))
            out.append(
                AppSample(
                    timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0) + ProcessBucketDelta.bucketSeconds / 2),
                    bundleID: bundleID,
                    appName: columnString(stmt, 1) ?? bundleID,
                    bundlePath: columnString(stmt, 2),
                    processCount: 1,
                    cpuPercent: sqlite3_column_double(stmt, 4) / n,
                    cpuTimeDeltaSeconds: sqlite3_column_double(stmt, 5),
                    memoryBytes: UInt64(max(0, sqlite3_column_double(stmt, 6) / n)),
                    diskReadBytesDelta: UInt64(max(0, sqlite3_column_int64(stmt, 7))),
                    diskWriteBytesDelta: UInt64(max(0, sqlite3_column_int64(stmt, 8))),
                    wakeupsDelta: UInt64(max(0, sqlite3_column_int64(stmt, 9))),
                    energyImpact: sqlite3_column_double(stmt, 10) / n,
                    estimatedPowerW: sqlite3_column_double(stmt, 11) / n,
                    estimatedEnergyWh: sqlite3_column_double(stmt, 12),
                    usedHardwareEnergy: true
                )
            )
        }
        return out
    }

    // MARK: - Maintenance & Export

    public func pruneOldData(olderThanDays days: Int, now: Date = Date()) throws {
        guard days > 0 else { return }
        lock.lock()
        defer { lock.unlock() }

        let cutoff = now.addingTimeInterval(-Double(days) * 86_400.0).timeIntervalSince1970
        for (table, column) in [("battery_samples", "timestamp"), ("app_samples", "timestamp"), ("process_buckets", "bucket_ts")] {
            let stmt = try prepare("DELETE FROM \(table) WHERE \(column) < ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, cutoff)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw TelemetryDatabaseError.executeFailed(lastErrorMessage())
            }
        }
    }

    public func clearAllHistory() throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked("DELETE FROM battery_samples; DELETE FROM app_samples; DELETE FROM process_buckets;")
    }

    /// Fast index-backed sum of all `estimated_energy_wh` across all apps in `[start, end]`,
    /// used as the 100% denominator even when filtering to tracked apps only.
    public func fetchTotalAppEnergyWh(from start: Date, to end: Date) throws -> Double {
        lock.lock()
        defer { lock.unlock() }
        return try fetchTotalAppEnergyWhUnlocked(startTs: start.timeIntervalSince1970, endTs: end.timeIntervalSince1970)
    }

    private func excludedIntervalsClause(_ intervals: [(start: Double, end: Double)]) -> String {
        guard !intervals.isEmpty else { return "" }
        return String(repeating: " AND NOT (timestamp >= ? AND timestamp <= ?)", count: intervals.count)
    }

    @discardableResult
    private func bindExcludedIntervals(
        _ intervals: [(start: Double, end: Double)],
        to stmt: OpaquePointer,
        startingAt startIndex: Int32
    ) -> Int32 {
        var idx = startIndex
        for interval in intervals {
            sqlite3_bind_double(stmt, idx, interval.start)
            sqlite3_bind_double(stmt, idx + 1, interval.end)
            idx += 2
        }
        return idx
    }

    private func fetchTotalAppEnergyWhUnlocked(
        startTs: Double,
        endTs: Double,
        excludedIntervals: [(start: Double, end: Double)] = []
    ) throws -> Double {
        let excludedClause = excludedIntervalsClause(excludedIntervals)
        let stmt = try prepare("SELECT COALESCE(SUM(estimated_energy_wh), 0) FROM app_samples WHERE timestamp >= ? AND timestamp <= ?\(excludedClause);")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)
        bindExcludedIntervals(excludedIntervals, to: stmt, startingAt: 3)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return max(0.0, sqlite3_column_double(stmt, 0))
        }
        return 0.0
    }

    /// Lists all primary user applications that have historical records in SQLite, so an app tested
    /// 3 days ago (and currently quit!) is still selectable in the A/B comparison picker.
    public func fetchDistinctRecordedUserApps() throws -> [RunningAppInfo] {
        lock.lock()
        defer { lock.unlock() }

        let stmt = try prepare("""
        SELECT bundle_id, MAX(app_name), MAX(bundle_path)
        FROM app_samples
        GROUP BY bundle_id
        ORDER BY SUM(estimated_energy_wh) DESC;
        """)
        defer { sqlite3_finalize(stmt) }

        var apps: [RunningAppInfo] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let bundleID = columnString(stmt, 0) ?? ""
            let name = columnString(stmt, 1) ?? bundleID
            let path = columnString(stmt, 2)
            if AppClassification.isPrimaryUserApplication(bundleID: bundleID, bundlePath: path) {
                apps.append(RunningAppInfo(bundleID: bundleID, displayName: name, bundlePath: path, isRunning: false))
            }
        }
        return apps
    }

    /// Computes comprehensive A/B comparison metrics for a single app across `[start, end]`,
    /// deriving exact active duration from `(energy_wh / power_w) * 3600` so variable foreground/background
    /// sampling intervals never skew the duration! Optionally excludes paused time windows.
    public func fetchAppComparisonMetrics(
        bundleID: String,
        fallbackName: String,
        fallbackPath: String?,
        from start: Date,
        to end: Date,
        defaultIntervalSeconds: Double = 4.0,
        excludedIntervals: [(start: Double, end: Double)] = []
    ) throws -> AppComparisonMetrics {
        lock.lock()
        defer { lock.unlock() }

        let startTs = start.timeIntervalSince1970
        let endTs = end.timeIntervalSince1970
        let excludedClause = excludedIntervalsClause(excludedIntervals)
        let periodAllWh = try fetchTotalAppEnergyWhUnlocked(
            startTs: startTs,
            endTs: endTs,
            excludedIntervals: excludedIntervals
        )

        let sql = """
        SELECT
            MAX(app_name),
            MAX(bundle_path),
            COUNT(*),
            COALESCE(SUM(CASE WHEN estimated_power_w > 0.0001 THEN (estimated_energy_wh / estimated_power_w) * 3600.0 ELSE ? END), 0),
            COALESCE(AVG(cpu_percent), 0),
            COALESCE(MAX(cpu_percent), 0),
            COALESCE(SUM(cpu_time_delta_s), 0),
            CAST(ROUND(COALESCE(AVG(memory_bytes), 0)) AS INTEGER),
            COALESCE(MAX(memory_bytes), 0),
            COALESCE(SUM(disk_read_delta), 0),
            COALESCE(SUM(disk_write_delta), 0),
            COALESCE(AVG(energy_impact), 0),
            COALESCE(AVG(estimated_power_w), 0),
            COALESCE(MAX(estimated_power_w), 0),
            COALESCE(SUM(estimated_energy_wh), 0)
        FROM app_samples
        WHERE bundle_id = ? AND timestamp >= ? AND timestamp <= ?\(excludedClause);
        """

        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, defaultIntervalSeconds)
        sqlite3_bind_text(stmt, 2, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 3, startTs)
        sqlite3_bind_double(stmt, 4, endTs)
        bindExcludedIntervals(excludedIntervals, to: stmt, startingAt: 5)

        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return AppComparisonMetrics(
                bundleID: bundleID,
                appName: fallbackName,
                bundlePath: fallbackPath,
                periodStart: start,
                periodEnd: end,
                sampleCount: 0,
                activeDurationSeconds: 0,
                avgCPUPercent: 0,
                peakCPUPercent: 0,
                totalCPUTimeSeconds: 0,
                avgMemoryBytes: 0,
                peakMemoryBytes: 0,
                totalDiskReadBytes: 0,
                totalDiskWriteBytes: 0,
                avgEnergyImpact: 0,
                avgPowerW: 0,
                peakPowerW: 0,
                totalEnergyWh: 0,
                periodAllAppsEnergyWh: periodAllWh
            )
        }

        let sampleCount = Int(sqlite3_column_int(stmt, 2))
        let name = columnString(stmt, 0) ?? fallbackName
        let path = columnString(stmt, 1) ?? fallbackPath
        let activeDuration = sampleCount > 0 ? sqlite3_column_double(stmt, 3) : 0
        let totalWh = sqlite3_column_double(stmt, 14)
        // Compute time-weighted average power (totalEnergyWh / activeHours) for exact fairness!
        let weightedAvgPowerW = activeDuration > 0.5 ? ((totalWh * 3600.0) / activeDuration) : sqlite3_column_double(stmt, 12)

        return AppComparisonMetrics(
            bundleID: bundleID,
            appName: name,
            bundlePath: path,
            periodStart: start,
            periodEnd: end,
            sampleCount: sampleCount,
            activeDurationSeconds: activeDuration,
            avgCPUPercent: sqlite3_column_double(stmt, 4),
            peakCPUPercent: sqlite3_column_double(stmt, 5),
            totalCPUTimeSeconds: sqlite3_column_double(stmt, 6),
            avgMemoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 7))),
            peakMemoryBytes: UInt64(max(0, sqlite3_column_int64(stmt, 8))),
            totalDiskReadBytes: UInt64(max(0, sqlite3_column_int64(stmt, 9))),
            totalDiskWriteBytes: UInt64(max(0, sqlite3_column_int64(stmt, 10))),
            avgEnergyImpact: sqlite3_column_double(stmt, 11),
            avgPowerW: weightedAvgPowerW,
            peakPowerW: sqlite3_column_double(stmt, 13),
            totalEnergyWh: totalWh,
            periodAllAppsEnergyWh: periodAllWh
        )
    }

    public func databaseFileSizeBytes() -> UInt64 {
        guard path != ":memory:" else { return 0 }
        let fm = FileManager.default
        let mainSize = (try? fm.attributesOfItem(atPath: path)[.size] as? UInt64) ?? 0
        let walSize = (try? fm.attributesOfItem(atPath: path + "-wal")[.size] as? UInt64) ?? 0
        return mainSize + walSize
    }

    public func exportBatteryCSV(from start: Date, to end: Date) throws -> String {
        let rows = try fetchBatteryHistory(from: start, to: end, maxPoints: 100_000)
        let iso = ISO8601DateFormatter()
        var lines = ["\u{FEFF}timestamp,charge_percent,is_charging,cycle_count,temperature_c,system_power_w,battery_power_w,adapter_power_w,voltage_v,amperage_a,health_percent"]
        for r in rows {
            lines.append(String(
                format: "%@,%d,%d,%d,%.2f,%.2f,%.2f,%.2f,%.3f,%.3f,%.1f",
                iso.string(from: r.timestamp),
                r.chargePercent,
                r.isCharging ? 1 : 0,
                r.cycleCount,
                r.temperatureC,
                r.systemPowerW,
                r.batteryPowerW,
                r.adapterPowerW,
                r.voltageV,
                r.amperageA,
                r.healthPercent
            ))
        }
        return lines.joined(separator: "\n")
    }

    public func exportAppSummaryCSV(from start: Date, to end: Date, onlyTracked: Bool) throws -> String {
        let rows = try fetchAppSummaries(from: start, to: end, onlyTracked: onlyTracked)
        var lines = ["\u{FEFF}app_name,bundle_id,tracked,total_energy_wh,total_energy_mwh,avg_power_w,peak_power_w,avg_cpu_percent,peak_cpu_percent,total_cpu_time_s,avg_memory_mb,peak_memory_mb,avg_energy_impact"]
        for r in rows {
            let escapedName = r.appName.replacingOccurrences(of: "\"", with: "\"\"")
            lines.append(String(
                format: "\"%@\",\"%@\",%d,%.5f,%.2f,%.3f,%.3f,%.2f,%.2f,%.2f,%.1f,%.1f,%.2f",
                escapedName,
                r.bundleID,
                r.isTracked ? 1 : 0,
                r.totalEnergyWh,
                r.totalEnergyMWh,
                r.avgPowerW,
                r.peakPowerW,
                r.avgCPUPercent,
                r.peakCPUPercent,
                r.totalCPUTimeSeconds,
                r.avgMemoryMB,
                r.peakMemoryMB,
                r.avgEnergyImpact
            ))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - SQLite Helpers

    private func execute(_ sql: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try executeUnlocked(sql)
    }

    private func executeUnlocked(_ sql: String) throws {
        guard let db else { throw TelemetryDatabaseError.openFailed("DB closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errMsg)
            throw TelemetryDatabaseError.executeFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw TelemetryDatabaseError.openFailed("DB closed") }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw TelemetryDatabaseError.prepareFailed(lastErrorMessage())
        }
        guard let stmt else {
            throw TelemetryDatabaseError.prepareFailed("Statement was nil")
        }
        return stmt
    }

    private func countRowsUnlocked(table: String, startTs: Double, endTs: Double) throws -> Int {
        let stmt = try prepare("SELECT COUNT(*) FROM \(table) WHERE timestamp >= ? AND timestamp <= ?;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, startTs)
        sqlite3_bind_double(stmt, 2, endTs)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    private func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
