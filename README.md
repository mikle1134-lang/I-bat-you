<img width="150" height="150" alt="AppIconPreview" src="https://github.com/user-attachments/assets/663d9efe-20f6-46c5-8137-fc30089adc5a" />
<img width="1024" height="1024" alt="AppIcon" src="https://github.com/user-attachments/assets/2d7ec043-11d1-49c3-935f-0af5e79d1e30" />


# I bat you

**배터리 도둑, 딱 잡았다!**  
Apple Silicon 맥북을 위한 초경량 실시간 전력·온도 모니터 & 다일간 앱 A/B 배터리 비교 도구

---

## 주요 기능

- **메뉴바 실시간 전력 · 온도 팝업**: 방전 시 `소비 전력 · 온도`, 충전 시 `충전 전력 · 소비 전력 · 온도` 자동 전환 및 최근 전력 추이 그래프
- **실시간 무보정 전력(W) & 배터리 온도(°C) 차트**: `AppleSMC` 및 `IOKit` 하드웨어 센서를 직접 읽어 지연 없이 표시
- **앱별 배터리 소모 비중 분석**: 사용자 응용프로그램 위주로 실제 배터리 감소율(`%`), CPU, 물리 메모리를 직관적으로 정리
- **다일간 앱 A/B 비교**: 며칠간 앱 A만 쓰고 다음 며칠간 앱 B만 쓰면서 시간당 배터리 소모율(`%/시간`), CPU, 메모리를 공정하게 1:1 비교
- **초저전력 설계**: 백그라운드 대기 시 **CPU 점유율 약 `0.1~0.2%`, 메모리 약 `15 MB`** 수준으로 동작

---

## 다운로드 및 설치 방법

1. 이 페이지 오른쪽의 **[Releases](../../releases)** 에서 최신 **`I-bat-you-macOS.dmg`** 파일을 다운로드합니다.
2. 다운로드한 **`I-bat-you-macOS.dmg`**를 더블클릭해 연 뒤, **`I bat you`** 아이콘을 옆의 **`Applications`** 폴더로 드래그해 넣습니다.
3. 처음 실행할 때 *"확인되지 않은 개발자"* 안내가 뜨면:
   - `응용 프로그램` 폴더에서 **`I bat you` 우클릭(Control+클릭) → `열기`**를 누르거나,
   - 터미널에서 아래 한 줄을 실행하면 바로 열립니다:
     ```bash
     xattr -cr "/Applications/I bat you.app" && open "/Applications/I bat you.app"
     ```
