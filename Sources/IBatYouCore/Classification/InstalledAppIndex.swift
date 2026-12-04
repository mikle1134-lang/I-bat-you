import AppKit
import Foundation

/// An installed `.app` that a helper process may belong to.
public struct ParentAppMatch: Sendable, Equatable, Hashable {
    public let bundleID: String
    public let displayName: String
    public let bundlePath: String

    public init(bundleID: String, displayName: String, bundlePath: String) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundlePath = bundlePath
    }

    public func helperTitle(in language: AppLanguage) -> String {
        language == .english ? "\(displayName) helper" : "\(displayName)의 보조 프로세스"
    }

    public func helperDescription(in language: AppLanguage) -> String {
        language == .english
            ? "Background helper that belongs to \(displayName)"
            : "\(displayName) 앱에 딸린 보조 프로세스"
    }

    /// Reads the display name / bundle ID from an existing `.app` bundle.
    public static func fromAppPath(_ appPath: String) -> ParentAppMatch {
        let url = URL(fileURLWithPath: appPath)
        let fallback = url.deletingPathExtension().lastPathComponent
        let bundle = Bundle(path: appPath)
        return ParentAppMatch(
            bundleID: bundle?.bundleIdentifier ?? "app.\(fallback)",
            displayName: (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? fallback,
            bundlePath: appPath
        )
    }
}

/// Maps a helper process (bundle-ID-like name such as `com.compresso`, or a binary inside an `.app`)
/// to the installed app it belongs to. Directory scan is lazy and cached; no network.
public final class InstalledAppIndex: @unchecked Sendable {
    public static let shared = InstalledAppIndex()

    private let lock = NSLock()
    private var apps: [ParentAppMatch] = []
    private var builtAtUptime: TimeInterval = -.infinity
    private let rebuildSeconds: TimeInterval

    public init(rebuildSeconds: TimeInterval = 600) {
        self.rebuildSeconds = rebuildSeconds
    }

    public func match(name: String, bundleID: String, path: String?) -> ParentAppMatch? {
        ParentAppResolver.match(name: name, bundleID: bundleID, path: path, apps: snapshot())
    }

    private func snapshot() -> [ParentAppMatch] {
        lock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if now - builtAtUptime < rebuildSeconds, !apps.isEmpty {
            let copy = apps
            lock.unlock()
            return copy
        }
        lock.unlock()
        let built = Self.scanInstalledApps()
        lock.lock()
        apps = built
        builtAtUptime = now
        lock.unlock()
        return built
    }

    /// `/Applications`, `~/Applications`, `/System/Applications`, plus one nesting level (Setapp etc.).
    public static func scanInstalledApps() -> [ParentAppMatch] {
        var seen = Set<String>()
        var out: [ParentAppMatch] = []
        var roots = ["/Applications", "/System/Applications"]
        if let home = FileManager.default.urls(for: .applicationDirectory, in: .userDomainMask).first {
            roots.append(home.path)
        }
        for root in roots {
            appendApps(in: root, depth: 0, maxDepth: 1, seen: &seen, into: &out)
        }
        return out
    }

    private static func appendApps(
        in directory: String,
        depth: Int,
        maxDepth: Int,
        seen: inout Set<String>,
        into out: inout [ParentAppMatch]
    ) {
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
        for item in items {
            let path = directory + "/" + item
            if item.hasSuffix(".app") {
                let match = ParentAppMatch.fromAppPath(path)
                if seen.insert(match.bundleID.lowercased()).inserted {
                    out.append(match)
                }
            } else if depth < maxDepth, item != "." && item != ".." {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                    appendApps(in: path, depth: depth + 1, maxDepth: maxDepth, seen: &seen, into: &out)
                }
            }
        }
    }
}

/// Pure matching used by `InstalledAppIndex` and unit tests (inject a catalog; no disk I/O required).
public enum ParentAppResolver {
    /// Vendors / generic last labels that must not fuzzy-match every app from that vendor.
    private static let reservedLastLabels: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "co", "uk", "us", "kr", "jp", "me", "cc", "tv", "fm", "ai",
        "apple", "google", "microsoft", "adobe", "amazon", "facebook", "meta", "github", "gitlab",
        "mozilla", "twitter", "x", "naver", "kakao", "samsung", "intel", "nvidia"
    ]

    public static func looksLikeBundleID(_ raw: String) -> Bool {
        let s = normalizedID(raw)
        guard !s.contains(" "), s.contains("."), s.count >= 5 else { return false }
        let parts = s.split(separator: ".")
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    /// Returns the parent app when `path` is inside a `.app`, or when the process name / bundle ID
    /// is a reverse-DNS identifier that matches an installed app. Returns `nil` when this row *is* the app.
    public static func match(name: String, bundleID: String, path: String?, apps: [ParentAppMatch]) -> ParentAppMatch? {
        if let path, let appPath = ProcessEnergyCollector.extractAppBundlePath(from: path) {
            let isTheAppItself = path == appPath || path.hasSuffix(".app")
            if !isTheAppItself {
                if let known = apps.first(where: { $0.bundlePath == appPath }) {
                    return known
                }
                return ParentAppMatch.fromAppPath(appPath)
            }
            return nil
        }

        var keys: [String] = []
        for raw in [bundleID, name] {
            let key = normalizedID(raw)
            if looksLikeBundleID(key), !keys.contains(key) { keys.append(key) }
        }
        guard !keys.isEmpty else { return nil }

        let byID = Dictionary(apps.map { ($0.bundleID.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })

        for key in keys {
            if let exact = byID[key] { return exact }
        }
        for key in keys {
            let hits = apps.filter { $0.bundleID.lowercased().hasPrefix(key + ".") }
            if hits.count == 1 { return hits[0] }
        }
        for key in keys {
            guard let last = key.split(separator: ".").last.map(String.init),
                  last.count >= 4,
                  !reservedLastLabels.contains(last) else { continue }
            let hits = apps.filter {
                normalizedName($0.displayName) == last
                    || $0.bundleID.lowercased().split(separator: ".").last.map(String.init) == last
            }
            if hits.count == 1 { return hits[0] }
        }
        return nil
    }

    private static func normalizedID(_ raw: String) -> String {
        var s = raw.lowercased()
        if s.hasPrefix("process.") { s = String(s.dropFirst(8)) }
        return s
    }

    private static func normalizedName(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
