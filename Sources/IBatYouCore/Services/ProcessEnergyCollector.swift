import AppKit
import Darwin
import Foundation

/// High-efficiency process energy collector designed for ultra-low self-CPU and zero per-tick dictionary
/// reallocations on steady-state ticks. Caches `BundleIdentity` per `(pid, startAbstime)` and reuses
/// pre-allocated hash tables across samples.
public final class ProcessEnergyCollector: @unchecked Sendable {
    private struct PreviousProcessState {
        let startAbstime: UInt64
        let identity: BundleIdentity
        var cpuMachTime: UInt64
        var diskReadBytes: UInt64
        var diskWriteBytes: UInt64
        var wakeups: UInt64
        var energyNJ: UInt64
    }

    private struct BundleIdentity: Sendable {
        let bundleID: String
        let displayName: String
        let bundlePath: String?
        let isPrimaryUserApp: Bool
    }

    private struct BundleAccumulator {
        let identity: BundleIdentity
        var processCount: Int = 0
        var cpuTimeDeltaSeconds: Double = 0
        var memoryBytes: UInt64 = 0
        var diskReadDelta: UInt64 = 0
        var diskWriteDelta: UInt64 = 0
        var wakeupsDelta: UInt64 = 0
        var hardwareEnergyNJDelta: UInt64 = 0
        var impact: Double = 0
        var weight: Double = 0
    }

    private let lock = NSLock()
    private var previousStates: [pid_t: PreviousProcessState] = [:]
    private var reusableNextStates: [pid_t: PreviousProcessState] = [:]
    private var reusableAccumulators: [String: BundleAccumulator] = [:]
    private var lastSampleUptime: TimeInterval?
    private var bundleInfoCache: [String: BundleIdentity] = [:]
    /// `NSWorkspace.runningApplications` is an expensive LaunchServices round-trip; the GUI-app PID map
    /// is cached for 60 s (apps launched in between still resolve via their executable path).
    private var cachedWorkspaceMap: [pid_t: BundleIdentity] = [:]
    private var cachedWorkspaceMapUptime: TimeInterval = -.infinity
    private var pidBuffer: [pid_t] = [pid_t](repeating: 0, count: 2048)
    private var pathBuffer: [CChar] = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    private let machTimeToSeconds: Double

    public init() {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom > 0 {
            self.machTimeToSeconds = (Double(info.numer) / Double(info.denom)) / 1_000_000_000.0
        } else {
            self.machTimeToSeconds = 1.0 / 1_000_000_000.0
        }
        previousStates.reserveCapacity(1024)
        reusableNextStates.reserveCapacity(1024)
        reusableAccumulators.reserveCapacity(128)
    }

    /// Resets the delta baseline after macOS wakes from system sleep so sleep wall-clock time is never counted.
    public func resetBaselineAfterSleep() {
        lock.lock()
        lastSampleUptime = nil
        lock.unlock()
    }

    /// Lists currently running user-facing GUI `.app` applications (`activationPolicy == .regular`).
    public func discoverRunningApps() -> [RunningAppInfo] {
        var seen: [String: RunningAppInfo] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier,
                  !bundleID.isEmpty else { continue }
            let path = app.bundleURL?.path
            guard AppClassification.isPrimaryUserApplication(bundleID: bundleID, bundlePath: path) else { continue }
            let name = app.localizedName ?? bundleID
            seen[bundleID] = RunningAppInfo(
                bundleID: bundleID,
                displayName: name,
                bundlePath: path,
                isRunning: true
            )
        }
        return seen.values.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    /// Samples accessible processes using monotonic `systemUptime` (excludes macOS sleep!) and cumulative
    /// kernel counters (`rusage_info_v6`), reusing pre-allocated dictionaries across ticks.
    public func sample(systemPowerW: Double, now: Date = Date()) -> [AppSample] {
        lock.lock()
        defer { lock.unlock() }

        // `systemUptime` pauses while the Mac is asleep, preventing sleep gaps from skewing dt!
        let currentUptime = ProcessInfo.processInfo.systemUptime
        let dt: Double
        let isFirstSample: Bool
        if let last = lastSampleUptime, (currentUptime - last) < 120.0 {
            dt = max(0.25, currentUptime - last)
            isFirstSample = false
        } else {
            dt = 0
            isFirstSample = true
        }
        lastSampleUptime = currentUptime

        let pidCount = fillPIDBuffer()
        guard pidCount > 0 else { return [] }

        reusableNextStates.removeAll(keepingCapacity: true)
        reusableAccumulators.removeAll(keepingCapacity: true)

        var newPIDsNeedingResolution: [(pid: pid_t, rusage: rusage_info_v6)] = []

        for idx in 0..<pidCount {
            let pid = pidBuffer[idx]
            guard pid > 0, let rusage = readRusage(pid: pid) else { continue }

            let startAbs = rusage.ri_proc_start_abstime
            if let prev = previousStates[pid], prev.startAbstime == startAbs {
                let cpuMach = rusage.ri_user_time &+ rusage.ri_system_time
                let wakeups = rusage.ri_pkg_idle_wkups &+ rusage.ri_interrupt_wkups
                let diskRead = rusage.ri_diskio_bytesread
                let diskWrite = rusage.ri_diskio_byteswritten
                let energyNJ = rusage.ri_energy_nj

                var acc = reusableAccumulators[prev.identity.bundleID] ?? BundleAccumulator(identity: prev.identity)
                acc.processCount += 1
                acc.memoryBytes &+= rusage.ri_phys_footprint

                if !isFirstSample {
                    if cpuMach >= prev.cpuMachTime {
                        acc.cpuTimeDeltaSeconds += Double(cpuMach - prev.cpuMachTime) * machTimeToSeconds
                    }
                    if diskRead >= prev.diskReadBytes {
                        acc.diskReadDelta &+= (diskRead - prev.diskReadBytes)
                    }
                    if diskWrite >= prev.diskWriteBytes {
                        acc.diskWriteDelta &+= (diskWrite - prev.diskWriteBytes)
                    }
                    if wakeups >= prev.wakeups {
                        acc.wakeupsDelta &+= (wakeups - prev.wakeups)
                    }
                    if energyNJ >= prev.energyNJ {
                        acc.hardwareEnergyNJDelta &+= (energyNJ - prev.energyNJ)
                    }
                }

                reusableAccumulators[prev.identity.bundleID] = acc
                reusableNextStates[pid] = PreviousProcessState(
                    startAbstime: startAbs,
                    identity: prev.identity,
                    cpuMachTime: cpuMach,
                    diskReadBytes: diskRead,
                    diskWriteBytes: diskWrite,
                    wakeups: wakeups,
                    energyNJ: energyNJ
                )
            } else {
                newPIDsNeedingResolution.append((pid, rusage))
            }
        }

        if !newPIDsNeedingResolution.isEmpty {
            if currentUptime - cachedWorkspaceMapUptime > 60.0 {
                var map: [pid_t: BundleIdentity] = [:]
                for app in NSWorkspace.shared.runningApplications {
                    guard app.activationPolicy == .regular,
                          let bundleID = app.bundleIdentifier,
                          !bundleID.isEmpty else { continue }
                    let path = app.bundleURL?.path
                    map[app.processIdentifier] = BundleIdentity(
                        bundleID: bundleID,
                        displayName: app.localizedName ?? bundleID,
                        bundlePath: path,
                        isPrimaryUserApp: AppClassification.isPrimaryUserApplication(bundleID: bundleID, bundlePath: path)
                    )
                }
                cachedWorkspaceMap = map
                cachedWorkspaceMapUptime = currentUptime
            }
            let wsMap = cachedWorkspaceMap

            for (pid, rusage) in newPIDsNeedingResolution {
                let identity = resolveNewPIDIdentity(pid: pid, workspaceByPID: wsMap)
                var acc = reusableAccumulators[identity.bundleID] ?? BundleAccumulator(identity: identity)
                acc.processCount += 1
                acc.memoryBytes &+= rusage.ri_phys_footprint
                reusableAccumulators[identity.bundleID] = acc

                reusableNextStates[pid] = PreviousProcessState(
                    startAbstime: rusage.ri_proc_start_abstime,
                    identity: identity,
                    cpuMachTime: rusage.ri_user_time &+ rusage.ri_system_time,
                    diskReadBytes: rusage.ri_diskio_bytesread,
                    diskWriteBytes: rusage.ri_diskio_byteswritten,
                    wakeups: rusage.ri_pkg_idle_wkups &+ rusage.ri_interrupt_wkups,
                    energyNJ: rusage.ri_energy_nj
                )
            }
        }

        swap(&previousStates, &reusableNextStates)

        if isFirstSample {
            return reusableAccumulators.values.map { acc in
                AppSample(
                    timestamp: now,
                    bundleID: acc.identity.bundleID,
                    appName: acc.identity.displayName,
                    bundlePath: acc.identity.bundlePath,
                    processCount: acc.processCount,
                    cpuPercent: 0,
                    cpuTimeDeltaSeconds: 0,
                    memoryBytes: acc.memoryBytes,
                    diskReadBytesDelta: 0,
                    diskWriteBytesDelta: 0,
                    wakeupsDelta: 0,
                    energyImpact: 0,
                    estimatedPowerW: 0,
                    estimatedEnergyWh: 0,
                    usedHardwareEnergy: false
                )
            }
        }

        var totalWeight: Double = 0
        var nonPrimaryCount = 0

        for key in reusableAccumulators.keys {
            guard var acc = reusableAccumulators[key] else { continue }
            if !acc.identity.isPrimaryUserApp {
                nonPrimaryCount += 1
            }
            let cpuPercent = (acc.cpuTimeDeltaSeconds / dt) * 100.0
            let wakeupsPerSec = Double(acc.wakeupsDelta) / dt
            let ioMBPerSec = Double(acc.diskReadDelta &+ acc.diskWriteDelta) / (1_048_576.0 * dt)

            let impact = Self.computeEnergyImpact(
                cpuPercent: cpuPercent,
                wakeupsPerSecond: wakeupsPerSec,
                ioMBPerSecond: ioMBPerSec
            )
            let hwCPUWatts = Double(acc.hardwareEnergyNJDelta) / (1_000_000_000.0 * dt)
            let weight = (hwCPUWatts * 25.0) + impact

            acc.impact = impact
            acc.weight = weight
            reusableAccumulators[key] = acc
            totalWeight += weight
        }

        let passiveSystemW = systemPowerW > 0.1 ? min(1.6, systemPowerW * 0.25) : 0.0
        let activePoolW = max(0.0, systemPowerW - passiveSystemW)
        let passivePerNonPrimary = nonPrimaryCount > 0 ? (passiveSystemW / Double(nonPrimaryCount)) : 0.0

        var samples: [AppSample] = []
        samples.reserveCapacity(reusableAccumulators.count)

        for acc in reusableAccumulators.values {
            let cpuPercent = (acc.cpuTimeDeltaSeconds / dt) * 100.0
            let usedHW = acc.hardwareEnergyNJDelta > 0
            let powerW: Double

            if systemPowerW > 0.1, totalWeight > 0.0001 {
                let activeShareW = activePoolW * (acc.weight / totalWeight)
                powerW = activeShareW + (acc.identity.isPrimaryUserApp ? 0.0 : passivePerNonPrimary)
            } else if usedHW {
                let hwCPUWatts = Double(acc.hardwareEnergyNJDelta) / (1_000_000_000.0 * dt)
                powerW = max(hwCPUWatts, (cpuPercent / 100.0) * 3.0)
            } else {
                powerW = (cpuPercent / 100.0) * 3.0
            }

            let energyWh = (powerW * dt) / 3600.0
            samples.append(
                AppSample(
                    timestamp: now,
                    bundleID: acc.identity.bundleID,
                    appName: acc.identity.displayName,
                    bundlePath: acc.identity.bundlePath,
                    processCount: acc.processCount,
                    cpuPercent: cpuPercent,
                    cpuTimeDeltaSeconds: acc.cpuTimeDeltaSeconds,
                    memoryBytes: acc.memoryBytes,
                    diskReadBytesDelta: acc.diskReadDelta,
                    diskWriteBytesDelta: acc.diskWriteDelta,
                    wakeupsDelta: acc.wakeupsDelta,
                    energyImpact: acc.impact,
                    estimatedPowerW: powerW,
                    estimatedEnergyWh: energyWh,
                    usedHardwareEnergy: usedHW
                )
            )
        }

        return samples
    }

    public static func computeEnergyImpact(
        cpuPercent: Double,
        wakeupsPerSecond: Double,
        ioMBPerSecond: Double
    ) -> Double {
        max(0.0, cpuPercent + (wakeupsPerSecond * 0.015) + (ioMBPerSecond * 0.4))
    }

    public static func extractAppBundlePath(from executablePath: String) -> String? {
        guard let range = executablePath.range(of: ".app/") else {
            if executablePath.hasSuffix(".app") {
                return executablePath
            }
            return nil
        }
        return String(executablePath[..<range.upperBound].dropLast())
    }

    // MARK: - Private Darwin / libproc Helpers

    private func resolveNewPIDIdentity(
        pid: pid_t,
        workspaceByPID: [pid_t: BundleIdentity]
    ) -> BundleIdentity {
        let directPath = readProcessPathUnlocked(pid: pid)

        // The workspace map may be up to 60 s old, so guard against PID reuse: only trust a hit
        // whose executable actually lives inside the cached app bundle.
        if let ws = workspaceByPID[pid] {
            if let directPath, let bundlePath = ws.bundlePath, !directPath.hasPrefix(bundlePath) {
                // stale entry — fall through to path-based resolution
            } else {
                return ws
            }
        }
        if let directPath, let appPath = Self.extractAppBundlePath(from: directPath) {
            return cachedBundleIdentity(forAppPath: appPath)
        }

        var current = pid
        var depth = 0
        while current > 1 && depth < 6 {
            guard let bsd = readBSDInfo(pid: current) else { break }
            let ppid = pid_t(bsd.pbsi_ppid)
            guard ppid > 1 && ppid != current else { break }

            if let prevParent = previousStates[ppid], prevParent.identity.bundlePath?.hasSuffix(".app") == true {
                return prevParent.identity
            }
            if let ws = workspaceByPID[ppid] {
                return ws
            }
            if let parentPath = readProcessPathUnlocked(pid: ppid),
               let appPath = Self.extractAppBundlePath(from: parentPath) {
                return cachedBundleIdentity(forAppPath: appPath)
            }
            current = ppid
            depth += 1
        }

        let procName: String
        if let directPath {
            procName = URL(fileURLWithPath: directPath).lastPathComponent
        } else if let bsd = readBSDInfo(pid: pid) {
            let comm = withUnsafeBytes(of: bsd.pbsi_comm) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(decoding: bytes, as: UTF8.self)
            }
            procName = comm.isEmpty ? "pid-\(pid)" : comm
        } else {
            procName = "pid-\(pid)"
        }

        let bid = "process.\(procName)"
        return BundleIdentity(
            bundleID: bid,
            displayName: procName,
            bundlePath: directPath,
            isPrimaryUserApp: false
        )
    }

    private func cachedBundleIdentity(forAppPath appPath: String) -> BundleIdentity {
        if let cached = bundleInfoCache[appPath] {
            return cached
        }
        let url = URL(fileURLWithPath: appPath)
        let fallbackName = url.deletingPathExtension().lastPathComponent
        let bundle = Bundle(path: appPath)
        let bundleID = bundle?.bundleIdentifier ?? "app.\(fallbackName)"
        let displayName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? fallbackName

        let identity = BundleIdentity(
            bundleID: bundleID,
            displayName: displayName,
            bundlePath: appPath,
            isPrimaryUserApp: AppClassification.isPrimaryUserApplication(bundleID: bundleID, bundlePath: appPath)
        )
        bundleInfoCache[appPath] = identity
        return identity
    }

    private func fillPIDBuffer() -> Int {
        let countBytes = proc_listallpids(nil, 0)
        guard countBytes > 0 else { return 0 }
        let needed = Int(countBytes) + 64
        if pidBuffer.count < needed {
            pidBuffer = [pid_t](repeating: 0, count: needed * 2)
        }
        let actualCount = pidBuffer.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return 0 }
            return proc_listallpids(base, Int32(buf.count * MemoryLayout<pid_t>.stride))
        }
        return max(0, Int(actualCount))
    }

    private func readRusage(pid: pid_t) -> rusage_info_v6? {
        var info = rusage_info_v6()
        let result = withUnsafeMutableBytes(of: &info) { rawBuf -> Int32 in
            guard let base = rawBuf.baseAddress else { return -1 }
            let ptr = base.assumingMemoryBound(to: rusage_info_t?.self)
            return proc_pid_rusage(pid, RUSAGE_INFO_V6, ptr)
        }
        guard result == 0 else { return nil }
        return info
    }

    private func readBSDInfo(pid: pid_t) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        let ret = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size)
        guard ret == size else { return nil }
        return info
    }

    private func readProcessPathUnlocked(pid: pid_t) -> String? {
        let bufferSize = pathBuffer.count
        let ret = pathBuffer.withUnsafeMutableBufferPointer { buf -> Int32 in
            guard let base = buf.baseAddress else { return 0 }
            return proc_pidpath(pid, base, UInt32(bufferSize))
        }
        guard ret > 0 else { return nil }
        let slice = pathBuffer[0..<Int(ret)]
        let utf8 = slice.lazy.map { UInt8(bitPattern: $0) }
        return String(decoding: utf8, as: UTF8.self)
    }
}
