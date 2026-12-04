import IBatYouCore
import SwiftUI

/// Warm Orange-based macOS palette paired with clean secondary accents for comparison & temperature.
enum AppTheme {
    /// Primary brand & interactive accent — Vibrant macOS Orange
    static let accent = Color.orange

    /// Secondary contrast accent — Crisp macOS Blue (used for App B comparison & secondary metrics)
    static let blue = Color.blue

    /// Cool thermal accent — Cyan / Teal for normal battery temperatures
    static let cool = Color.cyan

    /// Tertiary accent — Purple / Indigo for memory metrics
    static let memory = Color.purple

    /// Healthy / charging green
    static let green = Color.green

    /// Critical alert red (low battery <= 15% or high temperature >= 42°C)
    static let critical = Color.red

    static func batteryColor(for bat: BatterySnapshot?) -> Color {
        guard let bat else { return .green }
        if bat.isCharging { return .green }
        if bat.chargePercent <= 15 { return .red }
        if bat.chargePercent <= 35 { return .orange }
        return .green
    }

    static func categoryTint(_ c: AppCategory) -> Color {
        switch c {
        case .browser: return .blue
        case .chat: return .green
        case .ai: return .purple
        case .developer, .installedTool: return .indigo
        case .music, .video, .entertainment, .games: return .pink
        case .graphics: return .teal
        case .security: return .red
        case .system: return .gray
        case .utilities: return .brown
        default: return .orange
        }
    }

    static func thermalColor(_ tempC: Double) -> Color {
        if tempC >= 42.0 { return .red }
        if tempC >= 36.0 { return .orange }
        return .cyan
    }
}
