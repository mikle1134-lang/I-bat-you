<p align="center">
  <img src="docs/icon.png" width="128" alt="I bat you app icon" />
</p>

<h1 align="center">I bat you</h1>

<p align="center">
  <b>An ultra-lightweight macOS battery and power monitor that shows which apps drain your battery — about 0.07% CPU when only the menu bar is open.</b><br/>
  <b>어떤 앱이 맥북 배터리를 쓰는지 알려 주는 초경량 전력 모니터. 메뉴바만 켜 둔 대기 상태에서 CPU 약 0.07%.</b>
</p>

<p align="center">
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases/latest"><img src="https://img.shields.io/github/v/release/mikle1134-lang/I-bat-you?label=release" alt="Latest release" /></a>
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases/latest"><img src="https://img.shields.io/badge/macOS-14%2B-000000" alt="macOS 14+" /></a>
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases/latest"><img src="https://img.shields.io/badge/Apple%20Silicon-arm64-0A7AFF" alt="Apple Silicon" /></a>
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases"><img src="https://img.shields.io/github/downloads/mikle1134-lang/I-bat-you/total" alt="Downloads" /></a>
</p>

<p align="center">
  <img src="docs/hero_dashboard_popover_en.png" width="920" alt="I bat you dashboard and menu bar popover" />
</p>

<p align="center">
  <a href="https://github.com/mikle1134-lang/I-bat-you/releases/latest"><b>Download the latest .dmg</b></a>
  &nbsp;·&nbsp;
  <a href="#english">English</a>
  &nbsp;·&nbsp;
  <a href="#한국어">한국어</a>
</p>

---

<a id="english"></a>

## English

**I bat you** is a native Swift 6 menu bar app for Apple Silicon MacBooks. It reads live system watts and battery temperature from the hardware, then shows which apps are responsible — without becoming one of them.

<p align="center">
  <img src="docs/dashboard_tour_en.gif" width="740" alt="Tour of the Overview, App Energy, and A/B Compare screens" />
</p>

### Features

- **Live menu bar popover** — A fixed three-card header always shows system power (W), battery temperature (°C), and battery percentage. The percentage is green normally and while charging, and turns red only at 20% or below while discharging. While charging, the top of the right card shows the charging power more clearly (for example, `⚡ +56W` in English and `⚡ 충전 +56W` in Korean), with the remaining percentage below. Below that, a 15-minute power graph uses 30-second averages and a fixed Y axis (`0W · 15W · 30W`, or `60W` when power is above 28W), followed by the top 3 energy apps. Plug or unplug the charger and the charging state updates in a fraction of a second. The popover resizes as charts and lists load, and when the charger is plugged in or unplugged while it is open, so the top and bottom are not clipped.
- **Dashboard** — Power and temperature charts with ranges from 15 minutes to 7 days, or a custom range.
- **App energy inspector** — Every app and system process gets its own row, with a plain-language English or Korean description (about 150 macOS processes). Newly installed apps are auto-categorized (Browser, Built-in apps, Chat, Developer tools, System, and others); right-click a row to change the category. Helper processes are grouped as “<App>'s helper process.” Battery drop is shown as a percentage-point change (`Battery Drain -1.4%p`), with a short explanation in the tooltip.
- **High-brightness notice** — While on battery, a banner appears at the top of the App Energy tab and the menu bar popover when built-in screen brightness is 75% or higher. It is labeled `Brightness N% · High energy use` so it is not mistaken for battery percentage.
- **Multi-day A/B comparison** — Use app A for a few days and app B for the next few, then compare hourly battery drain (`%/hr`), period energy share, average CPU, and average memory. While a measurement is running, the popover shows a banner with elapsed time, app name, and current power. When measuring app B, remaining time (versus app A's actual duration) appears in the popover and the dashboard, and macOS notifications fire 5 minutes before B finishes and when it completes. A running measurement can be paused and resumed with one click, using the “⏸ Pause / ▶ Resume” capsule button in the popover banner or in the Dashboard comparison view. While paused, a notice says the period is excluded, and that time is left out of active time, average power, battery drain, time remaining, and the graph.
- **Hardware telemetry** — Reads unaveraged system wattage from `AppleSMC` (`PSTR` / `PDTR`) and battery data from IOKit.
- **English and 한국어** — Follows the macOS language, or switch instantly in `Health & Prefs → Preferences → Language`.
- **Menu bar, Dock, and login** — The menu bar can show Watts + %, Watts + Temp, % only, or the icon only. Optional Hide Dock icon and Launch at Login.

<p align="center">
  <img src="docs/3_app_inspector_en.png" width="920" alt="App Energy: per-process rows with categories, descriptions, and a high-brightness notice" />
</p>

<p align="center">
  <img src="docs/1_menubar_popover_en.png" width="280" alt="Menu bar popover in light mode" />
  &nbsp;
  <img src="docs/1_menubar_popover_en_dark.png" width="280" alt="Menu bar popover in dark mode" />
</p>

<p align="center">
  <img src="docs/hero_light_dark_en.png" width="920" alt="Dashboard overview in light and dark mode" />
</p>

<p align="center">
  <img src="docs/5_app_comparison_en.png" width="920" alt="Multi-day app A/B battery comparison" />
</p>

<p align="center">
  <img src="docs/10_settings_en.png" width="820" alt="Battery health and preferences, including language, Hide Dock icon, and Launch at Login" />
</p>

### Why it's light

Measured on Apple Silicon with v1.3.6, on battery, menu bar only (popover and dashboard closed):

| | |
| --- | ---: |
| Idle CPU | ~0.07% |
| Memory (initial background) | ~18 MB |
| Wakeups | ~0.5 / s |
| Child processes | none |
| Background benchmark | ~0.07% CPU |

Background work uses `.background` QoS (Efficiency Cores on Apple Silicon). When the popover and dashboard are closed, those views are not kept in memory. Sampling slows when the display is off or Low Power Mode is on. Telemetry is flushed to a local SQLite database in batches.

### Privacy

All samples stay on your Mac in `~/Library/Application Support/IBatYou/`. The app does not make network requests.

### Install (macOS 14.0+, Apple Silicon)

1. Download **`I-bat-you-macOS.dmg`** from the **[latest release](https://github.com/mikle1134-lang/I-bat-you/releases/latest)**.
2. Open the disk image and drag **I bat you** into **Applications**.
3. The release is ad-hoc signed (not Developer ID / notarized). If macOS says the developer cannot be verified, **Control-click (right-click) `I bat you` in Applications and choose Open**.

    Or, in Terminal:

    ```bash
    xattr -cr "/Applications/I bat you.app" && open "/Applications/I bat you.app"
    ```

### Easter egg 🥚

I bat you has had a hidden easter egg since v1.1.0: a colorful mascot that takes the place of the battery symbol in the menu bar.

1. Open the dashboard and go to the **Health & Prefs** tab.
2. At the bottom of the page, tap the app icon next to “I bat you  v…” 5 times. Each tap must come within 2 seconds of the previous one.

A toast says “🎀 You found me! I can ride in your menu bar now”, and the mascot appears in the menu bar. The battery it holds fills up to your current charge level. The fill is green at 50% or above or while charging (with a lightning bolt), orange from 21% to 49%, and red at 20% or below. If the menu bar is set to show text such as watts or %, that text stays next to the mascot.

Once it is unlocked, a **Mascot** row appears in Health & Prefs with a **Show in menu bar instead of battery** switch, so you can turn the mascot off and on. The unlock is saved, so it stays after you quit and reopen the app.

<p align="center">
  <img src="docs/easter-egg-menubar.png" width="666" alt="Easter-egg mascot in a light menu bar at four battery states: 85% (green), 35% (orange), 15% (red), and charging (green with a lightning bolt)" />
</p>

---

<a id="한국어"></a>

## 한국어

**I bat you**는 Apple Silicon 맥북을 위한 네이티브 Swift 6 메뉴바 앱입니다. 하드웨어에서 실시간 소비 전력과 배터리 온도를 읽고, 어떤 앱이 배터리를 쓰는지 보여 줍니다. 모니터 앱 자체가 배터리를 거의 먹지 않도록 만들었습니다.

### 주요 기능

- **메뉴바 팝오버** — 상단을 소비 전력(`W`)·배터리 온도(`°C`)·배터리 잔량(%) 3칸 카드로 고정해서, 어떤 상태에서도 레이아웃이 흔들리지 않습니다. 잔량 색은 평소와 충전 중에는 초록색이고, 방전 중에 20% 이하일 때만 빨간색입니다. 충전 중에는 오른쪽 카드 상단에 `⚡ 충전 +56W`처럼 충전 전력을 더 크고 선명하게 보여 주고, 그 아래에 잔량(%)이 나옵니다. 그 아래 최근 15분 전력 그래프는 30초 평균과 고정 Y축(`0W · 15W · 30W`, 28W를 넘으면 `60W`)을 쓰고, 배터리를 많이 쓰는 앱은 상위 3개만 보여 줍니다. 충전기를 연결하거나 분리하면 충전 상태가 1초 안에 바뀝니다. 차트와 목록이 채워질 때, 그리고 팝오버를 열어 둔 상태에서 충전기를 연결하거나 분리할 때 창 크기가 다시 맞춰져서 위아래가 잘리지 않습니다.
- **대시보드** — 15분부터 7일까지, 또는 직접 고른 구간의 전력·온도 차트.
- **앱별 전력 분석** — 모든 앱과 시스템 프로세스가 각자 한 줄로 나오고, 쉬운 한국어/영어 설명(약 150개 macOS 프로세스)이 붙습니다. 새로 설치한 앱도 자동으로 분류되며(브라우저, 기본 앱, 채팅, 개발 도구, 시스템 등), 우클릭으로 카테고리를 바꿀 수 있습니다. 앱 보조 프로세스는 “<앱>의 보조 프로세스”로 묶입니다. 배터리 감소는 퍼센트포인트(`배터리 잔량 감소 -1.4%p`)로 표시되고, 툴팁에 짧은 설명이 있습니다.
- **화면 밝기 알림** — 배터리 사용 중 내장 화면 밝기가 75% 이상이면 앱 에너지 탭과 메뉴바 팝오버 상단에 알림이 표시됩니다. 문구는 `화면 밝기 N% · 에너지 소모 높음`이라 배터리 잔량과 헷갈리지 않습니다.
- **다일간 앱 A/B 비교** — 며칠은 앱 A, 다음 며칠은 앱 B를 쓰면서 시간당 배터리 소모(`%/시간`), 기간 내 전력 비중, 평균 CPU, 평균 메모리를 비교합니다. 측정 중에는 팝오버 그래프 아래에 실제 실행 시간·앱 이름·현재 전력이 표시됩니다. B를 측정할 때는 A의 실제 측정 시간 대비 남은 시간이 팝오버와 대시보드에 나오고, 완료 5분 전과 완료 시 macOS 알림이 갑니다. 진행 중인 측정은 메뉴바 팝오버 배너의 `⏸ 일시중지 / ▶ 재개` 캡슐 버튼이나 대시보드 앱 비교 화면에서 한 번에 일시중지하고 재개할 수 있습니다. 일시중지 중에는 측정 제외 안내가 표시되고, 그 구간은 활성 시간·평균 전력·배터리 소모·남은 시간·그래프 집계에서 제외됩니다.
- **하드웨어 센서** — `AppleSMC`(`PSTR` / `PDTR`)에서 보정하지 않은 시스템 전력과, IOKit에서 배터리 정보를 직접 읽습니다.
- **한국어 / English** — 시스템 언어를 따르거나, `배터리 상세 & 설정 → 환경설정 → 언어`에서 바로 바꿀 수 있습니다.
- **메뉴바, Dock, 로그인** — 메뉴바 표시는 전력+잔량, 전력+온도, 잔량만, 아이콘만 중 선택할 수 있습니다. Dock 아이콘 숨기기와 로그인 시 시작도 지원합니다.

<p align="center">
  <img src="docs/3_app_inspector.png" width="920" alt="앱 에너지 추적: 프로세스별 행, 분류·설명, 화면 밝기 알림" />
</p>

<p align="center">
  <img src="docs/1_menubar_popover.png" width="280" alt="라이트 모드 메뉴바 팝오버" />
  &nbsp;
  <img src="docs/1_menubar_popover_dark.png" width="280" alt="다크 모드 메뉴바 팝오버" />
</p>

<p align="center">
  <img src="docs/2_dashboard_overview.png" width="920" alt="대시보드 개요 (라이트 모드)" />
</p>

<p align="center">
  <img src="docs/5_app_comparison.png" width="920" alt="다일간 앱 A/B 배터리 비교" />
</p>

<p align="center">
  <img src="docs/10_settings.png" width="820" alt="배터리 상세와 환경설정 (언어, Dock 아이콘 숨기기, 로그인 시 시작)" />
</p>

### 왜 가벼운가

Apple Silicon, v1.3.6, 배터리 사용, 메뉴바만 켜 둔 상태(팝오버·대시보드 닫힘)에서 측정했습니다.

| | |
| --- | ---: |
| 대기 CPU | 약 0.07% |
| 메모리 (초기 백그라운드) | 약 18 MB |
| 웨이크업 | 초당 약 0.5회 |
| 자식 프로세스 | 없음 |
| 백그라운드 벤치마크 | CPU 약 0.07% |

백그라운드 작업은 `.background` QoS(Apple Silicon에서는 효율 코어)로 돌아갑니다. 팝오버와 대시보드를 닫으면 해당 화면은 메모리에서 해제됩니다. 화면이 꺼지거나 저전력 모드일 때는 측정 주기가 느려집니다. 기록은 로컬 SQLite에 모아서 저장합니다.

### 개인정보

모든 측정값은 맥 안의 `~/Library/Application Support/IBatYou/`에만 저장됩니다. 이 앱은 네트워크 요청을 하지 않습니다.

### 설치 (macOS 14.0 이상, Apple Silicon)

1. **[최신 릴리스](https://github.com/mikle1134-lang/I-bat-you/releases/latest)**에서 **`I-bat-you-macOS.dmg`**를 받습니다.
2. 디스크 이미지를 연 뒤 **I bat you**를 **응용 프로그램** 폴더로 드래그합니다.
3. 이 릴리스는 임시 서명(Ad-hoc)이라 Developer ID / 공증이 없습니다. *"확인되지 않은 개발자"*가 뜨면 **응용 프로그램에서 `I bat you`를 우클릭(Control+클릭)한 다음 `열기`**를 누르세요.

    또는 터미널에서:

    ```bash
    xattr -cr "/Applications/I bat you.app" && open "/Applications/I bat you.app"
    ```

### 이스터에그 🥚

I bat you에는 v1.1.0부터 숨겨진 이스터에그가 있습니다. 메뉴바의 배터리 심볼 자리에 컬러 마스코트가 나타납니다.

1. 대시보드를 열고 **배터리 상세 & 설정** 탭으로 갑니다.
2. 페이지 맨 아래 “I bat you  v…” 옆의 앱 아이콘을 5번 누릅니다. 누를 때마다 바로 전 탭에서 2초 안에 눌러야 합니다.

“🎀 앗, 들켰다! 이제 메뉴바에 나를 데려갈 수 있어요”라는 안내가 잠깐 뜨고, 메뉴바에 마스코트가 나타납니다. 마스코트가 든 배터리는 현재 잔량만큼 차오릅니다. 50% 이상이거나 충전 중이면 초록색(충전 중에는 번개 표시), 21~49%는 주황색, 20% 이하는 빨간색입니다. 메뉴바 표시를 전력이나 % 같은 텍스트로 두었다면, 그 텍스트는 마스코트 옆에 그대로 나옵니다.

한 번 열리면 배터리 상세 & 설정에 **마스코트** 항목과 **배터리 대신 메뉴바에 표시** 스위치가 생겨서 마스코트를 끄고 켤 수 있습니다. 열린 상태는 저장되므로 앱을 종료했다가 다시 켜도 유지됩니다.

<p align="center">
  <img src="docs/easter-egg-menubar.png" width="666" alt="라이트 메뉴바의 이스터에그 마스코트, 배터리 상태 4가지: 85%(초록), 35%(주황), 15%(빨강), 충전 중(번개 표시가 있는 초록)" />
</p>

---

## Build from source / 소스에서 빌드

Requires macOS 14.0+ (Apple Silicon) and Swift 6.0+.  
macOS 14.0 이상(Apple Silicon)과 Swift 6.0+가 필요합니다.

```bash
git clone https://github.com/mikle1134-lang/I-bat-you.git
cd I-bat-you
./scripts/build_app.sh
open "build/I bat you.app"
```
