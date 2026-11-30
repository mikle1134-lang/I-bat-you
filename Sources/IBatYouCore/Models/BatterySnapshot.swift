import Foundation

/// A single point-in-time reading from the MacBook battery and power telemetry hardware.
public struct BatterySnapshot: Sendable, Identifiable, Equatable, Hashable {
    public let id: UUID
    public let timestamp: Date
    public let chargePercent: Int
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let cycleCount: Int
    public let temperatureC: Double
    public let voltageV: Double
    public let amperageA: Double
    /// Signed battery power in Watts (positive = charging, negative = discharging).
    public let batteryPowerW: Double
    /// Estimated total system power consumption in Watts (always >= 0).
    public let systemPowerW: Double
    /// Real-time adapter input power in Watts (0 when unplugged).
    public let adapterPowerW: Double
    /// Rated maximum wattage of connected adapter (e.g. 67W, 96W), if available.
    public let adapterMaxWatts: Int?
    /// Battery health percentage (AppleRawMaxCapacity / DesignCapacity * 100).
    public let healthPercent: Double
    public let currentCapacityMAh: Int
    public let maxCapacityMAh: Int
    public let designCapacityMAh: Int
    /// Estimated remaining minutes to empty or full, if reported.
    public let timeRemainingMinutes: Int?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        chargePercent: Int,
        isCharging: Bool,
        isPluggedIn: Bool,
        cycleCount: Int,
        temperatureC: Double,
        voltageV: Double,
        amperageA: Double,
        batteryPowerW: Double,
        systemPowerW: Double,
        adapterPowerW: Double,
        adapterMaxWatts: Int? = nil,
        healthPercent: Double,
        currentCapacityMAh: Int,
        maxCapacityMAh: Int,
        designCapacityMAh: Int,
        timeRemainingMinutes: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.chargePercent = chargePercent
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.cycleCount = cycleCount
        self.temperatureC = temperatureC
        self.voltageV = voltageV
        self.amperageA = amperageA
        self.batteryPowerW = batteryPowerW
        self.systemPowerW = systemPowerW
        self.adapterPowerW = adapterPowerW
        self.adapterMaxWatts = adapterMaxWatts
        self.healthPercent = healthPercent
        self.currentCapacityMAh = currentCapacityMAh
        self.maxCapacityMAh = maxCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.timeRemainingMinutes = timeRemainingMinutes
    }

    /// Estimated total full-charge battery energy capacity in Watt-hours (Wh).
    public var fullBatteryCapacityWh: Double {
        guard maxCapacityMAh > 0, voltageV > 0 else { return 58.0 }
        return (Double(maxCapacityMAh) * voltageV) / 1000.0
    }

    /// Human-readable Korean status text.
    public var statusDescription: String {
        if isCharging {
            return "충전 중"
        } else if isPluggedIn {
            return chargePercent >= 99 ? "완충됨 (전원 연결)" : "전원 연결됨 (유지)"
        } else {
            return "배터리 사용 중"
        }
    }

    /// Thermal level classification for UI color coding.
    public var thermalLevel: ThermalLevel {
        if temperatureC >= 42.0 {
            return .hot
        } else if temperatureC >= 36.0 {
            return .warm
        } else {
            return .normal
        }
    }
}

public enum ThermalLevel: String, Sendable {
    case normal = "정상"
    case warm = "따뜻함"
    case hot = "높음"
}
