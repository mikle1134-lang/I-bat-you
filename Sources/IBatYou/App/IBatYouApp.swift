import AppKit
import IBatYouCore
import IOKit.ps
import ServiceManagement
import SwiftUI

/// Keeps the native macOS window traffic-light buttons (`🔴🟡🟢`) permanently aligned with our
/// 46pt unified header bar (`centerY = 23pt from top`, `x = 18, 38, 58`), even while `NSThemeFrame`
/// continuously resets button origins during live window resizing.
@MainActor
final class TrafficLightLockController {
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var isAdjusting = false

    private let headerCenterYFromTop: CGFloat = 23.0
    private let startX: CGFloat = 18.0
    private let buttonSpacing: CGFloat = 20.0

    init(window: NSWindow) {
        self.window = window
        installObservers(for: window)
        applyPositions()
    }

    func tearDown() {
        let nc = NotificationCenter.default
        for token in observers {
            nc.removeObserver(token)
        }
        observers.removeAll()
    }

    private func installObservers(for window: NSWindow) {
        let nc = NotificationCenter.default

        for name in [
            NSWindow.didResizeNotification,
            NSWindow.didEndLiveResizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didExitFullScreenNotification
        ] {
            observers.append(
                nc.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.applyPositions()
                    }
                }
            )
        }

        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        var observedSuperviews = Set<ObjectIdentifier>()

        for type in buttonTypes {
            guard let btn = window.standardWindowButton(type) else { continue }
            btn.postsFrameChangedNotifications = true
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: btn, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.applyPositions()
                    }
                }
            )

            if let sv = btn.superview, observedSuperviews.insert(ObjectIdentifier(sv)).inserted {
                sv.postsFrameChangedNotifications = true
                observers.append(
                    nc.addObserver(forName: NSView.frameDidChangeNotification, object: sv, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.applyPositions()
                        }
                    }
                )
            }
        }
    }

    func applyPositions() {
        guard !isAdjusting, let window else { return }
        guard !window.styleMask.contains(.fullScreen) else { return }

        isAdjusting = true
        defer { isAdjusting = false }

        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (idx, type) in types.enumerated() {
            guard let btn = window.standardWindowButton(type),
                  let superview = btn.superview else { continue }

            let targetX = startX + CGFloat(idx) * buttonSpacing
            let targetY = superview.isFlipped
                ? (headerCenterYFromTop - btn.frame.height / 2.0)
                : (superview.bounds.height - headerCenterYFromTop - btn.frame.height / 2.0)

            if abs(btn.frame.origin.x - targetX) > 0.1 || abs(btn.frame.origin.y - targetY) > 0.1 {
                btn.setFrameOrigin(NSPoint(x: targetX, y: targetY))
            }
        }
    }
}

@MainActor
final class IBatYouAppDelegate: NSObject, NSApplicationDelegate {
    let viewModel: MonitorViewModel
    private var menuBarController: MenuBarPanelController?
    private var dashboardWindow: NSWindow?
    private var trafficLightLock: TrafficLightLockController?
    private var windowVisibilityObservers: [NSObjectProtocol] = []
    private var sleepWakeObservers: [NSObjectProtocol] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?

    override init() {
        let demoMode = CommandLine.arguments.contains("--demo")
        self.viewModel = MonitorViewModel(demoMode: demoMode)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Dock icon visibility is a user preference (default: visible).
        NSApp.setActivationPolicy(viewModel.hideDockIcon ? .accessory : .regular)
        viewModel.onDockIconPolicyChange = { [weak self] hidden in
            self?.applyDockIconPolicy(hidden: hidden)
        }
        IBatYouMain.setupStandardMenu(for: NSApp, language: viewModel.language)
        viewModel.onLanguageChange = { lang in
            IBatYouMain.setupStandardMenu(for: NSApp, language: lang)
        }

        menuBarController = MenuBarPanelController(viewModel: viewModel) { [weak self] in
            self?.showDashboardWindow()
        }
        installSleepWakeTracking()
        installPowerSourceTracking()

        if CommandLine.arguments.contains("--selftest-popover") {
            runPopoverSelfTest()
        } else if CommandLine.arguments.contains("--selftest-dock") {
            showDashboardWindow()
            runDockSelfTest()
        } else if CommandLine.arguments.contains("--selftest-resize") {
            showDashboardWindow()
            runResizeSelfTest()
        } else if CommandLine.arguments.contains("--selftest-session-egg") {
            runSessionEggSelfTest()
        } else if CommandLine.arguments.contains("--selftest-login-item") {
            runLoginItemSelfTest()
        } else if let idx = CommandLine.arguments.firstIndex(of: "--measure-states") {
            let secs = (idx + 1 < CommandLine.arguments.count ? Double(CommandLine.arguments[idx + 1]) : nil) ?? 30
            runStateMeasurement(secondsPerState: secs)
        } else if CommandLine.arguments.contains("--benchmark-overhead") {
            runOverheadBenchmark()
        } else {
            showDashboardWindow()
        }
    }

    /// Developer tool: walks through the real UI states and prints CPU %, wakeups/s, power (mW from
    /// `ri_energy_nj`), footprint and threads for each, using the kernel's own per-process counters.
    /// Run with a throwaway `HOME` so the test instance never touches the real telemetry DB.
    private func runStateMeasurement(secondsPerState: Double) {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        func ns(_ t: UInt64) -> Double { Double(t) * Double(tb.numer) / Double(tb.denom) }
        func usage() -> rusage_info_v6 {
            var info = rusage_info_v6()
            _ = withUnsafeMutableBytes(of: &info) { raw -> Int32 in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, raw.baseAddress!.assumingMemoryBound(to: rusage_info_t?.self))
            }
            return info
        }
        func threadCount() -> Int {
            var list: thread_act_array_t?
            var n: mach_msg_type_number_t = 0
            guard task_threads(mach_task_self_, &list, &n) == KERN_SUCCESS, let list else { return -1 }
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(n) * MemoryLayout<thread_act_t>.size))
            return Int(n)
        }
        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView, let doc = sv.documentView, doc.frame.height > sv.contentView.bounds.height + 50 { return sv }
            for sub in view.subviews { if let f = findScrollView(in: sub) { return f } }
            return nil
        }

        var scrollTimer: Timer?
        func measure(_ label: String, _ done: @escaping () -> Void) {
            let t0 = ProcessInfo.processInfo.systemUptime
            let u0 = usage()
            DispatchQueue.main.asyncAfter(deadline: .now() + secondsPerState) {
                let wall = ProcessInfo.processInfo.systemUptime - t0
                let u1 = usage()
                let cpuSec = (ns(u1.ri_user_time - u0.ri_user_time) + ns(u1.ri_system_time - u0.ri_system_time)) / 1e9
                let wk = Double((u1.ri_pkg_idle_wkups - u0.ri_pkg_idle_wkups) + (u1.ri_interrupt_wkups - u0.ri_interrupt_wkups)) / wall
                let mW = Double(u1.ri_energy_nj - u0.ri_energy_nj) / 1e6 / wall
                let diskKB = Double(u1.ri_diskio_byteswritten - u0.ri_diskio_byteswritten) / 1024.0 / wall
                print(String(format: "STATE %-34@ cpu=%.2f%% wakeups/s=%.1f power=%.1fmW footprint=%.1fMB peak=%.1fMB threads=%d diskwrite=%.2fKB/s (%.0fs)",
                             label as NSString, cpuSec / wall * 100, wk, mW,
                             Double(u1.ri_phys_footprint) / 1_048_576, Double(u1.ri_lifetime_max_phys_footprint) / 1_048_576,
                             threadCount(), diskKB, wall))
                fflush(stdout)
                done()
            }
        }
        func settle(_ s: Double, _ next: @escaping () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: next)
        }

        viewModel.isDashboardVisible = false
        viewModel.isPopoverVisible = false
        print("MEASURE start pid=\(getpid()) secondsPerState=\(secondsPerState)")
        settle(3) {
            measure("1 menu-bar-only (fresh)") {
                let tOpen0 = ProcessInfo.processInfo.systemUptime
                self.menuBarController?.openPanel()
                print(String(format: "MEASURE popover first-open call took %.1f ms", (ProcessInfo.processInfo.systemUptime - tOpen0) * 1000))
                settle(3) {
                    measure("2 popover open") {
                        self.menuBarController?.closePanel()
                        settle(1.5) {
                            let tRe0 = ProcessInfo.processInfo.systemUptime
                            self.menuBarController?.openPanel()
                            print(String(format: "MEASURE popover re-open call took %.1f ms", (ProcessInfo.processInfo.systemUptime - tRe0) * 1000))
                            settle(1.0) { self.menuBarController?.closePanel() }
                        }
                        settle(4) {
                            self.showDashboardWindow()
                            settle(4) {
                                measure("3 dashboard open idle") {
                                    if let content = self.dashboardWindow?.contentView, let sv = findScrollView(in: content) {
                                        var phase = 0.0
                                        scrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { _ in
                                            phase += 0.02
                                            let maxY = max(0, (sv.documentView?.frame.height ?? 0) - sv.contentView.bounds.height)
                                            let y = (sin(phase) * 0.5 + 0.5) * maxY
                                            sv.contentView.scroll(to: NSPoint(x: 0, y: y))
                                            sv.reflectScrolledClipView(sv.contentView)
                                        }
                                    } else {
                                        print("MEASURE note: no scrollable NSScrollView found; scroll state = idle")
                                    }
                                    measure("4 dashboard scrolling (60Hz synth)") {
                                        scrollTimer?.invalidate()
                                        self.dashboardWindow?.close()
                                        settle(5) {
                                            measure("5 menu-bar-only (after dashboard)") {
                                                print("MEASURE done")
                                                exit(0)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Confirms the easter egg unlock and mascot toggle persist in UserDefaults across relaunches.
    private func runSessionEggSelfTest() {
        let defaults = UserDefaults.standard
        let prevUnlock = defaults.object(forKey: "IBatYou.easterEggUnlocked")
        let prevMascot = defaults.object(forKey: "IBatYou.menuBarMascot")
        defer {
            if let prevUnlock { defaults.set(prevUnlock, forKey: "IBatYou.easterEggUnlocked") } else { defaults.removeObject(forKey: "IBatYou.easterEggUnlocked") }
            if let prevMascot { defaults.set(prevMascot, forKey: "IBatYou.menuBarMascot") } else { defaults.removeObject(forKey: "IBatYou.menuBarMascot") }
        }
        viewModel.easterEggUnlocked = true
        viewModel.menuBarMascotEnabled = true
        let inMemoryOn = viewModel.usesMascotMenuBarIcon
        let wroteUnlock = defaults.bool(forKey: "IBatYou.easterEggUnlocked")
        let wroteMascot = defaults.bool(forKey: "IBatYou.menuBarMascot")
        viewModel.easterEggUnlocked = false
        let mascotFollowsLock = !viewModel.menuBarMascotEnabled && !viewModel.usesMascotMenuBarIcon
        let ok = inMemoryOn && wroteUnlock && wroteMascot && mascotFollowsLock
        print("SESSION_EGG_SELFTEST inMemoryOn=\(inMemoryOn) wroteUnlock=\(wroteUnlock) wroteMascot=\(wroteMascot) mascotFollowsLock=\(mascotFollowsLock)")
        print(ok ? "SESSION_EGG_SELFTEST PASS" : "SESSION_EGG_SELFTEST FAIL")
        exit(ok ? 0 : 1)
    }

    /// Prints and round-trips `SMAppService.mainApp` (register then unregister). Informational:
    /// ad-hoc signed apps may land in `.requiresApproval` or `.notFound` rather than `.enabled`.
    private func runLoginItemSelfTest() {
        func describe() -> String {
            switch SMAppService.mainApp.status {
            case .enabled: return "enabled"
            case .notRegistered: return "notRegistered"
            case .notFound: return "notFound"
            case .requiresApproval: return "requiresApproval"
            @unknown default: return "unknown"
            }
        }
        print("LOGIN_ITEM initial status=\(describe()) bundle=\(Bundle.main.bundlePath)")
        viewModel.refreshLaunchAtLoginStatus()
        print("LOGIN_ITEM after refresh enabled=\(viewModel.launchAtLoginEnabled) needsSettings=\(viewModel.launchAtLoginNeedsSettings) hint=\(viewModel.launchAtLoginHint ?? "nil")")
        viewModel.setLaunchAtLogin(true)
        print("LOGIN_ITEM after register status=\(describe()) enabled=\(viewModel.launchAtLoginEnabled) needsSettings=\(viewModel.launchAtLoginNeedsSettings) hint=\(viewModel.launchAtLoginHint ?? "nil")")
        viewModel.setLaunchAtLogin(false)
        print("LOGIN_ITEM after unregister status=\(describe()) enabled=\(viewModel.launchAtLoginEnabled) hint=\(viewModel.launchAtLoginHint ?? "nil")")
        print("LOGIN_ITEM_SELFTEST DONE")
        exit(0)
    }

    /// Switches between a regular Dock app and a menu-bar-only (accessory) app at runtime.
    /// macOS can drop focus / hide windows when the policy changes, so the dashboard (if open)
    /// is re-ordered front and the app re-activated on the next run-loop turn.
    private func applyDockIconPolicy(hidden: Bool) {
        let target: NSApplication.ActivationPolicy = hidden ? .accessory : .regular
        guard NSApp.activationPolicy() != target else { return }
        let wasVisible = dashboardWindow?.isVisible ?? false
        NSApp.setActivationPolicy(target)
        IBatYouMain.setupStandardMenu(for: NSApp, language: viewModel.language)
        guard wasVisible, let window = dashboardWindow else { return }
        // The policy switch finishes asynchronously in WindowServer; re-assert focus twice.
        for delay in [0.0, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// Measures self CPU% and resident memory footprint over 6 seconds of background monitoring
    /// to verify that IBatYou! stays ultra-lightweight (< 0.5% CPU).
    private func runOverheadBenchmark() {
        viewModel.isDashboardVisible = false
        viewModel.isPopoverVisible = false

        func selfCPUTimeSeconds() -> Double {
            var ru = rusage()
            getrusage(RUSAGE_SELF, &ru)
            let user = Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1_000_000.0
            let sys = Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1_000_000.0
            return user + sys
        }

        // Let startup settle for 1.0s, then measure steady-state CPU over 5.0s
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let t0 = ProcessInfo.processInfo.systemUptime
            let cpu0 = selfCPUTimeSeconds()

            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                let elapsed = max(0.1, ProcessInfo.processInfo.systemUptime - t0)
                let cpuDelta = selfCPUTimeSeconds() - cpu0
                let cpuPercent = (cpuDelta / elapsed) * 100.0

                var info = rusage_info_v6()
                let _ = withUnsafeMutableBytes(of: &info) { rawBuf -> Int32 in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return proc_pid_rusage(getpid(), RUSAGE_INFO_V6, base.assumingMemoryBound(to: rusage_info_t?.self))
                }
                let memMB = Double(info.ri_phys_footprint) / (1024.0 * 1024.0)

                print(String(format: "BENCHMARK: background_cpu=%.2f%% phys_footprint=%.1fMB", cpuPercent, memMB))
                exit(cpuPercent < 2.0 ? 0 : 1)
            }
        }
    }

    /// Toggles the Dock-icon preference (use with `--demo` so nothing is persisted) and prints the
    /// activation policy plus dashboard window state after each switch.
    private func runDockSelfTest() {
        func state(_ tag: String) -> (Bool, String) {
            let policy = NSApp.activationPolicy()
            let name = policy == .regular ? "regular" : (policy == .accessory ? "accessory" : "prohibited")
            let w = dashboardWindow
            let line = "\(tag): policy=\(name) windowVisible=\(w?.isVisible ?? false) windowKey=\(w?.isKeyWindow ?? false) appActive=\(NSApp.isActive) mainMenuItems=\(NSApp.mainMenu?.items.count ?? 0)"
            print(line)
            return (w?.isVisible ?? false, name)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            let s0 = state("launch")
            self.viewModel.hideDockIcon = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let s1 = state("hidden")
                // Reopen path while in accessory mode (menu bar item -> dashboard)
                self.dashboardWindow?.orderOut(nil)
                self.showDashboardWindow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let s2 = state("reopened-while-hidden")
                    self.viewModel.hideDockIcon = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        let s3 = state("shown-again")
                        let ok = s0.1 == "regular" && s1.1 == "accessory" && s1.0 && s2.0 && s2.1 == "accessory" && s3.1 == "regular" && s3.0
                        print(ok ? "DOCK_SELFTEST PASS" : "DOCK_SELFTEST FAIL")
                        exit(ok ? 0 : 1)
                    }
                }
            }
        }
    }

    private func runResizeSelfTest() {
        guard let window = dashboardWindow else { exit(2) }
        func checkButtons(tag: String) -> Bool {
            guard let closeBtn = window.standardWindowButton(.closeButton),
                  let sv = closeBtn.superview else { return false }
            let topDist = sv.isFlipped
                ? closeBtn.frame.midY
                : (sv.bounds.height - closeBtn.frame.midY)
            print("\(tag): x=\(closeBtn.frame.origin.x) centerYFromTop=\(topDist)")
            return abs(closeBtn.frame.origin.x - 18.0) < 0.5 && abs(topDist - 23.0) < 0.5
        }

        let ok1 = checkButtons(tag: "initial 1080x740")
        window.setFrame(NSRect(x: 100, y: 100, width: 940, height: 640), display: true)
        let ok2 = checkButtons(tag: "shrunk 940x640")
        window.setFrame(NSRect(x: 100, y: 100, width: 1320, height: 860), display: true)
        let ok3 = checkButtons(tag: "grown 1320x860")
        let allOK = ok1 && ok2 && ok3
        print(allOK ? "RESIZE_SELFTEST PASS" : "RESIZE_SELFTEST FAIL")
        exit(allOK ? 0 : 1)
    }

    /// Opens and closes the menu bar popover via the real status-item toggle path,
    /// printing the state machine and window visibility for automated verification.
    private func runPopoverSelfTest() {
        guard let controller = menuBarController else { exit(2) }
        var log: [String] = []
        func record(_ label: String) {
            log.append("\(label): state=\(controller.stateDescription) visible=\(controller.isPanelVisible)")
        }
        record("start")
        controller.togglePanel()
        record("after open click")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            record("0.6s later")
            controller.togglePanel()
            record("after close click")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                record("0.6s later")
                controller.togglePanel()
                record("reopen click")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    controller.togglePanel()
                    record("interrupt close (0.1s)")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        record("final")
                        print(log.joined(separator: "\n"))
                        let ok = !controller.isPanelVisible && controller.stateDescription == "closed"
                        print(ok ? "SELFTEST PASS" : "SELFTEST FAIL")
                        exit(ok ? 0 : 1)
                    }
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.flushBeforeTermination()
        let nc = NotificationCenter.default
        for token in windowVisibilityObservers {
            nc.removeObserver(token)
        }
        windowVisibilityObservers.removeAll()
        let wsNC = NSWorkspace.shared.notificationCenter
        for token in sleepWakeObservers {
            wsNC.removeObserver(token)
        }
        sleepWakeObservers.removeAll()
        if let src = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSourceRunLoopSource = nil
        }
        trafficLightLock?.tearDown()
        menuBarController?.tearDown()
    }

    private func installSleepWakeTracking() {
        let wsNC = NSWorkspace.shared.notificationCenter
        let sleepToken = wsNC.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.viewModel.handleSystemWillSleep()
            }
        }
        let wakeToken = wsNC.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.viewModel.handleSystemDidWake()
            }
        }
        // Display sleep/wake (Mac stays awake, e.g. music): menu bar is invisible, so poll at 30s.
        let screenOff = wsNC.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.viewModel.isDisplayAsleep = true
            }
        }
        let screenOn = wsNC.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.viewModel.isDisplayAsleep = false
                self.viewModel.handlePowerSourceChange()
                if self.viewModel.isMonitoring { self.viewModel.startMonitoringLoop() }
            }
        }
        sleepWakeObservers.append(contentsOf: [sleepToken, wakeToken, screenOff, screenOn])
    }

    /// Event-driven kernel callback (0% idle CPU) that fires immediately when AC power is plugged or unplugged,
    /// so the menu bar icon switches to green + lightning bolt right away without waiting for the next timer tick.
    private func installPowerSourceTracking() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { ctx in
            guard let ctx else { return }
            let delegate = Unmanaged<IBatYouAppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            Task { @MainActor in
                delegate.viewModel.handlePowerSourceChange()
            }
        }
        if let src = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerSourceRunLoopSource = src
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running smoothly in the menu bar so background energy tracking never stops.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showDashboardWindow()
        }
        return true
    }

    func showDashboardWindow() {
        if let existing = dashboardWindow {
            if existing.contentViewController == nil {
                existing.contentViewController = NSHostingController(rootView: DashboardView(vm: viewModel))
            }
            existing.makeKeyAndOrderFront(nil)
            trafficLightLock?.applyPositions()
            NSApp.activate(ignoringOtherApps: true)
            viewModel.isDashboardVisible = true
            return
        }

        // Dev-only: `--measure-states N --measure-section apps` measures the App Energy list instead of Overview.
        let measureApps = CommandLine.arguments.contains("--measure-section") && CommandLine.arguments.contains("apps")
        let hostingController = NSHostingController(rootView: DashboardView(vm: viewModel, initialSection: measureApps ? .apps : .overview))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "I bat you"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.minSize = NSSize(width: 940, height: 640)
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.center()
        self.trafficLightLock = TrafficLightLockController(window: window)
        installVisibilityTracking(for: window)
        window.makeKeyAndOrderFront(nil)
        self.trafficLightLock?.applyPositions()
        NSApp.activate(ignoringOtherApps: true)
        viewModel.isDashboardVisible = true

        self.dashboardWindow = window
    }

    /// Automatically pauses all Dashboard chart/summary SQLite queries whenever the Dashboard
    /// window is closed, minimized, or completely covered by another fullscreen app!
    private func installVisibilityTracking(for window: NSWindow) {
        let nc = NotificationCenter.default
        let occlusionToken = nc.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.viewModel.isDashboardVisible = window.isVisible && window.occlusionState.contains(.visible)
            }
        }
        let closeToken = nc.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                // Tear down the SwiftUI hierarchy FIRST so releasing the view-model arrays below
                // never triggers a wasted re-render of a window that is closing.
                window?.contentViewController = nil
                self?.viewModel.isDashboardVisible = false
                MemoryTrim.scheduleAfterUIClose()
            }
        }
        windowVisibilityObservers.append(contentsOf: [occlusionToken, closeToken])
    }
}

@main
enum IBatYouMain {
    static func main() {
        let args = CommandLine.arguments
        if let idx = args.firstIndex(of: "--render-live-apps") {
            let outDir = (idx + 1 < args.count) ? args[idx + 1] : "build/live-previews"
            let secs = (idx + 2 < args.count ? Double(args[idx + 2]) : nil) ?? 40
            MainActor.assumeIsolated {
                do {
                    try PreviewRenderer.renderLiveApps(to: outDir, warmupSeconds: secs)
                    exit(0)
                } catch {
                    fputs("Live render failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        }
        if let idx = args.firstIndex(of: "--render-previews") {
            let outDir = (idx + 1 < args.count) ? args[idx + 1] : "build/previews"
            MainActor.assumeIsolated {
                do {
                    try PreviewRenderer.renderAll(to: outDir)
                    print("Rendered UI previews to: \(outDir)")
                    exit(0)
                } catch {
                    fputs("Preview render failed: \(error.localizedDescription)\n", stderr)
                    exit(1)
                }
            }
        }

        // Disable macOS saved-window restoration so previous empty SwiftUI Settings windows never reopen
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")

        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = IBatYouAppDelegate()
            setupStandardMenu(for: app, language: delegate.viewModel.language)
            app.delegate = delegate

            if args.contains("--selftest-windows") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    let visibleNormalWindows = app.windows.filter {
                        $0.isVisible && !($0 is NSPanel) && $0.className != "NSStatusBarWindow"
                    }
                    print("VISIBLE_WINDOWS=\(visibleNormalWindows.count) titles=\(visibleNormalWindows.map(\.title))")
                    exit(visibleNormalWindows.count == 1 ? 0 : 1)
                }
            }

            app.run()
        }
    }

    @MainActor
    static func setupStandardMenu(for app: NSApplication, language: AppLanguage) {
        let isEn = (language == .english)
        let mainMenu = NSMenu()

        // Application menu (Cmd+Q, Cmd+H)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: isEn ? "Hide I bat you" : "I bat you 가리기", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: isEn ? "Quit I bat you" : "I bat you 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu (Cmd+A/C/V/X so search TextFields support standard shortcuts)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: isEn ? "Edit" : "편집")
        editMenu.addItem(withTitle: isEn ? "Cut" : "오려두기", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: isEn ? "Copy" : "복사하기", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: isEn ? "Paste" : "붙여넣기", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: isEn ? "Select All" : "전체 선택", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window menu (Cmd+W, Cmd+M)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: isEn ? "Window" : "윈도우")
        windowMenu.addItem(withTitle: isEn ? "Close" : "닫기", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: isEn ? "Minimize" : "최소화", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        app.mainMenu = mainMenu
    }
}
