<p align="center">
  <img src="docs/icon.png" width="150" alt="I bat you App Icon" />
</p>

<h1 align="center">I bat you</h1>

<p align="center">
  <b>Catch your MacBook's real battery culprits — with near-zero overhead.</b><br/>
  <b>배터리 도둑, 딱 잡았다! Apple Silicon 맥북을 위한 초경량 전력·온도 모니터 & 다일간 앱 A/B 비교 도구</b>
</p>

<p align="center">
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases/latest"><b>Download Latest macOS .dmg</b></a>
  &nbsp;·&nbsp;
  <a href="#english">English</a>
  &nbsp;·&nbsp;
  <a href="#한국어">한국어</a>
</p>

---

<a id="english"></a>

## English

**I bat you** is a native Swift 6 macOS utility built for Apple Silicon MacBooks. Most system monitors drain the very battery they measure — **I bat you** runs on Efficiency Cores in the background at **~0.1–0.2% CPU and ~15 MB RAM**, reading live `AppleSMC` (`PSTR` / `PDTR`) and `IOKit` sensors directly.

### Screenshots

<p align="center">
  <img src="docs/1_menubar_popover_en.png" width="320" alt="Menu Bar Live Power & Temperature Popover" />
</p>

<p align="center">
  <img src="docs/2_dashboard_overview_en.png" width="820" alt="Live Power Draw & Battery Temperature Dashboard" />
</p>

<p align="center">
  <img src="docs/5_app_comparison_en.png" width="820" alt="Multi-Day App A/B Battery Drain Comparison" />
</p>

### Key Features

- **Live Menu Bar Power & Temp Popover**: Automatically switches between `Power · Temp` when on battery and `Charge · Power · Temp` when plugged in, with a 15-minute power sparkline and top active apps.
- **Unfiltered Hardware Telemetry (`W` & `°C`)**: Reads real-time system wattage and battery pack temperature directly from `AppleSMC` and `IOKit` with hover tooltips.
- **Multi-Day App A/B Comparison**: Use Browser A for 2 days and Browser B for the next 2 days — fairly compares **hourly battery drain (`% / hr`)**, period energy share, average CPU, and average RAM across multi-day sessions.
- **Clean App Energy Inspector**: Focuses on real user applications while rolling background `exec` daemons and helpers into a single clean summary row.
- **Ultra-Lightweight by Design**: Zero background SwiftUI re-renders when closed, batched SQLite WAL writes, and `~0.1–0.2%` idle CPU usage.
- **Bilingual UI**: Supports **English** and **한국어** (auto-detected from macOS language, instant toggle in `Health & Prefs → Preferences → Language`).

### Download & Install (macOS 14.0+)

1. Download **`I-bat-you-macOS.dmg`** from the **[Releases](https://github.com/mikle1134-lang/I-bat-you/releases/latest)** page.
2. Open **`I-bat-you-macOS.dmg`** and drag **`I bat you`** into **`Applications`**.
3. On first launch, if macOS shows an *"unidentified developer"* prompt:
   - **Control-click (right-click) `I bat you` in `/Applications` → click `Open`**, or run:
     ```bash
     xattr -cr "/Applications/I bat you.app" && open "/Applications/I bat you.app"
     ```

---

<a id="한국어"></a>

## 한국어

**I bat you**는 Apple Silicon 맥북을 위해 네이티브 Swift 6로 설계된 초경량 실시간 전력·온도 모니터 및 다일간 앱 A/B 배터리 비교 도구입니다. 백그라운드 대기 시 **CPU 점유율 약 `0.1~0.2%`, 메모리 약 `15 MB`** 수준으로 동작해 배터리 측정 앱 자체가 배터리를 먹는 문제를 없앴습니다.

### 미리보기

<p align="center">
  <img src="docs/1_menubar_popover.png" width="320" alt="메뉴바 실시간 전력 및 온도 팝업" />
</p>

<p align="center">
  <img src="docs/2_dashboard_overview.png" width="820" alt="실시간 소비 전력 및 배터리 온도 대시보드" />
</p>

<p align="center">
  <img src="docs/5_app_comparison.png" width="820" alt="다일간 앱 A/B 배터리 비교 화면" />
</p>

### 주요 기능

- **메뉴바 실시간 전력 · 온도 팝업**: 방전 시 `소비 전력 · 온도`, 충전 시 `충전 전력 · 소비 전력 · 온도` 자동 전환 및 최근 15분 전력 추이 그래프 제공
- **실시간 무보정 전력(`W`) & 배터리 온도(`°C`) 차트**: `AppleSMC`(`PSTR`/`PDTR`) 및 `IOKit` 하드웨어 센서를 직접 읽어 지연 없이 표시
- **다일간 앱 A/B 비교**: 며칠간 앱 A만 쓰고 다음 며칠간 앱 B만 쓰면서 **시간당 배터리 소모율(`%/시간`)**, 기간 내 비중, 평균 CPU, 평균 메모리를 공정하게 1:1 비교
- **깔끔한 앱별 배터리 비중 분석**: 실제 사용자 응용프로그램 위주로 정리하고, 자잘한 백그라운드 프로세스는 하단 합계 1줄로 묶어 직관적으로 표시
- **한국어 / 영어 즉시 전환**: 시스템 언어 자동 감지 및 `배터리 상세 & 설정 → 환경설정 → 언어`에서 `한국어` / `English` 실시간 전환 지원

### 다운로드 및 설치 방법 (일반 사용자용)

1. 오른쪽 **[Releases](https://github.com/mikle1134-lang/I-bat-you/releases/latest)** 페이지에서 최신 **`I-bat-you-macOS.dmg`** 파일을 다운로드합니다.
2. 다운로드한 **`I-bat-you-macOS.dmg`**를 더블클릭해 연 뒤, **`I bat you`** 아이콘을 옆의 **`Applications`** 폴더로 드래그해 넣습니다.
3. 처음 실행할 때 *"확인되지 않은 개발자"* 안내가 뜨면:
   - **`응용 프로그램` 폴더에서 `I bat you` 우클릭(Control+클릭) → `열기`**를 누르거나,
   - 터미널에서 아래 한 줄을 실행하면 바로 열립니다:
     ```bash
     xattr -cr "/Applications/I bat you.app" && open "/Applications/I bat you.app"
     ```

---

## Build from Source

Requires macOS 14.0+ (Apple Silicon recommended) and Swift 6.0+.

```bash
git clone https://github.com/mikle1134-lang/I-bat-you.git
cd I-bat-you
./scripts/build_app.sh
open "build/I bat you.app"
```
