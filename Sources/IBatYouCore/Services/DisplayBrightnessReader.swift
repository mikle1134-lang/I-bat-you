import CoreGraphics
import Darwin
import Foundation

/// Reads the built-in display's brightness (0...1) through the private `DisplayServices` framework,
/// resolved lazily with `dlopen`/`dlsym` (no IOKit registry walk, no polling thread). Returns `nil`
/// when there is no built-in display (clamshell / desktop Mac) or the symbol is unavailable.
/// Call from the telemetry worker only; results are cached for `minInterval` seconds.
public final class DisplayBrightnessReader: @unchecked Sendable {
    private typealias GetBrightnessFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias CoreDisplayGetFn = @convention(c) (UInt32) -> Double

    private let lock = NSLock()
    private var didLoad = false
    private var getBrightness: GetBrightnessFn?
    private var coreDisplayGet: CoreDisplayGetFn?
    private var lastValue: Double?
    private var lastReadUptime: TimeInterval = -.infinity
    public let minInterval: TimeInterval

    public init(minInterval: TimeInterval = 20) {
        self.minInterval = minInterval
    }

    public func read(force: Bool = false) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, now - lastReadUptime < minInterval { return lastValue }
        lastReadUptime = now
        loadSymbolsIfNeeded()
        guard let display = Self.builtInDisplayID() else {
            lastValue = nil
            return nil
        }
        if let fn = getBrightness {
            var value: Float = -1
            if fn(display, &value) == 0, value >= 0, value <= 1.0001 {
                lastValue = Double(min(1, value))
                return lastValue
            }
        }
        if let fn = coreDisplayGet {
            let v = fn(display)
            if v >= 0, v <= 1.0001 {
                lastValue = min(1, v)
                return lastValue
            }
        }
        lastValue = nil
        return nil
    }

    private func loadSymbolsIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        if let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
           let sym = dlsym(h, "DisplayServicesGetBrightness") {
            getBrightness = unsafeBitCast(sym, to: GetBrightnessFn.self)
        }
        if let h = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
           let sym = dlsym(h, "CoreDisplay_Display_GetUserBrightness") {
            coreDisplayGet = unsafeBitCast(sym, to: CoreDisplayGetFn.self)
        }
    }

    private static func builtInDisplayID() -> UInt32? {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return nil }
        for i in 0..<Int(count) where CGDisplayIsBuiltin(ids[i]) != 0 {
            // Skip a built-in panel that is asleep / closed (clamshell).
            if CGDisplayIsAsleep(ids[i]) != 0 { return nil }
            return ids[i]
        }
        return nil
    }
}

/// When to show the "화면 밝기" item: built-in display at ≥ 75 % while running on battery.
/// At that level the panel alone typically draws several watts on a MacBook — often more than
/// every app combined at idle — which is why macOS lists it under "Using Significant Energy".
public enum BrightnessEnergyRule {
    public static let threshold: Double = 0.75

    public static func isSignificant(brightness: Double?, onBattery: Bool) -> Bool {
        guard let b = brightness, onBattery else { return false }
        return b >= threshold
    }
}
