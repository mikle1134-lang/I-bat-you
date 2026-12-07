import Foundation
import IOKit

/// Fixed 80-byte stack buffer for `AppleSMC` struct calls — zero heap `[UInt8]` allocations per tick.
private struct SMCKeyData80 {
    var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    mutating func writeUInt32(_ val: UInt32, at byteOffset: Int) {
        let le = val.littleEndian
        withUnsafeMutableBytes(of: &words) { raw in
            raw.storeBytes(of: le, toByteOffset: byteOffset, as: UInt32.self)
        }
    }

    mutating func writeUInt8(_ val: UInt8, at byteOffset: Int) {
        withUnsafeMutableBytes(of: &words) { raw in
            raw[byteOffset] = val
        }
    }

    func readUInt32(at byteOffset: Int) -> UInt32 {
        withUnsafeBytes(of: words) { raw in
            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: byteOffset, as: UInt32.self))
        }
    }

    func readUInt8(at byteOffset: Int) -> UInt8 {
        withUnsafeBytes(of: words) { raw in
            raw[byteOffset]
        }
    }
}

/// Reads instantaneous, unaveraged hardware wattage (`PSTR` system total power, `PDTR` DC-in adapter power)
/// directly from `AppleSMC` using zero-allocation stack buffers.
public final class SMCPowerReader: @unchecked Sendable {
    private static let keyPSTR: UInt32 = 0x5053_5452 // 'PSTR'
    private static let keyPDTR: UInt32 = 0x5044_5452 // 'PDTR'

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var didAttemptOpen = false
    private var keySizeCache: [UInt32: UInt32] = [:]

    public init() {}

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
            connection = 0
        }
    }

    public func readInstantPower() -> (systemW: Double?, adapterW: Double?) {
        lock.lock()
        defer { lock.unlock() }

        guard ensureOpenUnlocked() else {
            return (nil, nil)
        }

        let pstr = readFloatUnlocked(code: Self.keyPSTR).flatMap { val -> Double? in
            let d = Double(val)
            return (d.isFinite && d > 0.1 && d < 250.0) ? d : nil
        }

        let pdtr = readFloatUnlocked(code: Self.keyPDTR).flatMap { val -> Double? in
            let d = Double(val)
            return (d.isFinite && d >= 0.0 && d < 300.0) ? d : nil
        }

        return (pstr, pdtr)
    }

    private func ensureOpenUnlocked() -> Bool {
        if connection != 0 { return true }
        if didAttemptOpen { return false }
        didAttemptOpen = true

        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = 0
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == KERN_SUCCESS, conn != 0 else { return false }
        connection = conn
        return true
    }

    private func readFloatUnlocked(code: UInt32) -> Float? {
        let dataSize: UInt32
        if let cached = keySizeCache[code] {
            dataSize = cached
        } else {
            var input = SMCKeyData80()
            var output = SMCKeyData80()
            input.writeUInt32(code, at: 0)
            input.writeUInt8(9, at: 42) // kSMCGetKeyInfo

            var outLen = 80
            let kr = withUnsafeBytes(of: &input.words) { inPtr in
                withUnsafeMutableBytes(of: &output.words) { outPtr in
                    IOConnectCallStructMethod(connection, 2, inPtr.baseAddress, 80, outPtr.baseAddress, &outLen)
                }
            }
            let fetchedSize = output.readUInt32(at: 28)
            guard kr == KERN_SUCCESS, output.readUInt8(at: 40) == 0, fetchedSize == 4 else { return nil }
            keySizeCache[code] = fetchedSize
            dataSize = fetchedSize
        }

        var input2 = SMCKeyData80()
        var output2 = SMCKeyData80()
        input2.writeUInt32(code, at: 0)
        input2.writeUInt32(dataSize, at: 28)
        input2.writeUInt8(5, at: 42) // kSMCReadKey

        var outLen2 = 80
        let kr2 = withUnsafeBytes(of: &input2.words) { inPtr in
            withUnsafeMutableBytes(of: &output2.words) { outPtr in
                IOConnectCallStructMethod(connection, 2, inPtr.baseAddress, 80, outPtr.baseAddress, &outLen2)
            }
        }
        guard kr2 == KERN_SUCCESS, output2.readUInt8(at: 40) == 0 else { return nil }
        return Float(bitPattern: output2.readUInt32(at: 48))
    }
}

/// Reads real-time battery and system power telemetry from IOKit & AppleSMC.
/// Caches `io_registry_entry_t` handles and optionally reuses slow gas-gauge dictionaries (`15s` TTL)
/// when running in background so `AppleSMC` wattage stays 100% live at near-zero Mach IPC cost.
public final class BatteryReader: @unchecked Sendable {
    private let smcReader = SMCPowerReader()
    private let lock = NSLock()
    private var smartBatteryService: io_registry_entry_t = 0
    private var batteryPackService: io_registry_entry_t = 0
    private var didLookupPack = false

    private var cachedMainDict: [String: Any]?
    private var cachedPackDict: [String: Any]?
    private var lastGasGaugeFetchUptime: TimeInterval = 0

    public init() {}

    deinit {
        if smartBatteryService != 0 {
            IOObjectRelease(smartBatteryService)
            smartBatteryService = 0
        }
        if batteryPackService != 0 {
            IOObjectRelease(batteryPackService)
            batteryPackService = 0
        }
    }

    /// Reads the current battery snapshot without smoothing.
    /// When `allowCachedGasGauge` is `true` (UI hidden), reuses the 8KB gas-gauge dictionary for up to 15s
    /// while still reading instantaneous `AppleSMC` wattage (`PSTR`/`PDTR`) on every tick.
    public func readCurrentSnapshot(now: Date = Date(), allowCachedGasGauge: Bool = false) -> BatterySnapshot? {
        let instantSMC = smcReader.readInstantPower()

        lock.lock()
        let uptime = ProcessInfo.processInfo.systemUptime
        let mainDict: [String: Any]?
        let packDict: [String: Any]?

        let cachedWasPlugged = cachedMainDict.flatMap { Self.boolValue($0["ExternalConnected"]) }
        let livePlugged = (instantSMC.adapterW ?? 0) > 1.0
        let plugStateChanged = (cachedWasPlugged != nil) && (cachedWasPlugged != livePlugged)

        if allowCachedGasGauge,
           !plugStateChanged,
           let cachedMain = cachedMainDict,
           (uptime - lastGasGaugeFetchUptime) < 15.0 {
            mainDict = cachedMain
            packDict = cachedPackDict
        } else {
            let freshMain = readMainBatteryPropertiesUnlocked()
            let freshPack = readPackPropertiesUnlocked()
            cachedMainDict = freshMain
            cachedPackDict = freshPack
            if freshMain != nil {
                lastGasGaugeFetchUptime = uptime
            }
            mainDict = freshMain
            packDict = freshPack
        }
        lock.unlock()

        guard let mainDict, !mainDict.isEmpty else {
            return nil
        }

        return Self.parseBatteryProperties(
            mainDict,
            packDict: packDict,
            liveSystemPowerW: instantSMC.systemW,
            liveAdapterPowerW: instantSMC.adapterW,
            now: now
        )
    }

    private func readMainBatteryPropertiesUnlocked() -> [String: Any]? {
        if smartBatteryService == 0 {
            if let matching = IOServiceMatching("AppleSmartBattery") {
                smartBatteryService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            }
        }
        guard smartBatteryService != 0 else { return nil }
        return Self.copyProperties(from: smartBatteryService)
    }

    private func readPackPropertiesUnlocked() -> [String: Any]? {
        if batteryPackService == 0 && !didLookupPack {
            didLookupPack = true
            if let matching = IOServiceMatching("AppleSmartBatteryPack") {
                batteryPackService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            }
        }
        guard batteryPackService != 0 else { return nil }
        return Self.copyProperties(from: batteryPackService)
    }

    private static func copyProperties(from service: io_registry_entry_t) -> [String: Any]? {
        var unmanagedProps: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &unmanagedProps, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS,
              let cfDict = unmanagedProps?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return cfDict
    }

    /// Pure parser for `AppleSmartBattery` (+ optional `AppleSmartBatteryPack` and live SMC readings).
    public static func parseBatteryProperties(
        _ dict: [String: Any],
        packDict: [String: Any]? = nil,
        liveSystemPowerW: Double? = nil,
        liveAdapterPowerW: Double? = nil,
        now: Date = Date()
    ) -> BatterySnapshot? {
        let batteryData = dict["BatteryData"] as? [String: Any]
        let packBatteryData = packDict?["BatteryData"] as? [String: Any]

        guard dict["CycleCount"] != nil
                || dict["CurrentCapacity"] != nil
                || dict["Voltage"] != nil
                || dict["Temperature"] != nil
                || batteryData != nil
                || packBatteryData != nil else {
            return nil
        }

        let cycleCount = intValue(dict["CycleCount"])
            ?? intValue(batteryData?["CycleCount"])
            ?? intValue(packBatteryData?["CycleCount"])
            ?? 0

        let isCharging = boolValue(dict["IsCharging"])
            ?? boolValue((dict["ChargerData"] as? [String: Any])?["IsCharging"])
            ?? false
        let reportedPluggedIn = boolValue(dict["ExternalConnected"])
            ?? boolValue(dict["ExternalChargeCapable"])
            ?? false
        let isPluggedIn = reportedPluggedIn || ((liveAdapterPowerW ?? 0) > 1.0)

        let reportedCurrent = intValue(dict["CurrentCapacity"])
            ?? intValue(batteryData?["CurrentCapacity"])
            ?? intValue(packBatteryData?["CurrentCapacity"])
            ?? 0
        let reportedMax = intValue(dict["MaxCapacity"])
            ?? intValue(batteryData?["MaxCapacity"])
            ?? intValue(packBatteryData?["MaxCapacity"])
            ?? 100

        let rawCurrentMAh = positiveInt(dict["AppleRawCurrentCapacity"])
            ?? positiveInt(batteryData?["AppleRawCurrentCapacity"])
            ?? positiveInt(packBatteryData?["AppleRawCurrentCapacity"])
            ?? positiveInt(batteryData?["RemainingCapacity"])
            ?? reportedCurrent

        let rawMaxMAh = positiveInt(dict["AppleRawMaxCapacity"])
            ?? positiveInt(batteryData?["AppleRawMaxCapacity"])
            ?? positiveInt(packBatteryData?["AppleRawMaxCapacity"])
            ?? positiveInt(batteryData?["FullChargeCapacity"])
            ?? positiveInt(dict["NominalChargeCapacity"])
            ?? positiveInt(batteryData?["NominalChargeCapacity"])
            ?? positiveInt(packBatteryData?["NominalChargeCapacity"])
            ?? reportedMax

        let designCapacityMAh = positiveInt(dict["DesignCapacity"])
            ?? positiveInt(batteryData?["DesignCapacity"])
            ?? positiveInt(packBatteryData?["DesignCapacity"])
            ?? max(rawMaxMAh, 1)

        let chargePercent: Int
        if reportedMax > 0 {
            let ratio = (Double(reportedCurrent) / Double(reportedMax)) * 100.0
            chargePercent = max(0, min(100, Int(ratio.rounded())))
        } else {
            chargePercent = 0
        }

        let healthPercent: Double
        if designCapacityMAh > 0 && rawMaxMAh > 0 {
            healthPercent = max(0.0, min(115.0, (Double(rawMaxMAh) / Double(designCapacityMAh)) * 100.0))
        } else {
            healthPercent = 100.0
        }

        let rawTemp = positiveInt(dict["Temperature"])
            ?? positiveInt(batteryData?["Temperature"])
            ?? positiveInt(packDict?["Temperature"])
            ?? positiveInt(packBatteryData?["Temperature"])
            ?? positiveInt(packBatteryData?["VirtualTemperature"])
            ?? positiveInt(dict["VirtualTemperature"])
            ?? positiveInt(batteryData?["VirtualTemperature"])
            ?? 0

        let temperatureC: Double
        if rawTemp > 20_000 {
            temperatureC = (Double(rawTemp) / 100.0) - 273.15
        } else {
            temperatureC = Double(rawTemp) / 100.0
        }

        let voltageMV = positiveInt(dict["Voltage"])
            ?? positiveInt(dict["AppleRawBatteryVoltage"])
            ?? positiveInt(packBatteryData?["Voltage"])
            ?? 0
        let voltageV = Double(voltageMV) / 1000.0

        let amperageMA = signedInt64Value(dict["InstantAmperage"])
            ?? signedInt64Value(dict["Amperage"])
            ?? signedInt64Value(packBatteryData?["InstantAmperage"])
            ?? signedInt64Value(packBatteryData?["Amperage"])
            ?? 0
        let amperageA = Double(amperageMA) / 1000.0

        let computedBatteryPowerW = voltageV * amperageA

        let telemetry = dict["PowerTelemetryData"] as? [String: Any]
        let telemetrySystemLoadW = signedInt64Value(telemetry?["SystemLoad"]).map { Double($0) / 1000.0 }
        let telemetryPowerInW = signedInt64Value(telemetry?["SystemPowerIn"]).map { Double($0) / 1000.0 }
        let telemetryBatteryPowerW = signedInt64Value(telemetry?["BatteryPower"]).map { Double($0) / 1000.0 }
            ?? signedInt64Value(batteryData?["BatteryPower"]).map { Double($0) / 1000.0 }

        let systemPowerW: Double
        if let liveSys = liveSystemPowerW, liveSys > 0.05 {
            systemPowerW = liveSys
        } else if let load = telemetrySystemLoadW, load > 0.05 {
            systemPowerW = load
        } else if isPluggedIn, let powerIn = telemetryPowerInW, powerIn > 0.05 {
            let batW = telemetryBatteryPowerW ?? computedBatteryPowerW
            systemPowerW = max(0.0, powerIn - max(0.0, batW))
        } else {
            systemPowerW = abs(telemetryBatteryPowerW ?? computedBatteryPowerW)
        }

        let adapterDetails = dict["AdapterDetails"] as? [String: Any]
        let adapterMaxWatts = isPluggedIn ? positiveInt(adapterDetails?["Watts"]) : nil

        let adapterPowerW: Double
        if !isPluggedIn {
            adapterPowerW = 0.0
        } else if let liveIn = liveAdapterPowerW, liveIn > 0.05 {
            adapterPowerW = liveIn
        } else if let powerIn = telemetryPowerInW, powerIn >= 0 {
            adapterPowerW = powerIn
        } else if let systemLoad = telemetrySystemLoadW, systemLoad >= 0 {
            adapterPowerW = max(0.0, systemLoad + max(0.0, telemetryBatteryPowerW ?? computedBatteryPowerW))
        } else {
            adapterPowerW = max(0.0, telemetryBatteryPowerW ?? computedBatteryPowerW)
        }

        let batteryPowerW: Double
        if !isPluggedIn, liveSystemPowerW != nil {
            batteryPowerW = -systemPowerW
        } else if isPluggedIn, let liveIn = liveAdapterPowerW, liveIn > 0.1, liveSystemPowerW != nil {
            batteryPowerW = liveIn - systemPowerW
        } else if let tb = telemetryBatteryPowerW, abs(tb) > 0.01 || abs(computedBatteryPowerW) < 0.01 {
            batteryPowerW = tb
        } else {
            batteryPowerW = computedBatteryPowerW
        }

        let rawTimeRemaining = intValue(dict["TimeRemaining"])
            ?? intValue(dict["AvgTimeToEmpty"])
            ?? intValue(batteryData?["AvgTimeToEmpty"])
        let timeRemainingMinutes: Int?
        if let mins = rawTimeRemaining, mins > 0, mins < 60_000 {
            timeRemainingMinutes = mins
        } else {
            timeRemainingMinutes = nil
        }

        return BatterySnapshot(
            timestamp: now,
            chargePercent: chargePercent,
            isCharging: isCharging,
            isPluggedIn: isPluggedIn,
            cycleCount: cycleCount,
            temperatureC: temperatureC,
            voltageV: voltageV,
            amperageA: amperageA,
            batteryPowerW: batteryPowerW,
            systemPowerW: systemPowerW,
            adapterPowerW: adapterPowerW,
            adapterMaxWatts: adapterMaxWatts,
            healthPercent: healthPercent,
            currentCapacityMAh: rawCurrentMAh,
            maxCapacityMAh: rawMaxMAh,
            designCapacityMAh: designCapacityMAh,
            timeRemainingMinutes: timeRemainingMinutes
        )
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    private static func positiveInt(_ value: Any?) -> Int? {
        guard let v = intValue(value), v > 0 else { return nil }
        return v
    }

    private static func signedInt64Value(_ value: Any?) -> Int64? {
        if let i = value as? Int64 { return i }
        if let i = value as? Int { return Int64(i) }
        if let u = value as? UInt64 { return Int64(bitPattern: u) }
        if let n = value as? NSNumber {
            return Int64(bitPattern: n.uint64Value)
        }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }
}
