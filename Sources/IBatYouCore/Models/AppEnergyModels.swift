import Foundation

/// An application explicitly selected by the user to track closely.
public struct TrackedApp: Sendable, Identifiable, Equatable, Hashable, Codable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String
    public let bundlePath: String?
    public let addedAt: Date

    public init(bundleID: String, displayName: String, bundlePath: String? = nil, addedAt: Date = Date()) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.addedAt = addedAt
    }
}

/// A single sampling tick's aggregated resource and energy metrics for one app bundle.
public struct AppSample: Sendable, Identifiable, Equatable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let bundleID: String
    public let appName: String
    public let bundlePath: String?
    public let processCount: Int
    /// Sum of CPU% across cores for all processes in this bundle during the interval.
    public let cpuPercent: Double
    /// CPU time consumed in seconds during the sampling interval.
    public let cpuTimeDeltaSeconds: Double
    /// Combined physical memory footprint (`ri_phys_footprint`) in bytes.
    public let memoryBytes: UInt64
    public let diskReadBytesDelta: UInt64
    public let diskWriteBytesDelta: UInt64
    public let wakeupsDelta: UInt64
    /// Activity Monitor-style Energy Impact score for the interval.
    public let energyImpact: Double
    /// Estimated average power draw (Watts) during this interval.
    public let estimatedPowerW: Double
    /// Estimated energy consumed (Watt-hours) during this interval.
    public let estimatedEnergyWh: Double
    /// Whether hardware `ri_energy_nj` counters contributed directly to the energy figure.
    public let usedHardwareEnergy: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        bundleID: String,
        appName: String,
        bundlePath: String? = nil,
        processCount: Int,
        cpuPercent: Double,
        cpuTimeDeltaSeconds: Double,
        memoryBytes: UInt64,
        diskReadBytesDelta: UInt64,
        diskWriteBytesDelta: UInt64,
        wakeupsDelta: UInt64,
        energyImpact: Double,
        estimatedPowerW: Double,
        estimatedEnergyWh: Double,
        usedHardwareEnergy: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.bundleID = bundleID
        self.appName = appName
        self.bundlePath = bundlePath
        self.processCount = processCount
        self.cpuPercent = cpuPercent
        self.cpuTimeDeltaSeconds = cpuTimeDeltaSeconds
        self.memoryBytes = memoryBytes
        self.diskReadBytesDelta = diskReadBytesDelta
        self.diskWriteBytesDelta = diskWriteBytesDelta
        self.wakeupsDelta = wakeupsDelta
        self.energyImpact = energyImpact
        self.estimatedPowerW = estimatedPowerW
        self.estimatedEnergyWh = estimatedEnergyWh
        self.usedHardwareEnergy = usedHardwareEnergy
    }

    public var memoryMB: Double {
        Double(memoryBytes) / (1024.0 * 1024.0)
    }

    public var energyMWh: Double {
        estimatedEnergyWh * 1000.0
    }
}

/// Aggregated statistics for a single application over a user-selected time range.
public struct AppPeriodSummary: Sendable, Identifiable, Equatable, Hashable {
    public var id: String { bundleID }
    public let bundleID: String
    public let appName: String
    public let bundlePath: String?
    public let isTracked: Bool
    public let sampleCount: Int
    public let activeDurationSeconds: Double
    public let avgCPUPercent: Double
    public let peakCPUPercent: Double
    public let totalCPUTimeSeconds: Double
    public let avgMemoryBytes: UInt64
    public let peakMemoryBytes: UInt64
    public let totalDiskReadBytes: UInt64
    public let totalDiskWriteBytes: UInt64
    public let totalWakeups: UInt64
    public let avgEnergyImpact: Double
    public let totalEnergyImpact: Double
    public let avgPowerW: Double
    public let peakPowerW: Double
    public let totalEnergyWh: Double

    public init(
        bundleID: String,
        appName: String,
        bundlePath: String?,
        isTracked: Bool,
        sampleCount: Int,
        activeDurationSeconds: Double,
        avgCPUPercent: Double,
        peakCPUPercent: Double,
        totalCPUTimeSeconds: Double,
        avgMemoryBytes: UInt64,
        peakMemoryBytes: UInt64,
        totalDiskReadBytes: UInt64,
        totalDiskWriteBytes: UInt64,
        totalWakeups: UInt64,
        avgEnergyImpact: Double,
        totalEnergyImpact: Double,
        avgPowerW: Double,
        peakPowerW: Double,
        totalEnergyWh: Double
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.bundlePath = bundlePath
        self.isTracked = isTracked
        self.sampleCount = sampleCount
        self.activeDurationSeconds = activeDurationSeconds
        self.avgCPUPercent = avgCPUPercent
        self.peakCPUPercent = peakCPUPercent
        self.totalCPUTimeSeconds = totalCPUTimeSeconds
        self.avgMemoryBytes = avgMemoryBytes
        self.peakMemoryBytes = peakMemoryBytes
        self.totalDiskReadBytes = totalDiskReadBytes
        self.totalDiskWriteBytes = totalDiskWriteBytes
        self.totalWakeups = totalWakeups
        self.avgEnergyImpact = avgEnergyImpact
        self.totalEnergyImpact = totalEnergyImpact
        self.avgPowerW = avgPowerW
        self.peakPowerW = peakPowerW
        self.totalEnergyWh = totalEnergyWh
    }

    public var totalEnergyMWh: Double {
        totalEnergyWh * 1000.0
    }

    public var avgMemoryMB: Double {
        Double(avgMemoryBytes) / (1024.0 * 1024.0)
    }

    public var peakMemoryMB: Double {
        Double(peakMemoryBytes) / (1024.0 * 1024.0)
    }

    /// Approximate percentage of a full battery charge consumed by this app over the period.
    public func batteryPercentConsumed(fullBatteryWh: Double) -> Double {
        guard fullBatteryWh > 0 else { return 0 }
        return (totalEnergyWh / fullBatteryWh) * 100.0
    }
}

/// Discovered running or installed macOS application candidate for tracking.
public struct RunningAppInfo: Sendable, Identifiable, Equatable, Hashable {
    public var id: String { bundleID }
    public let bundleID: String
    public let displayName: String
    public let bundlePath: String?
    public let isRunning: Bool

    public init(bundleID: String, displayName: String, bundlePath: String?, isRunning: Bool) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.isRunning = isRunning
    }
}

/// Supported UI languages (auto-detects macOS language on first launch, user-switchable in Settings).
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case korean = "ko"
    case english = "en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .korean: return "한국어"
        case .english: return "English"
        }
    }

    public var locale: Locale {
        switch self {
        case .korean: return Locale(identifier: "ko_KR")
        case .english: return Locale(identifier: "en_US")
        }
    }

    public static var systemDefault: AppLanguage {
        let first = Locale.preferredLanguages.first?.lowercased() ?? "ko"
        return first.hasPrefix("ko") ? .korean : .english
    }
}

/// Time window presets for dashboard graphs and per-app analytics.
public enum TimeRangePreset: String, CaseIterable, Identifiable, Sendable {
    case last15Minutes = "15분"
    case last30Minutes = "30분"
    case last1Hour = "1시간"
    case last6Hours = "6시간"
    case today = "오늘"
    case last24Hours = "24시간"
    case last7Days = "7일"
    case custom = "직접 지정"

    public var id: String { rawValue }

    public func title(in language: AppLanguage) -> String {
        guard language == .english else { return rawValue }
        switch self {
        case .last15Minutes: return "15m"
        case .last30Minutes: return "30m"
        case .last1Hour: return "1h"
        case .last6Hours: return "6h"
        case .today: return "Today"
        case .last24Hours: return "24h"
        case .last7Days: return "7d"
        case .custom: return "Custom"
        }
    }

    public func dateInterval(now: Date = Date(), customStart: Date? = nil, customEnd: Date? = nil) -> DateInterval {
        let calendar = Calendar.current
        switch self {
        case .last15Minutes:
            return DateInterval(start: now.addingTimeInterval(-15 * 60), end: now)
        case .last30Minutes:
            return DateInterval(start: now.addingTimeInterval(-30 * 60), end: now)
        case .last1Hour:
            return DateInterval(start: now.addingTimeInterval(-60 * 60), end: now)
        case .last6Hours:
            return DateInterval(start: now.addingTimeInterval(-6 * 60 * 60), end: now)
        case .today:
            let start = calendar.startOfDay(for: now)
            return DateInterval(start: start, end: max(now, start.addingTimeInterval(1)))
        case .last24Hours:
            return DateInterval(start: now.addingTimeInterval(-24 * 60 * 60), end: now)
        case .last7Days:
            return DateInterval(start: now.addingTimeInterval(-7 * 24 * 60 * 60), end: now)
        case .custom:
            let end = customEnd ?? now
            let start = min(customStart ?? end.addingTimeInterval(-3600), end.addingTimeInterval(-60))
            return DateInterval(start: start, end: end)
        }
    }
}

/// Presets tailored for multi-day A/B application comparison experiments.
public enum ComparisonPeriodPreset: String, CaseIterable, Identifiable, Sendable {
    case today = "오늘"
    case yesterday = "어제"
    case last2Days = "최근 2일"
    case last3Days = "최근 3일"
    case last7Days = "최근 7일"
    case custom = "직접 지정"

    public var id: String { rawValue }

    public func title(in language: AppLanguage) -> String {
        guard language == .english else { return rawValue }
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .last2Days: return "Last 2d"
        case .last3Days: return "Last 3d"
        case .last7Days: return "Last 7d"
        case .custom: return "Custom"
        }
    }

    public func dateInterval(now: Date = Date(), customStart: Date, customEnd: Date) -> DateInterval {
        let cal = Calendar.current
        switch self {
        case .today:
            let start = cal.startOfDay(for: now)
            return DateInterval(start: start, end: max(now, start.addingTimeInterval(60)))
        case .yesterday:
            let todayStart = cal.startOfDay(for: now)
            let yesterdayStart = cal.date(byAdding: .day, value: -1, to: todayStart) ?? todayStart.addingTimeInterval(-86_400)
            return DateInterval(start: yesterdayStart, end: todayStart)
        case .last2Days:
            return DateInterval(start: now.addingTimeInterval(-2 * 86_400), end: now)
        case .last3Days:
            return DateInterval(start: now.addingTimeInterval(-3 * 86_400), end: now)
        case .last7Days:
            return DateInterval(start: now.addingTimeInterval(-7 * 86_400), end: now)
        case .custom:
            let safeEnd = max(customStart.addingTimeInterval(60), customEnd)
            return DateInterval(start: customStart, end: safeEnd)
        }
    }
}

/// Aggregated metrics for one side (App A or App B) of a multi-day head-to-head comparison.
public struct AppComparisonMetrics: Sendable, Equatable {
    public let bundleID: String
    public let appName: String
    public let bundlePath: String?
    public let periodStart: Date
    public let periodEnd: Date
    public let sampleCount: Int
    public let activeDurationSeconds: Double
    public let avgCPUPercent: Double
    public let peakCPUPercent: Double
    public let totalCPUTimeSeconds: Double
    public let avgMemoryBytes: UInt64
    public let peakMemoryBytes: UInt64
    public let totalDiskReadBytes: UInt64
    public let totalDiskWriteBytes: UInt64
    public let avgEnergyImpact: Double
    public let avgPowerW: Double
    public let peakPowerW: Double
    public let totalEnergyWh: Double
    public let periodAllAppsEnergyWh: Double

    public init(
        bundleID: String,
        appName: String,
        bundlePath: String?,
        periodStart: Date,
        periodEnd: Date,
        sampleCount: Int,
        activeDurationSeconds: Double,
        avgCPUPercent: Double,
        peakCPUPercent: Double,
        totalCPUTimeSeconds: Double,
        avgMemoryBytes: UInt64,
        peakMemoryBytes: UInt64,
        totalDiskReadBytes: UInt64,
        totalDiskWriteBytes: UInt64,
        avgEnergyImpact: Double,
        avgPowerW: Double,
        peakPowerW: Double,
        totalEnergyWh: Double,
        periodAllAppsEnergyWh: Double
    ) {
        self.bundleID = bundleID
        self.appName = appName
        self.bundlePath = bundlePath
        self.periodStart = periodStart
        self.periodEnd = periodEnd
        self.sampleCount = sampleCount
        self.activeDurationSeconds = activeDurationSeconds
        self.avgCPUPercent = avgCPUPercent
        self.peakCPUPercent = peakCPUPercent
        self.totalCPUTimeSeconds = totalCPUTimeSeconds
        self.avgMemoryBytes = avgMemoryBytes
        self.peakMemoryBytes = peakMemoryBytes
        self.totalDiskReadBytes = totalDiskReadBytes
        self.totalDiskWriteBytes = totalDiskWriteBytes
        self.avgEnergyImpact = avgEnergyImpact
        self.avgPowerW = avgPowerW
        self.peakPowerW = peakPowerW
        self.totalEnergyWh = totalEnergyWh
        self.periodAllAppsEnergyWh = periodAllAppsEnergyWh
    }

    public var activeHours: Double {
        activeDurationSeconds / 3600.0
    }

    /// Battery percentage drained per 1 hour of active use — fair even when App A was used for 3 days and App B for 2 days!
    public func batteryPercentPerActiveHour(fullBatteryWh: Double) -> Double {
        let cap = max(fullBatteryWh, 1.0)
        let whPerHour = activeHours > 0.001 ? (totalEnergyWh / activeHours) : avgPowerW
        return (whPerHour / cap) * 100.0
    }

    /// Total battery percentage drained across the entire selected period.
    public func totalBatteryPercentDrained(fullBatteryWh: Double) -> Double {
        let cap = max(fullBatteryWh, 1.0)
        return (totalEnergyWh / cap) * 100.0
    }

    /// Share (%) of all app energy during this app's own test period.
    public var periodSharePercent: Double {
        guard periodAllAppsEnergyWh > 0 else { return 0 }
        return min(100.0, (totalEnergyWh / periodAllAppsEnergyWh) * 100.0)
    }

    /// Estimated hours a 100% battery would last at this app's average power draw (including baseline ~2W OS/screen).
    public func estimatedBatteryLifeHours(fullBatteryWh: Double) -> Double {
        let effectiveW = max(0.5, avgPowerW + 2.0)
        return fullBatteryWh / effectiveW
    }
}

/// Normalized time-series point (`progress` in `0.0...100.0%` of active session) so two apps
/// recorded on completely different days can be overlaid on a single chart.
public struct NormalizedComparisonPoint: Sendable, Identifiable, Equatable {
    public let id: Int
    public let side: String
    public let progressPercent: Double
    public let powerW: Double
    public let cpuPercent: Double
    public let memoryMB: Double

    public init(id: Int, side: String, progressPercent: Double, powerW: Double, cpuPercent: Double, memoryMB: Double) {
        self.id = id
        self.side = side
        self.progressPercent = progressPercent
        self.powerW = powerW
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
    }
}

/// Formatting helpers for UI and CSV export.
public enum MetricFormatter {
    public static func formatBytes(_ bytes: UInt64) -> String {
        let kb = Double(bytes) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.0f KB", kb)
        }
        let mb = kb / 1024.0
        if mb < 1024.0 {
            return String(format: "%.1f MB", mb)
        }
        let gb = mb / 1024.0
        return String(format: "%.2f GB", gb)
    }

    public static func formatEnergy(wh: Double) -> String {
        if abs(wh) < 1.0 {
            return String(format: "%.2f Wh", wh)
        }
        return String(format: "%.1f Wh", wh)
    }

    /// Formats an app's share of all app energy consumed during the selected period (sums to 100%,
    /// matching iPhone / macOS Battery Settings — e.g. "93.0%", "48.2%", "< 0.1%").
    public static func formatEnergySharePercent(appWh: Double, totalAllAppsWh: Double) -> String {
        guard totalAllAppsWh > 0, appWh > 0 else { return "0%" }
        let pct = min(100.0, max(0.0, (appWh / totalAllAppsWh) * 100.0))
        if pct < 0.1 {
            return "< 0.1%"
        }
        return String(format: "%.1f%%", pct)
    }

    /// Formats energy consumption as actual % of a full MacBook battery charge drained.
    public static func formatBatteryUsagePercent(wh: Double, fullBatteryWh: Double) -> String {
        let capacity = max(fullBatteryWh, 1.0)
        let pct = max(0.0, (wh / capacity) * 100.0)
        if pct <= 0.0001 {
            return "0%"
        } else if pct < 0.01 {
            return "< 0.01%"
        } else if pct < 1.0 {
            return String(format: "%.2f%%", pct)
        } else {
            return String(format: "%.1f%%", pct)
        }
    }

    public static func formatDuration(seconds: Double, language: AppLanguage = .korean) -> String {
        let total = Int(max(0, seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if language == .english {
            if hours > 0 {
                return "\(hours)h \(minutes)m"
            } else if minutes > 0 {
                return "\(minutes)m \(secs)s"
            } else {
                return "\(secs)s"
            }
        }
        if hours > 0 {
            return "\(hours)시간 \(minutes)분"
        } else if minutes > 0 {
            return "\(minutes)분 \(secs)초"
        } else {
            return "\(secs)초"
        }
    }
}

/// Distinguishes user-facing macOS Applications (`.app` in `/Applications`, etc.) from raw Unix
/// `exec` daemons, XPC helpers, App Extensions (`.appex`), System CoreServices agents, and CLI tools,
/// rolling all non-app background processes into a single bottom summary row (`터미널 · exec · 시스템 합계`).
public enum AppClassification {
    public static let systemRollupBundleID = "system.exec.total"
    public static let systemRollupDisplayName = "터미널 · exec · 시스템 합계"

    public static func systemRollupName(in language: AppLanguage) -> String {
        language == .english ? "Terminal · exec · System Total" : systemRollupDisplayName
    }

    /// Returns `true` for normal user-facing GUI applications (e.g. Safari, Chrome, Slack, Antigravity, Notes),
    /// and `false` for `exec` daemons (`photoanalysisd`), `.xpc` (`DockHelper`), `.appex` (`WallpaperImageExtension`),
    /// `/System/Library/` agents (`알림 센터`, `SystemUIServer`), and `Terminal`.
    public static func isPrimaryUserApplication(bundleID: String, bundlePath: String?) -> Bool {
        if bundleID == systemRollupBundleID || bundleID.hasPrefix("process.") || bundleID.isEmpty {
            return false
        }

        let technicalBundleIDs: Set<String> = [
            "com.apple.Terminal",
            "com.apple.ActivityMonitor",
            "com.apple.Console",
            "com.apple.notificationcenterui",
            "com.apple.systemuiserver",
            "com.apple.controlcenter",
            "com.apple.dock",
            "com.apple.dock.helper",
            "com.apple.loginwindow",
            "com.apple.WindowManager",
            "com.apple.Spotlight"
        ]
        if technicalBundleIDs.contains(bundleID) {
            return false
        }

        let lowerID = bundleID.lowercased()
        if lowerID.hasSuffix(".helper")
            || lowerID.hasSuffix(".agent")
            || lowerID.contains("extension")
            || lowerID.hasPrefix("com.apple.xpc.") {
            return false
        }

        guard let path = bundlePath, !path.isEmpty else {
            return false
        }

        if path.contains(".appex")
            || path.contains(".xpc")
            || path.hasPrefix("/System/Library/")
            || path.hasPrefix("/usr/")
            || path.hasPrefix("/bin/")
            || path.hasPrefix("/sbin/")
            || path.contains("/Utilities/Terminal.app") {
            return false
        }

        return path.hasSuffix(".app")
    }
}
