import Foundation

/// Coarse, user-facing app/process category shown as a small label next to each ranking row.
public enum AppCategory: String, CaseIterable, Identifiable, Sendable, Codable {
    case browser
    case chat
    case ai
    case developer
    case productivity
    case music
    case video
    case graphics
    case games
    case business
    case finance
    case education
    case reference
    case news
    case lifestyle
    case health
    case travel
    case weather
    case sports
    case entertainment
    case utilities
    case security
    case system
    case installedTool
    case other

    public var id: String { rawValue }

    public func title(in language: AppLanguage) -> String {
        let en = language == .english
        switch self {
        case .browser: return en ? "Browser" : "브라우저"
        case .chat: return en ? "Chat & Calls" : "채팅·통화"
        case .ai: return "AI"
        case .developer: return en ? "Developer" : "개발 도구"
        case .productivity: return en ? "Productivity" : "생산성"
        case .music: return en ? "Music & Audio" : "음악·오디오"
        case .video: return en ? "Video" : "동영상"
        case .graphics: return en ? "Photo & Design" : "사진·디자인"
        case .games: return en ? "Games" : "게임"
        case .business: return en ? "Business" : "비즈니스"
        case .finance: return en ? "Finance" : "금융"
        case .education: return en ? "Education" : "교육"
        case .reference: return en ? "Reference" : "참고 자료"
        case .news: return en ? "News" : "뉴스"
        case .lifestyle: return en ? "Lifestyle" : "라이프스타일"
        case .health: return en ? "Health" : "건강"
        case .travel: return en ? "Travel & Maps" : "여행·지도"
        case .weather: return en ? "Weather" : "날씨"
        case .sports: return en ? "Sports" : "스포츠"
        case .entertainment: return en ? "Entertainment" : "엔터테인먼트"
        case .utilities: return en ? "Utility" : "유틸리티"
        case .security: return en ? "Security" : "보안"
        case .system: return en ? "System" : "시스템"
        case .installedTool: return en ? "Installed Tool" : "설치한 도구"
        case .other: return en ? "Other" : "기타"
        }
    }

    /// Maps Apple's `LSApplicationCategoryType` UTIs (`public.app-category.*`) to a category.
    public static func fromLSCategoryType(_ raw: String) -> AppCategory? {
        let key = raw.lowercased().replacingOccurrences(of: "public.app-category.", with: "")
        if key.hasSuffix("-games") || key == "games" { return .games }
        switch key {
        case "business": return .business
        case "developer-tools": return .developer
        case "education": return .education
        case "entertainment": return .entertainment
        case "finance": return .finance
        case "graphics-design", "photography": return .graphics
        case "healthcare-fitness", "medical": return .health
        case "lifestyle": return .lifestyle
        case "music": return .music
        case "news": return .news
        case "productivity": return .productivity
        case "reference", "books": return .reference
        // On macOS "social networking" apps are overwhelmingly messengers (KakaoTalk, Telegram, Discord...).
        case "social-networking": return .chat
        case "sports": return .sports
        case "travel", "navigation": return .travel
        case "utilities": return .utilities
        case "video": return .video
        case "weather": return .weather
        default: return nil
        }
    }
}

/// Resolved classification for one bundle / process.
public struct AppCategoryInfo: Sendable, Equatable, Hashable {
    public let category: AppCategory
    /// `true` for Apple-shipped apps (`com.apple.*`), rendered as "기본 · <category>".
    public let isAppleBuiltIn: Bool
    /// `true` when the user picked this category manually.
    public let isUserOverride: Bool

    public init(category: AppCategory, isAppleBuiltIn: Bool, isUserOverride: Bool = false) {
        self.category = category
        self.isAppleBuiltIn = isAppleBuiltIn
        self.isUserOverride = isUserOverride
    }

    /// Short chip text, e.g. `브라우저`, `기본 · 메모`-style `기본 · 생산성`, or `기본 앱`.
    public func label(in language: AppLanguage) -> String {
        let en = language == .english
        if category == .system { return category.title(in: language) }
        if isAppleBuiltIn {
            if category == .other { return en ? "Built-in" : "기본 앱" }
            return (en ? "Built-in · " : "기본 · ") + category.title(in: language)
        }
        return category.title(in: language)
    }
}

/// Offline, cached classifier. Works for any newly installed app on first sight:
/// 1) built-in exact table  2) `com.apple.*`  3) Info.plist `LSApplicationCategoryType`
/// 4) Info.plist heuristics (http/https URL handler, mic+camera with messaging keywords)
/// 5) name / bundle-ID keywords  6) executable-path hints  7) `기타`.
/// Cache is keyed by bundle ID and invalidated when the bundle's `Info.plist` changes (app update).
/// Call from the telemetry worker (it reads Info.plist on first sight), never from the main actor.
public final class AppCategoryResolver: @unchecked Sendable {
    private struct CacheEntry {
        let info: AppCategoryInfo
        let plistMTime: TimeInterval
        let path: String?
        var validatedAtUptime: TimeInterval
    }

    private let lock = NSLock()
    private var cache: [String: CacheEntry] = [:]
    private let revalidateSeconds: TimeInterval

    public init(revalidateSeconds: TimeInterval = 600) {
        self.revalidateSeconds = revalidateSeconds
    }

    public func resolve(bundleID: String, name: String, bundlePath: String?) -> AppCategoryInfo {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if var hit = cache[bundleID], hit.path == bundlePath {
            if now - hit.validatedAtUptime < revalidateSeconds {
                lock.unlock()
                return hit.info
            }
            lock.unlock()
            // Cheap stat() only; re-read Info.plist when the app was updated/replaced.
            let mtime = Self.plistModificationTime(appPath: bundlePath)
            lock.lock()
            if mtime == hit.plistMTime {
                hit.validatedAtUptime = now
                cache[bundleID] = hit
                lock.unlock()
                return hit.info
            }
        }
        lock.unlock()

        let mtime = Self.plistModificationTime(appPath: bundlePath)
        let info = Self.classify(bundleID: bundleID, name: name, bundlePath: bundlePath)
        lock.lock()
        if cache.count > 2048 { cache.removeAll(keepingCapacity: true) }
        cache[bundleID] = CacheEntry(info: info, plistMTime: mtime, path: bundlePath, validatedAtUptime: now)
        lock.unlock()
        return info
    }

    private static func plistModificationTime(appPath: String?) -> TimeInterval {
        guard let appPath, appPath.hasSuffix(".app") else { return 0 }
        var st = stat()
        let ok = (appPath + "/Contents/Info.plist").withCString { stat($0, &st) } == 0
        guard ok else { return -1 }
        return TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9
    }

    // MARK: - Pure classification (testable)

    public static func classify(bundleID: String, name: String, bundlePath: String?, infoPlist: [String: Any]? = nil) -> AppCategoryInfo {
        let lowerID = bundleID.lowercased()
        let isApple = lowerID.hasPrefix("com.apple.")
            || (bundlePath.map { $0.hasPrefix("/System/") || $0.hasPrefix("/usr/libexec/") || $0.hasPrefix("/usr/sbin/") || $0.hasPrefix("/Library/Apple/") } ?? false)

        if let known = knownBundleIDs[lowerID] {
            return AppCategoryInfo(category: known, isAppleBuiltIn: isApple)
        }
        if lowerID.hasPrefix("com.apple.xprotect") || lowerID.hasPrefix("com.apple.mrt") {
            return AppCategoryInfo(category: .security, isAppleBuiltIn: true)
        }

        // Raw executables (daemons, CLI tools): the install location says more than the name
        // (e.g. `photoanalysisd` is a system service, not a photo app).
        let isRawExecutable = bundleID.hasPrefix("process.")
            || (bundlePath.map { !$0.hasSuffix(".app") && !$0.contains(".app/") } ?? false)
        if isRawExecutable {
            let proc = bundleID.hasPrefix("process.") ? String(bundleID.dropFirst(8)).lowercased() : name.lowercased()
            if let devCat = cliToolCategory(proc) {
                return AppCategoryInfo(category: devCat, isAppleBuiltIn: isApple)
            }
            if let path = bundlePath, let cat = pathCategory(path) {
                return AppCategoryInfo(category: cat, isAppleBuiltIn: cat == .system || isApple)
            }
            if proc.count > 3 && proc.hasSuffix("d") && proc == proc.lowercased() {
                return AppCategoryInfo(category: .system, isAppleBuiltIn: isApple)
            }
        }

        let plist: [String: Any]? = infoPlist ?? {
            guard let p = bundlePath, p.hasSuffix(".app") else { return nil }
            return NSDictionary(contentsOfFile: p + "/Contents/Info.plist") as? [String: Any]
        }()

        let lowerName = name.lowercased()
        let haystack = lowerName + " " + lowerID
        let tokens = Set(haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        // Strong keyword signals that LS categories often get "wrong" (e.g. ChatGPT = productivity).
        if matches(haystack, tokens, aiWords) { return AppCategoryInfo(category: .ai, isAppleBuiltIn: isApple) }

        if let plist {
            if registersWebSchemes(plist) || matches(haystack, tokens, browserWords) {
                return AppCategoryInfo(category: .browser, isAppleBuiltIn: isApple)
            }
            let hasMic = plist["NSMicrophoneUsageDescription"] != nil
            let hasCam = plist["NSCameraUsageDescription"] != nil
            if (hasMic || hasCam) && matches(haystack, tokens, chatWords) {
                return AppCategoryInfo(category: .chat, isAppleBuiltIn: isApple)
            }
            if let raw = plist["LSApplicationCategoryType"] as? String, let cat = AppCategory.fromLSCategoryType(raw) {
                return AppCategoryInfo(category: cat, isAppleBuiltIn: isApple)
            }
        }

        for (cat, words) in keywordTable where matches(haystack, tokens, words) {
            return AppCategoryInfo(category: cat, isAppleBuiltIn: isApple)
        }

        if let path = bundlePath, let cat = pathCategory(path) {
            return AppCategoryInfo(category: cat, isAppleBuiltIn: cat == .system || isApple)
        }
        if bundleID.hasPrefix("process.") {
            let proc = String(bundleID.dropFirst("process.".count))
            if proc.hasSuffix("d") && proc.count > 3 && proc == proc.lowercased() {
                return AppCategoryInfo(category: .system, isAppleBuiltIn: isApple)
            }
        }
        return AppCategoryInfo(category: isApple ? .system : .other, isAppleBuiltIn: isApple)
    }

    private static func pathCategory(_ path: String) -> AppCategory? {
        if path.hasPrefix("/System/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/")
            || path.hasPrefix("/sbin/") || path.hasPrefix("/Library/Apple/") {
            return .system
        }
        if path.hasPrefix("/opt/homebrew/") || path.hasPrefix("/usr/local/") || path.contains("/.nvm/")
            || path.contains("/.cargo/") || path.contains("/.local/bin/") || path.contains("/miniconda")
            || path.contains("/anaconda") || path.contains("/.pyenv/") {
            return .installedTool
        }
        if path.hasPrefix("/bin/") || path.hasPrefix("/usr/bin/") {
            return .developer
        }
        if path.hasPrefix("/Users/") && !path.contains(".app/") && !path.hasSuffix(".app") {
            return .installedTool
        }
        return nil
    }

    private static let cliDeveloperTools: Set<String> = [
        "zsh", "bash", "sh", "fish", "login", "git", "node", "python", "python3", "ruby", "java", "swift",
        "swift-frontend", "swift-build", "swiftc", "sourcekit-lsp", "clang", "ld", "make", "cargo", "rustc",
        "go", "npm", "bun", "deno", "vim", "nvim", "tmux", "ssh", "brew", "docker", "claude", "codex", "gemini"
    ]

    private static func cliToolCategory(_ name: String) -> AppCategory? {
        if cliDeveloperTools.contains(name) || name.hasPrefix("python") || name.hasPrefix("swift-") { return .developer }
        if name == "ollama" { return .ai }
        return nil
    }

    private static func registersWebSchemes(_ plist: [String: Any]) -> Bool {
        guard let types = plist["CFBundleURLTypes"] as? [[String: Any]] else { return false }
        for t in types {
            if let schemes = t["CFBundleURLSchemes"] as? [String],
               schemes.contains(where: { $0.lowercased() == "http" || $0.lowercased() == "https" }) {
                return true
            }
        }
        return false
    }

    /// Words that are too generic as substrings ("line" in "timeline", "edge" in "knowledge") must match
    /// a whole token; everything else (≥ 4 letters) may match as a substring ("talk" in "KakaoTalk").
    private static let tokenOnlyWords: Set<String> = [
        "line", "edge", "meet", "call", "code", "note", "word", "menu", "sync", "drive", "game", "mail", "task",
        "docs", "bugs", "vibe", "nova", "fork", "warp", "bear", "craft", "tower", "draw", "window", "player",
        "pages", "numbers", "opera", "signal", "teams", "zoom", "radio"
    ]

    private static func matches(_ haystack: String, _ tokens: Set<String>, _ words: [String]) -> Bool {
        for w in words {
            if w.count <= 3 || tokenOnlyWords.contains(w) {
                if tokens.contains(w) { return true }
            } else if haystack.contains(w) {
                return true
            }
        }
        return false
    }

    private static let aiWords = ["chatgpt", "openai", "claude", "anthropic", "gemini", "copilot", "perplexity",
                                  "ollama", "lmstudio", "lm studio", "grok", "deepseek", "ai", "gpt", "llm", "mistral"]
    private static let browserWords = ["browser", "chrome", "chromium", "firefox", "safari", "brave", "vivaldi",
                                       "opera", "edge", "whale", "orion", "arc", "zen", "duckduckgo", "thebrowser"]
    private static let chatWords = ["chat", "talk", "messenger", "message", "slack", "discord", "telegram",
                                    "whatsapp", "signal", "kakao", "line", "zoom", "teams", "skype", "webex",
                                    "meet", "wechat", "facetime", "call", "viber"]

    private static let keywordTable: [(AppCategory, [String])] = [
        (.browser, browserWords),
        (.chat, chatWords),
        (.developer, ["xcode", "terminal", "iterm", "visual studio", "vscode", "code", "ide", "git", "github",
                      "docker", "simulator", "jetbrains", "intellij", "pycharm", "webstorm", "android studio",
                      "sublime", "cursor", "antigravity", "warp", "ghostty", "postman", "tower", "fork",
                      "sourcetree", "zed", "nova", "kitty", "alacritty", "dev"]),
        (.music, ["music", "spotify", "podcast", "audio", "sound", "radio", "melon", "genie", "flo", "tidal",
                  "bugs", "vibe", "soundcloud"]),
        (.video, ["video", "player", "vlc", "iina", "youtube", "netflix", "movie", "tv", "obs", "plex",
                  "infuse", "quicktime", "screen record", "wavve", "tving", "coupang play"]),
        (.graphics, ["photo", "image", "pixelmator", "figma", "sketch", "affinity", "lightroom", "photoshop",
                     "illustrator", "canva", "blender", "draw", "paint"]),
        (.productivity, ["note", "notion", "obsidian", "office", "word", "excel", "powerpoint", "docs",
                         "calendar", "todo", "task", "mail", "outlook", "bear", "craft", "evernote", "pdf",
                         "hwp", "hancom", "keynote", "pages", "numbers"]),
        (.games, ["game", "games", "steam", "epic games", "battle.net", "minecraft"]),
        (.security, ["antivirus", "vpn", "security", "protect", "malware", "1password", "bitwarden",
                     "password", "keychain", "firewall", "little snitch"]),
        (.utilities, ["utilit", "cleaner", "monitor", "battery", "clipboard", "raycast", "alfred", "bartender",
                      "amphetamine", "magnet", "rectangle", "menu", "finder", "launcher", "backup", "sync",
                      "drive", "dropbox", "onedrive", "keyboard", "mouse", "window"])
    ]

    /// Exact bundle IDs (lowercased) for common apps, Apple built-ins with a finer type, and known helpers.
    private static let knownBundleIDs: [String: AppCategory] = [
        // Apple built-ins
        "com.apple.safari": .browser,
        "com.apple.mobilesms": .chat,
        "com.apple.facetime": .chat,
        "com.apple.mail": .productivity,
        "com.apple.notes": .productivity,
        "com.apple.reminders": .productivity,
        "com.apple.ical": .productivity,
        "com.apple.addressbook": .productivity,
        "com.apple.iwork.pages": .productivity,
        "com.apple.iwork.numbers": .productivity,
        "com.apple.iwork.keynote": .productivity,
        "com.apple.freeform": .productivity,
        "com.apple.preview": .productivity,
        "com.apple.textedit": .productivity,
        "com.apple.music": .music,
        "com.apple.podcasts": .music,
        "com.apple.garageband10": .music,
        "com.apple.tv": .video,
        "com.apple.quicktimeplayerx": .video,
        "com.apple.finalcut": .video,
        "com.apple.imovieapp": .video,
        "com.apple.photos": .graphics,
        "com.apple.photo booth": .graphics,
        "com.apple.photobooth": .graphics,
        "com.apple.maps": .travel,
        "com.apple.findmy": .utilities,
        "com.apple.home": .utilities,
        "com.apple.journal": .lifestyle,
        "com.apple.weather": .weather,
        "com.apple.stocks": .finance,
        "com.apple.news": .news,
        "com.apple.ibooksx": .reference,
        "com.apple.dictionary": .reference,
        "com.apple.calculator": .utilities,
        "com.apple.clock": .utilities,
        "com.apple.appstore": .utilities,
        "com.apple.finder": .system,
        "com.apple.systempreferences": .system,
        "com.apple.controlcenter": .system,
        "com.apple.notificationcenterui": .system,
        "com.apple.dock": .system,
        "com.apple.systemuiserver": .system,
        "com.apple.loginwindow": .system,
        "com.apple.windowmanager": .system,
        "com.apple.spotlight": .system,
        "com.apple.activitymonitor": .utilities,
        "com.apple.console": .developer,
        "com.apple.terminal": .developer,
        "com.apple.dt.xcode": .developer,
        "com.apple.dt.instruments": .developer,
        "com.apple.iphonesimulator": .developer,
        "com.apple.passwords": .security,
        "com.apple.keychainaccess": .security,
        "com.apple.voiceover": .system,
        // Browsers
        "com.google.chrome": .browser, "com.google.chrome.canary": .browser, "org.mozilla.firefox": .browser,
        "com.brave.browser": .browser, "com.microsoft.edgemac": .browser, "company.thebrowser.browser": .browser,
        "com.operasoftware.opera": .browser, "com.vivaldi.vivaldi": .browser, "com.naver.whale": .browser,
        "com.kagi.kagimacos": .browser, "app.zen-browser.zen": .browser, "org.chromium.chromium": .browser,
        // Chat / calls
        "com.tinyspeck.slackmacgap": .chat, "com.kakao.kakaotalkmac": .chat, "com.hnc.discord": .chat,
        "ru.keepcoder.telegram": .chat, "org.telegram.desktop": .chat, "net.whatsapp.whatsapp": .chat,
        "org.whispersystems.signal-desktop": .chat, "jp.naver.line.mac": .chat, "us.zoom.xos": .chat,
        "com.microsoft.teams": .chat, "com.microsoft.teams2": .chat, "com.skype.skype": .chat,
        "com.tencent.xinwechat": .chat, "com.facebook.archon": .chat,
        // AI
        "com.openai.chat": .ai, "com.anthropic.claudefordesktop": .ai, "ai.perplexity.mac": .ai,
        "com.ollama.ollama": .ai, "com.xai.grok": .ai,
        // Developer
        "com.microsoft.vscode": .developer, "com.todesktop.230313mzl4w4u92": .developer,
        "com.googlecode.iterm2": .developer, "dev.warp.warp-stable": .developer, "com.mitchellh.ghostty": .developer,
        "com.google.antigravity": .developer, "dev.zed.zed": .developer, "com.sublimetext.4": .developer,
        "com.docker.docker": .developer, "com.postmanlabs.mac": .developer, "com.github.githubclient": .developer,
        // Media
        "com.spotify.client": .music, "com.iloen.melonmac": .music, "org.videolan.vlc": .video,
        "com.colliderli.iina": .video, "com.obsproject.obs-studio": .video,
        // Productivity / design
        "notion.id": .productivity, "md.obsidian": .productivity, "com.microsoft.word": .productivity,
        "com.microsoft.excel": .productivity, "com.microsoft.powerpoint": .productivity,
        "com.microsoft.outlook": .productivity, "com.figma.desktop": .graphics, "com.bohemiancoding.sketch3": .graphics,
        // Utilities / security
        "com.raycast.macos": .utilities, "com.runningwithcrayons.alfred": .utilities, "com.ibatyou.battery-monitor": .utilities,
        "com.1password.1password": .security, "com.bitwarden.desktop": .security,
        "com.valvesoftware.steam": .games
    ]
}
