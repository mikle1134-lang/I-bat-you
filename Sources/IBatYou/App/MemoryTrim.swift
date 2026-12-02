import Darwin
import Foundation

/// Hands freed heap pages back to macOS after UI (dashboard window / menu bar popover) is torn down.
/// SwiftUI + Charts leave tens of MB of freed-but-resident malloc pages behind; without this the
/// menu-bar-only process keeps ~60 MB instead of ~18 MB until the next memory-pressure event.
/// One-shot, coalesced, runs on the main queue only after a UI close — never periodic.
@MainActor
enum MemoryTrim {
    private static var isScheduled = false

    static func scheduleAfterUIClose(delay: TimeInterval = 0.6) {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            isScheduled = false
            _ = malloc_zone_pressure_relief(nil, 0)
        }
    }
}
