import Foundation

/// Plain-language (KO/EN) explanations for apps and processes users see in the ranking.
/// Pure lookups plus a small cache; no IO besides string work, safe on any actor.
public enum ProcessCatalog {
    private struct Entry { let ko: String; let en: String }
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Entry] = [:]

    public static func describe(
        bundleID: String,
        name: String,
        path: String?,
        category: AppCategory,
        language: AppLanguage
    ) -> String {
        let key = bundleID + "\u{1F}" + name
        cacheLock.lock()
        if let hit = cache[key] {
            cacheLock.unlock()
            return language == .english ? hit.en : hit.ko
        }
        cacheLock.unlock()
        let e = resolve(bundleID: bundleID, name: name, path: path, category: category)
        cacheLock.lock()
        if cache.count > 4096 { cache.removeAll(keepingCapacity: true) }
        cache[key] = e
        cacheLock.unlock()
        return language == .english ? e.en : e.ko
    }

    private static func resolve(bundleID: String, name: String, path: String?, category: AppCategory) -> Entry {
        let lowerID = bundleID.lowercased()
        let procName = bundleID.hasPrefix("process.") ? String(bundleID.dropFirst("process.".count)) : name
        let lowerName = procName.lowercased()

        if let e = byBundleID[lowerID] ?? byName[lowerName] ?? byName[name.lowercased()] { return e }
        if lowerID.hasPrefix("com.apple.xprotect") || lowerName.hasPrefix("xprotect") {
            return Entry(ko: "Apple 악성코드 검사 (XProtect) — 앱·파일을 백그라운드에서 검사", en: "Apple's malware scanner (XProtect), checks apps & files in the background")
        }
        for (prefix, e) in byNamePrefix where lowerName.hasPrefix(prefix) { return e }
        if name.contains("손쉬운 사용") || lowerID.hasPrefix("com.apple.accessibility") {
            return Entry(ko: "손쉬운 사용 기능 (VoiceOver·확대·키보드 제어 등) 지원", en: "Accessibility services (VoiceOver, Zoom, keyboard control)")
        }
        if name.contains("제어 센터") { return byBundleID["com.apple.controlcenter"]! }
        if name.contains("알림 센터") { return byBundleID["com.apple.notificationcenterui"]! }

        // Chromium / Electron helpers: "Google Chrome Helper (Renderer)", "Slack Helper (GPU)"...
        if let r = procName.range(of: " Helper") {
            let parent = String(procName[..<r.lowerBound])
            let rest = procName[r.upperBound...].lowercased()
            let (koKind, enKind): (String, String) =
                rest.contains("renderer") ? ("웹 페이지·화면 그리기", "page rendering")
                : rest.contains("gpu") ? ("GPU 그래픽 처리", "GPU graphics")
                : rest.contains("plugin") ? ("플러그인 실행", "plug-ins")
                : rest.contains("alert") ? ("알림 표시", "notifications")
                : ("백그라운드 작업", "background work")
            return Entry(ko: "\(parent)의 보조 프로세스 (\(koKind))", en: "\(parent) helper process (\(enKind))")
        }

        if let path {
            if path.hasSuffix(".app") {
                // A real app bundle: describe it by its category, wherever it is installed.
                return genericAppEntry(category)
            }
            if let r = path.range(of: ".app/") {
                let appName = URL(fileURLWithPath: String(path[..<r.lowerBound]) + ".app").deletingPathExtension().lastPathComponent
                return Entry(ko: "\(appName) 앱에 딸린 보조 프로세스", en: "Helper process bundled with \(appName)")
            }
            let daemon = isDaemonName(lowerName)
            if path.hasPrefix("/System/Library/") || path.hasPrefix("/usr/libexec/") || path.hasPrefix("/usr/sbin/") || path.hasPrefix("/sbin/") {
                return daemon
                    ? Entry(ko: "macOS 시스템 서비스 (백그라운드에서 자동 실행)", en: "macOS system service (runs automatically in the background)")
                    : Entry(ko: "macOS 시스템 구성요소", en: "macOS system component")
            }
            if path.hasPrefix("/Library/Apple/") {
                return Entry(ko: "Apple 보안·시스템 구성요소", en: "Apple security / system component")
            }
            if path.hasPrefix("/opt/homebrew/") || path.hasPrefix("/usr/local/") {
                return Entry(ko: "직접 설치한 명령줄 도구 (Homebrew 등)", en: "Command-line tool you installed (Homebrew etc.)")
            }
            if path.hasPrefix("/bin/") || path.hasPrefix("/usr/bin/") {
                return Entry(ko: "macOS 기본 명령줄 도구", en: "Built-in macOS command-line tool")
            }
            if path.hasPrefix("/Library/") {
                return daemon
                    ? Entry(ko: "설치한 앱이 등록한 백그라운드 서비스", en: "Background service installed by an app")
                    : Entry(ko: "설치한 앱의 구성요소", en: "Component installed by an app")
            }
            if path.hasPrefix("/Users/") {
                return Entry(ko: "사용자 폴더에서 실행된 프로그램 (직접 설치·개발 도구)", en: "Program run from your home folder (installed / dev tool)")
            }
        }
        if bundleID.hasPrefix("process.") {
            return isDaemonName(lowerName)
                ? Entry(ko: "백그라운드 서비스 (이름 끝 'd' = 데몬)", en: "Background service (trailing 'd' = daemon)")
                : Entry(ko: "명령줄·백그라운드 프로세스", en: "Command-line / background process")
        }
        return genericAppEntry(category)
    }

    private static func isDaemonName(_ lower: String) -> Bool {
        lower.count > 3 && lower.hasSuffix("d") && !lower.hasSuffix("ed") || lower.hasSuffix("agent") || lower.hasSuffix("service")
    }

    private static func genericAppEntry(_ c: AppCategory) -> Entry {
        switch c {
        case .browser: return Entry(ko: "웹 브라우저", en: "Web browser")
        case .chat: return Entry(ko: "메신저·통화 앱", en: "Messaging / calling app")
        case .ai: return Entry(ko: "AI 도우미 앱", en: "AI assistant app")
        case .developer: return Entry(ko: "개발·터미널 도구", en: "Developer / terminal tool")
        case .productivity: return Entry(ko: "문서·메모·일정 같은 생산성 앱", en: "Productivity app (docs, notes, calendar)")
        case .music: return Entry(ko: "음악·오디오 앱", en: "Music / audio app")
        case .video: return Entry(ko: "동영상 재생·편집 앱", en: "Video app")
        case .graphics: return Entry(ko: "사진·디자인 앱", en: "Photo / design app")
        case .games: return Entry(ko: "게임", en: "Game")
        case .security: return Entry(ko: "보안·암호 관리 앱", en: "Security / password app")
        case .system: return Entry(ko: "macOS 시스템 구성요소", en: "macOS system component")
        case .installedTool: return Entry(ko: "직접 설치한 도구", en: "Tool you installed")
        case .utilities: return Entry(ko: "유틸리티 앱", en: "Utility app")
        case .other: return Entry(ko: "일반 앱", en: "App")
        default: return Entry(ko: "\(c.title(in: .korean)) 앱", en: "\(c.title(in: .english)) app")
        }
    }

    private static func e(_ ko: String, _ en: String) -> Entry { Entry(ko: ko, en: en) }

    private static let byBundleID: [String: Entry] = [
        "com.apple.controlcenter": e("제어 센터 — 메뉴 막대의 Wi-Fi·소리·밝기 패널", "Control Center (Wi-Fi, sound, brightness panel)"),
        "com.apple.notificationcenterui": e("알림 센터 — 알림 배너와 위젯 표시", "Notification Center (banners & widgets)"),
        "com.apple.dock": e("Dock과 Launchpad·Mission Control 화면", "Dock, Launchpad & Mission Control"),
        "com.apple.systemuiserver": e("메뉴 막대 오른쪽 아이콘 관리", "Menu bar status icons"),
        "com.apple.finder": e("Finder — 파일·폴더 탐색기", "Finder (files & folders)"),
        "com.apple.loginwindow": e("로그인 화면·사용자 세션 관리", "Login window & user session"),
        "com.apple.windowmanager": e("스테이지 매니저·창 정리", "Stage Manager / window management"),
        "com.apple.spotlight": e("스포트라이트 검색 창", "Spotlight search UI"),
        "com.apple.terminal": e("터미널 — 명령어를 입력하는 앱", "Terminal (command-line app)"),
        "com.apple.activitymonitor": e("활동 모니터 — 프로세스·자원 확인", "Activity Monitor"),
        "com.apple.safari": e("Apple 기본 웹 브라우저", "Apple's web browser"),
        "com.apple.mobilesms": e("메시지 — iMessage·문자", "Messages (iMessage / SMS)"),
        "com.apple.facetime": e("FaceTime 영상·음성 통화", "FaceTime calls"),
        "com.apple.notes": e("메모 앱", "Notes"),
        "com.apple.preview": e("미리보기 — PDF·이미지 보기", "Preview (PDF & images)"),
        "com.apple.home": e("홈 — 스마트홈 기기 제어", "Home (smart-home control)"),
        "com.apple.findmy": e("나의 찾기 — 기기·물건 위치 찾기", "Find My (locate devices & items)"),
        "com.apple.journal": e("일기 앱", "Journal"),
        "com.apple.podcasts": e("팟캐스트 앱", "Podcasts"),
        "com.apple.music": e("음악 앱", "Music"),
        "com.apple.photos": e("사진 앱", "Photos"),
        "com.apple.mail": e("메일 앱", "Mail"),
        "com.apple.systempreferences": e("시스템 설정", "System Settings"),
        "com.ibatyou.battery-monitor": e("이 앱 — 배터리·전력 모니터", "This app (battery & power monitor)"),
        "com.google.antigravity": e("Google Antigravity — AI 코딩 도구", "Google Antigravity (AI coding IDE)")
    ]

    private static let byNamePrefix: [(String, Entry)] = [
        ("mdworker", e("스포트라이트 색인 — 파일 내용을 읽어 검색 목록에 추가", "Spotlight indexing worker")),
        ("mds", e("스포트라이트 색인 — 검색용 파일 목록 관리", "Spotlight index server")),
        ("intelligence", e("Apple 인텔리전스 작업 (AI 기능 처리)", "Apple Intelligence tasks")),
        ("siri", e("Siri 관련 서비스", "Siri service")),
        ("com.apple.webkit", e("Safari·웹 화면을 그리는 WebKit 보조 프로세스", "WebKit web-content helper")),
        ("wallpaper", e("배경화면 표시", "Desktop wallpaper")),
        ("python", e("파이썬 스크립트 실행", "Python script runtime")),
        ("swift-", e("Swift 컴파일러·빌드 도구", "Swift compiler / build tool")),
        ("node", e("Node.js — 자바스크립트 실행 (개발 도구·AI CLI 등)", "Node.js JavaScript runtime")),
        ("ruby", e("Ruby 스크립트 실행", "Ruby runtime")),
        ("java", e("Java 프로그램 실행", "Java runtime"))
    ]

    private static let byName: [String: Entry] = [
        "kernel_task": e("시스템 핵심(커널) — 발열 관리 위해 CPU를 일부러 점유하기도 함", "macOS kernel; also throttles CPU to manage heat"),
        "windowserver": e("화면 그리기 — 모든 창·애니메이션을 화면에 합성", "Draws & composites every window on screen"),
        "launchd": e("다른 모든 프로세스를 실행·관리하는 시스템 관리자", "Starts & supervises every other process"),
        "corespotlightd": e("스포트라이트 색인 — 앱 안의 내용 검색 준비", "Spotlight in-app content indexing"),
        "spotlightknowledged": e("스포트라이트 검색 추천 정보", "Spotlight knowledge / suggestions"),
        "modelmanagerd": e("Apple 인텔리전스 AI 모델 관리", "Apple Intelligence model manager"),
        "generativeexperiencesd": e("Apple 인텔리전스 생성형 기능 (글쓰기 도구 등)", "Apple Intelligence generative features"),
        "setstoreupdateservice": e("앱·시스템 구성요소 업데이트 확인·다운로드", "Checks & downloads app / component updates"),
        "applecentaurialpha": e("Apple 내부 시스템 구성요소 (공개 설명 없음)", "Internal Apple system component (undocumented)"),
        "searchpartyd": e("나의 찾기 — 위치 네트워크(기기·AirTag 찾기)", "Find My network (devices & AirTags)"),
        "findmylocateagent": e("나의 찾기 위치 확인", "Find My location agent"),
        "coreaudiod": e("소리 재생·녹음 오디오 엔진", "Audio engine (playback & recording)"),
        "bluetoothd": e("블루투스 연결 (에어팟·키보드·마우스)", "Bluetooth connections"),
        "cloudd": e("iCloud 동기화", "iCloud sync"),
        "bird": e("iCloud Drive 파일 동기화", "iCloud Drive file sync"),
        "cloudphotod": e("iCloud 사진 동기화", "iCloud Photos sync"),
        "photoanalysisd": e("사진 분석 — 얼굴·사물 인식, 추억 만들기", "Photo analysis (faces, objects, memories)"),
        "mediaanalysisd": e("사진·영상 내용 분석 (텍스트 인식 등)", "Photo / video content analysis"),
        "photolibraryd": e("사진 보관함 관리", "Photos library service"),
        "syspolicyd": e("앱 서명·보안 정책 확인 (Gatekeeper)", "Gatekeeper app security checks"),
        "trustd": e("인증서·서명 신뢰 확인", "Certificate trust evaluation"),
        "securityd": e("키체인·암호화 보안 서비스", "Keychain & security service"),
        "secd": e("키체인 동기화·보안", "Keychain sync & security"),
        "tccd": e("개인정보 접근 권한(카메라·마이크 등) 관리", "Privacy permissions (camera, mic...)"),
        "amfid": e("앱 코드 서명 검사", "Code-signature checks"),
        "locationd": e("위치 서비스", "Location services"),
        "powerd": e("전원·잠자기 관리", "Power & sleep management"),
        "thermalmonitord": e("발열 감시", "Thermal monitoring"),
        "corebrightnessd": e("화면 밝기·True Tone·Night Shift 조절", "Brightness, True Tone & Night Shift"),
        "softwareupdated": e("macOS 소프트웨어 업데이트", "macOS software update"),
        "backupd": e("Time Machine 백업", "Time Machine backup"),
        "backupd-helper": e("Time Machine 백업 보조", "Time Machine backup helper"),
        "nsurlsessiond": e("앱들의 백그라운드 다운로드·업로드", "Background downloads / uploads for apps"),
        "apsd": e("푸시 알림 서버 연결", "Apple push-notification connection"),
        "logd": e("시스템 로그 기록", "System logging"),
        "opendirectoryd": e("사용자 계정·로그인 정보", "User account directory"),
        "configd": e("네트워크 설정 관리", "Network configuration"),
        "mdnsresponder": e("네트워크 이름 확인 (DNS·Bonjour)", "DNS & Bonjour name resolution"),
        "airportd": e("Wi-Fi 연결 관리", "Wi-Fi management"),
        "wifid": e("Wi-Fi 연결 관리", "Wi-Fi management"),
        "sharingd": e("AirDrop·Handoff·공유", "AirDrop, Handoff & sharing"),
        "rapportd": e("내 기기 간 연결 (Handoff·연속성)", "Device-to-device link (Continuity)"),
        "useractivityd": e("Handoff 작업 이어하기", "Handoff activity"),
        "contactsd": e("연락처 동기화", "Contacts sync"),
        "calendaragent": e("캘린더 동기화", "Calendar sync"),
        "imagent": e("iMessage·FaceTime 연결", "iMessage / FaceTime connection"),
        "identityservicesd": e("iMessage·FaceTime 계정 연결", "iMessage / FaceTime identity"),
        "callservicesd": e("전화·FaceTime 통화 처리", "Phone & FaceTime calls"),
        "avconferenced": e("영상·음성 통화 미디어 처리", "Video / audio call media"),
        "assistantd": e("Siri 처리", "Siri"),
        "suggestd": e("추천·제안 정보 수집", "Siri suggestions"),
        "knowledge-agent": e("사용 패턴 학습 (Siri 제안 등)", "Usage-pattern learning"),
        "biomed": e("사용 패턴 기록 (화면 시간·제안용)", "Usage-pattern history (Screen Time, suggestions)"),
        "duetexpertd": e("기기 사용 패턴 분석", "Device usage prediction"),
        "dasd": e("백그라운드 작업 일정 관리 (배터리 상황 보고 실행 시점 결정)", "Background task scheduler"),
        "runningboardd": e("앱 실행 상태·자원 관리", "App lifecycle & resource manager"),
        "distnoted": e("앱 사이 신호 전달", "Inter-app notifications"),
        "cfprefsd": e("앱 설정 값 읽기·저장", "App preferences storage"),
        "usernoted": e("알림 배너 처리", "User notifications"),
        "notifyd": e("시스템 신호 전달", "System notifications"),
        "fileproviderd": e("iCloud Drive·Dropbox 같은 클라우드 파일 연결", "Cloud file providers"),
        "revisiond": e("문서 버전 저장", "Document versions"),
        "quicklookd": e("빠른 보기 미리보기", "Quick Look previews"),
        "iconservicesagent": e("앱 아이콘 캐시", "Icon cache"),
        "fontd": e("폰트 관리", "Font service"),
        "lsd": e("어떤 파일을 어떤 앱으로 열지 관리", "Launch Services (app ↔ file types)"),
        "coreservicesd": e("앱 실행·파일 연결 핵심 서비스", "Core Services"),
        "universalaccessd": e("손쉬운 사용 기능", "Accessibility"),
        "fseventsd": e("파일 변경 감시 (검색·백업용)", "File-change tracking"),
        "diskarbitrationd": e("디스크 연결·마운트 관리", "Disk mounting"),
        "kernelmanagerd": e("커널 확장 관리", "Kernel extension manager"),
        "sandboxd": e("앱 샌드박스 보안", "App sandbox"),
        "mediaremoted": e("재생 중인 미디어 제어", "Now-playing media control"),
        "replayd": e("화면 녹화", "Screen recording"),
        "screencapture": e("스크린샷", "Screenshots"),
        "watchdogd": e("시스템 멈춤 감시", "System hang watchdog"),
        "sysmond": e("시스템 사용량 정보 제공 (활동 모니터용)", "System stats provider"),
        "spindump": e("멈춘 앱 진단 기록", "Hang diagnostics"),
        "reportcrash": e("앱 충돌 보고서 작성", "Crash reports"),
        "analyticsd": e("진단·사용 분석 데이터", "Diagnostics & analytics"),
        "symptomsd": e("네트워크 상태 분석", "Network diagnostics"),
        "mobileassetd": e("시스템 자료(음성·사전·AI 모델) 다운로드", "System asset downloads"),
        "storedownloadd": e("App Store 다운로드", "App Store downloads"),
        "appstoreagent": e("App Store 업데이트 확인", "App Store agent"),
        "akd": e("Apple 계정 인증", "Apple Account auth"),
        "accountsd": e("계정 정보 관리", "Accounts"),
        "controlcenter": e("제어 센터 — Wi-Fi·소리·밝기 패널", "Control Center"),
        "dock": e("Dock과 Mission Control", "Dock & Mission Control"),
        "finder": e("Finder — 파일 탐색기", "Finder"),
        "loginwindow": e("로그인 화면·사용자 세션", "Login window & session"),
        "systemuiserver": e("메뉴 막대 아이콘 관리", "Menu bar icons"),
        // Shells & CLI tools
        "zsh": e("터미널 셸 — 입력한 명령어를 실행", "Terminal shell (runs your commands)"),
        "bash": e("터미널 셸 — 입력한 명령어를 실행", "Terminal shell"),
        "sh": e("셸 스크립트 실행", "Shell script"),
        "fish": e("터미널 셸 (fish)", "fish shell"),
        "login": e("터미널 창 로그인 세션", "Terminal login session"),
        "ssh": e("원격 서버 접속 (SSH)", "SSH remote connection"),
        "sshd": e("원격 접속 받기 (SSH 서버)", "SSH server"),
        "git": e("Git — 코드 버전 관리", "Git version control"),
        "clang": e("C/C++ 컴파일러", "C/C++ compiler"),
        "ld": e("프로그램 링커 (빌드 마지막 단계)", "Linker"),
        "make": e("빌드 도구", "Build tool"),
        "cargo": e("Rust 빌드 도구", "Rust build tool"),
        "rustc": e("Rust 컴파일러", "Rust compiler"),
        "go": e("Go 언어 도구", "Go toolchain"),
        "swift": e("Swift 실행·빌드", "Swift toolchain"),
        "sourcekit-lsp": e("Swift 코드 자동완성 서버", "Swift language server"),
        "brew": e("Homebrew — 프로그램 설치 도구", "Homebrew package manager"),
        "npm": e("자바스크립트 패키지 설치", "npm package manager"),
        "bun": e("Bun — 자바스크립트 실행", "Bun JavaScript runtime"),
        "deno": e("Deno — 자바스크립트 실행", "Deno runtime"),
        "docker": e("Docker 컨테이너", "Docker"),
        "com.docker.backend": e("Docker 컨테이너 엔진", "Docker engine"),
        "vim": e("터미널 텍스트 편집기", "Terminal text editor"),
        "nvim": e("터미널 텍스트 편집기 (Neovim)", "Neovim editor"),
        "tmux": e("터미널 화면 분할·세션 유지", "Terminal multiplexer"),
        "caffeinate": e("잠자기 방지 명령", "Prevents sleep"),
        "top": e("터미널 프로세스 모니터", "Terminal process monitor"),
        "htop": e("터미널 프로세스 모니터", "Terminal process monitor"),
        "curl": e("인터넷에서 파일 받기", "Download tool"),
        "ffmpeg": e("동영상·오디오 변환", "Video / audio converter"),
        "sudo": e("관리자 권한으로 명령 실행", "Run as administrator"),
        "claude": e("Claude Code — AI 코딩 명령줄 도구", "Claude Code AI CLI"),
        "codex": e("Codex — AI 코딩 명령줄 도구", "Codex AI CLI"),
        "gemini": e("Gemini — AI 명령줄 도구", "Gemini AI CLI"),
        "ollama": e("로컬 AI 모델 실행", "Local AI model runner")
    ]
}
