import Foundation

/// Additive per-process totals for one 10-minute bucket; upserted (summed) into `process_buckets`.
public struct ProcessBucketDelta: Sendable, Equatable {
    public static let bucketSeconds: Double = 600
    public static let minorBundleID = "process.__minor__"
    public static let minorDisplayName = "기타 작은 프로세스"
    /// Pseudo row for pre-v1.3 history that was only stored as a single total.
    public static let legacyBundleID = "process.__legacy__"

    public let bucketStart: Double
    public let bundleID: String
    public var appName: String
    public var bundlePath: String?
    public var sampleCount: Int = 0
    public var cpuPercentSum: Double = 0
    public var cpuPercentPeak: Double = 0
    public var cpuTimeSeconds: Double = 0
    public var memoryBytesSum: Double = 0
    public var memoryBytesPeak: UInt64 = 0
    public var diskReadBytes: UInt64 = 0
    public var diskWriteBytes: UInt64 = 0
    public var wakeups: UInt64 = 0
    public var energyImpactSum: Double = 0
    public var powerWSum: Double = 0
    public var powerWPeak: Double = 0
    public var energyWh: Double = 0

    public init(bucketStart: Double, bundleID: String, appName: String, bundlePath: String?) {
        self.bucketStart = bucketStart
        self.bundleID = bundleID
        self.appName = appName
        self.bundlePath = bundlePath
    }

    public static func bucketStart(for date: Date) -> Double {
        (date.timeIntervalSince1970 / bucketSeconds).rounded(.down) * bucketSeconds
    }

    public mutating func add(_ s: AppSample) {
        sampleCount += 1
        cpuPercentSum += s.cpuPercent
        cpuPercentPeak = max(cpuPercentPeak, s.cpuPercent)
        cpuTimeSeconds += s.cpuTimeDeltaSeconds
        memoryBytesSum += Double(s.memoryBytes)
        memoryBytesPeak = max(memoryBytesPeak, s.memoryBytes)
        diskReadBytes &+= s.diskReadBytesDelta
        diskWriteBytes &+= s.diskWriteBytesDelta
        wakeups &+= s.wakeupsDelta
        energyImpactSum += s.energyImpact
        powerWSum += s.estimatedPowerW
        powerWPeak = max(powerWPeak, s.estimatedPowerW)
        energyWh += s.estimatedEnergyWh
    }

    public mutating func merge(_ o: ProcessBucketDelta) {
        sampleCount += o.sampleCount
        cpuPercentSum += o.cpuPercentSum
        cpuPercentPeak = max(cpuPercentPeak, o.cpuPercentPeak)
        cpuTimeSeconds += o.cpuTimeSeconds
        memoryBytesSum += o.memoryBytesSum
        memoryBytesPeak = max(memoryBytesPeak, o.memoryBytesPeak)
        diskReadBytes &+= o.diskReadBytes
        diskWriteBytes &+= o.diskWriteBytes
        wakeups &+= o.wakeups
        energyImpactSum += o.energyImpactSum
        powerWSum += o.powerWSum
        powerWPeak = max(powerWPeak, o.powerWPeak)
        energyWh += o.energyWh
    }
}

/// In-memory accumulator between SQLite flushes (≤45 s). Keeps at most `maxRowsPerFlush` named
/// processes per bucket per flush; the long tail is folded into one "기타 작은 프로세스" row so
/// totals stay exact while the DB stays tiny (≈ tens of rows per 10 minutes).
public struct ProcessBucketAccumulator: Sendable {
    public let maxRowsPerFlush: Int
    private var pending: [String: ProcessBucketDelta] = [:]

    public init(maxRowsPerFlush: Int = 40) {
        self.maxRowsPerFlush = maxRowsPerFlush
        pending.reserveCapacity(256)
    }

    public var isEmpty: Bool { pending.isEmpty }

    public mutating func add(_ s: AppSample) {
        let bucket = ProcessBucketDelta.bucketStart(for: s.timestamp)
        let key = s.bundleID
        if var d = pending[key], d.bucketStart == bucket {
            d.add(s)
            pending[key] = d
        } else if pending[key] != nil {
            // Bucket boundary crossed mid-flush: keep the older bucket under a composite key.
            let oldKey = key + "\u{1F}" + String(Int(pending[key]!.bucketStart))
            pending[oldKey] = pending[key]
            var d = ProcessBucketDelta(bucketStart: bucket, bundleID: s.bundleID, appName: s.appName, bundlePath: s.bundlePath)
            d.add(s)
            pending[key] = d
        } else {
            var d = ProcessBucketDelta(bucketStart: bucket, bundleID: s.bundleID, appName: s.appName, bundlePath: s.bundlePath)
            d.add(s)
            pending[key] = d
        }
    }

    /// Returns rows to upsert and clears the accumulator.
    public mutating func drain() -> [ProcessBucketDelta] {
        guard !pending.isEmpty else { return [] }
        var byBucket: [Double: [ProcessBucketDelta]] = [:]
        for d in pending.values { byBucket[d.bucketStart, default: []].append(d) }
        pending.removeAll(keepingCapacity: true)

        var out: [ProcessBucketDelta] = []
        for (bucket, rows) in byBucket {
            let sorted = rows.sorted { $0.energyWh > $1.energyWh }
            out.append(contentsOf: sorted.prefix(maxRowsPerFlush))
            if sorted.count > maxRowsPerFlush {
                var minor = ProcessBucketDelta(bucketStart: bucket, bundleID: ProcessBucketDelta.minorBundleID,
                                               appName: ProcessBucketDelta.minorDisplayName, bundlePath: nil)
                for d in sorted.dropFirst(maxRowsPerFlush) { minor.merge(d) }
                // `sampleCount` is per-process; for the folded row keep the max so "active time" stays sane.
                minor.sampleCount = sorted.dropFirst(maxRowsPerFlush).map(\.sampleCount).max() ?? 0
                out.append(minor)
            }
        }
        return out
    }
}

extension AppPeriodSummary {
    /// Same row with energy/power rescaled (used to reconcile 10-minute buckets with exact range totals).
    public func scaledEnergy(by factor: Double) -> AppPeriodSummary {
        AppPeriodSummary(
            bundleID: bundleID, appName: appName, bundlePath: bundlePath, isTracked: isTracked,
            sampleCount: sampleCount, activeDurationSeconds: activeDurationSeconds,
            avgCPUPercent: avgCPUPercent, peakCPUPercent: peakCPUPercent, totalCPUTimeSeconds: totalCPUTimeSeconds,
            avgMemoryBytes: avgMemoryBytes, peakMemoryBytes: peakMemoryBytes,
            totalDiskReadBytes: totalDiskReadBytes, totalDiskWriteBytes: totalDiskWriteBytes, totalWakeups: totalWakeups,
            avgEnergyImpact: avgEnergyImpact, totalEnergyImpact: totalEnergyImpact,
            avgPowerW: avgPowerW * factor, peakPowerW: peakPowerW * factor, totalEnergyWh: totalEnergyWh * factor
        )
    }
}
