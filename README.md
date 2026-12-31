# fold-cyberdeck

갤럭시 Z 폴드8에서 맥 화면을 실시간으로 보고, 키보드·트랙패드·음성으로 조작하는 사이버덱입니다.

> **English** — A phone-as-cyberdeck for macOS: the Galaxy Z Fold8 shows the Mac's real desktop (menu bar and Dock included) and drives it with an on-screen keyboard, trackpad gestures and voice dictation.
> The Mac side (`mac/`, "deckd") is pure Swift with zero dependencies: ScreenCaptureKit → VideoToolbox H.264 → UDP, and CGEvent for input. The phone side (`android/`, "FoldLab") is Kotlin + Jetpack Compose.
> Built for personal use over Tailscale; 30 fps, 6–9 ms on the same network, and fragment retransmission (NACK) that took keyframe completion from 64% to 100% on a long-haul link.

동작 확인: Galaxy Z Fold8 (Android 17) · macOS 26

![폴드 펼친 화면과 커버 화면, 맥의 deckd](docs/images/01-hero.png)
화면은 설명용 목업입니다.

## 왜 만들었나

저는 10년 넘게 아이폰을 쓰다가 갤럭시 Z 폴드8로 넘어왔습니다. 맥은 그대로라서 아이폰 시절에 당연하던 맥 연동이 사라졌고, 필요한 건 하나씩 직접 만들어 보기로 했습니다. 이 저장소는 그중 하나입니다.

계기는 폴더블 폰으로 맥을 원격 조작하는 상용 앱의 짧은 영상이었습니다. 처음엔 터미널 세션 조작기인 줄 알고 설계를 시작했는데, 영상을 고해상도로 다시 분석해 보니 데스크톱 화면 전체를 픽셀로 스트리밍하는 방식이었습니다. 그래서 설계를 뒤집고 맥 화면 스트리밍과 입력 주입을 처음부터 직접 만들었습니다. 영상에서 영감을 받았을 뿐, 그 앱의 코드나 자산은 쓰지 않았습니다.

## 실제로 이렇게 씁니다

![맥 옆에 세운 폴드8로 한글을 치자 맥의 회의 메모 창에 글자가 찍히는 모습](docs/images/scenes/1-korean-typing.jpg)
폴드를 펼쳐 맥 옆에 세워 두고 한글을 치면 → 폰에서 조합한 글자가 완성되는 대로 맥의 메모 창에 입력됩니다.

![가로로 펼친 폴드8에서 맥의 작은 표를 3배로 확대해 보는 모습](docs/images/scenes/2-pinch-zoom.jpg)
폴드를 가로로 펼쳐 두고 맥 화면의 작은 표를 두 손가락으로 벌리면 → 맥이 그 부분만 잘라 원본 픽셀로 보내 줘서 3배로 봐도 글자가 선명합니다.

![접은 폴드8 커버 화면에서 받아쓰기로 맥의 장보기 메모에 입력하는 모습](docs/images/scenes/3-cover-dictation.jpg)
폰을 접은 채 커버 화면의 마이크를 누르고 말하면 → 인식된 말이 맥의 메모에 타이핑됩니다(초록 띠는 아직 보내지 않은 말).

책상 사진은 AI로 만든 배경이고, 화면은 설명용 목업을 합성했습니다.

## 스크린샷

![세 자세 — 펼침 세로, 펼침 가로, 커버](docs/images/02-postures.png)
화면은 설명용 목업입니다.

![맥 화면이 폰까지 가는 경로와 실측 수치](docs/images/03-pipeline.png)
화면은 설명용 목업입니다.

![커버 화면의 트랙패드 제스처와 음성 받아쓰기](docs/images/04-input.png)
화면은 설명용 목업입니다.

## 기능

- **맥 본 화면 스트리밍** — 메뉴바·Dock 포함. 내장 1512×982 화면을 1748×1136 스트림, 30fps로 보냅니다. 텔레메트리 줄의 net 값은 같은 망에서 6~9ms였습니다. 이 값은 폰이 보낸 PING 이 PONG 으로 돌아오기까지의 왕복 시간(RTT)입니다. 맥 화면이 바뀐 뒤 폰 화면에 보이기까지의 지연(glass-to-glass: 캡처·인코딩·송신 대기·전송·디코드·표시를 모두 더한 값)이 아니고, 그 값은 아직 재지 않았습니다.
- **조각 재전송(NACK)** — 먼 망에서 키프레임이 통째로 깨지던 문제를 빠진 조각만 다시 받는 방식으로 고쳤습니다. 국제 구간 실측에서 키프레임 완주율이 64.3%·92.3%에서 100%·100%가 됐습니다.
- **서버측 크롭 줌** — 핀치하면 맥에서 잘라 원본 픽셀로 확대합니다. 더블탭으로 되돌립니다.
- **5행 키보드** — 두벌식 한글은 폰에서 조합해 완성 음절만 보냅니다(맥 쪽 입력기 상태에 의존하지 않음). Shift 상태 표시, 특수기호, 역T자 방향키와 Home/End.
- **세 자세 동등성** — 펼침 세로(스트림+키보드+트랙패드), 펼침 가로(전체화면+플로팅 독), 커버(10열 압축 키보드). 할 수 있는 일은 같고 비율만 다릅니다.
- **트랙패드 제스처** — 1손가락 커서·탭·더블탭, 2손가락 스크롤·핀치, 3손가락 스페이스 전환·미션 컨트롤·앱 윈도우. ⌘-클릭, ⇧-클릭, ⌥-드래그.
- **음성 받아쓰기 → 맥 타이핑** — 폰에 깔린 구글 온디바이스 인식을 먼저 쓰고(갤럭시 자체 인식 엔진은 앱에서 부를 수 없었습니다), 인식이 붙은 뒤 2초간 소리 신호가 없으면 망 인식으로 넘어갑니다.
- **맥 여러 대·보조 모니터 전환** — 서버 태그로 맥을, 디스플레이 태그로 화면을 고릅니다.
- **상주와 권한 유지** — launchd로 상주하고, 자체 서명 인증서로 서명해 재빌드해도 macOS 권한(TCC)이 유지됩니다.
- **끊기면 캡처 정지** — 폰이 BYE를 보내거나 10초간 패킷이 없으면 화면 캡처를 멈춥니다.
- **맥 소리 받기** — 소리를 맥에서 낼지, 폰으로 받을지, 둘 다일지 고릅니다. 맥은 ScreenCaptureKit 오디오를 Opus(48kHz 스테레오, 20ms)로 보내고, 폰은 적응형 지터 버퍼로 재생합니다. **이 기기로**를 고르면 맥 스피커를 잠시 음소거하고 끝나면 원래 값으로 되돌립니다.
- **맥 배열 블루투스 키보드** — 폰에 붙인 물리 키보드의 키를 키코드로 보내 한글·일본어 조합을 맥 입력기에 맡깁니다. ^Space로 맥 입력 소스를 바꾸고, ⌘⌥^⇧는 쥔 동안만 눌린 상태로 둡니다. 폰 전체에서 맥 습관 단축키를 쓰는 접근성 서비스 「맥 단축키」도 들어 있습니다.
- **디코드 지연 단축** — SPS에 "재정렬 없음"을 써 넣어 폰 디코더가 프레임을 쌓아 두지 않게 했습니다. 디코드에서 화면까지 340ms가 40ms가 됐습니다.
- **입력 재전송** — 키·클릭에 순서 번호를 붙여 확인(ACK)이 올 때까지 다시 보내는 길(INPUT_R)을 deckd 에 넣었습니다. 서버는 순서대로 한 번씩만 넣습니다. 폴드8 앱은 아직 예전 INPUT 을 씁니다.
- **뷰어 확장** — HELLO 로 청한 클라이언트에게만 커서 분리 전송, HEVC, 비트레이트 자동 조절, 클라이언트별 폭 상한을 켭니다. 청하지 않은 클라이언트(폴드8)는 H.264 그대로입니다. 송신이 밀리면 인코딩 전에 프레임을 건너뜁니다.
- **입력 대상에 따른 한글 조합** — 키를 받는 앱이 터미널이면 deckd 가 조합하고, 아니면 맥 입력기에 맡깁니다.
- **플로팅 독 숨기기** — 독을 밀어서 숨기고 다시 꺼냅니다. 손잡이 줄에 방금 친 글자를 보여 줍니다.
- **iPhone·iPad 판** — `ios/` 에 SwiftUI 판이 있습니다. 같은 deckd 에 붙고 프로토콜 파일은 deckd 것을 그대로 복사해 씁니다. 실기기 설치는 아직 확인하지 않았습니다.

## 구조

```mermaid
flowchart LR
  subgraph Mac["맥 · mac/ (deckd, Swift)"]
    SCK[ScreenCaptureKit] --> VT[VideoToolbox H.264]
    VT --> FR[UDP 조각화 + 토큰 태그]
    INJ[CGEvent 주입]
  end
  subgraph Phone["폴드8 · android/ (FoldLab, Kotlin)"]
    DEC[MediaCodec 디코드] --> UI[스트림 화면]
    KB[키보드 · 트랙패드 · 음성] --> TX[입력 패킷]
  end
  FR -- "영상 (UDP, Tailscale)" --> DEC
  DEC -. "NACK · 키프레임 요청" .-> FR
  TX -- "입력 (UDP)" --> INJ
```

- 모든 패킷에 `SHA-256(토큰)` 앞 8바이트를 태그로 붙이고, 태그가 맞지 않는 패킷은 버립니다.
- deckd는 기본으로 Tailscale 주소에만 바인딩합니다. 자세한 내용은 아래 [보안 모델](#보안-모델) 절에 있습니다.
- 폰과 맥의 프로토콜이 바이트 단위로 같은지는 `mac/run.sh golden`으로 대조합니다.

| 폴더 | 내용 |
|---|---|
| `android/` | 폰 앱 FoldLab. Kotlin + Jetpack Compose, 계측 테스트 포함. 자세한 설계·함정은 [`android/README.md`](android/README.md) |
| `mac/` | 맥 서버 deckd. 순수 Swift, 외부 의존성 없음. 판단 로직 단위 테스트는 `swift test`. 권한·서명·네트워크 함정은 [`mac/README.md`](mac/README.md) |
| `ios/` | iPhone·iPad 앱(SwiftUI, xcodegen). 빌드·서버 목록 설정은 [`ios/README.md`](ios/README.md) |
| `docs/` | 목업 HTML(`mockups/`)과 렌더한 PNG(`images/`) |
| `config.example.properties` | 폰 앱 설정 예시 |
| `NOTICE.md` | 구조를 참고한 오픈소스(Unison, MIT)와 라이선스 원문 |

## 보안 모델

개인이 자기 tailnet 안에서 쓰는 것을 전제로 만들었습니다. 이 전제 밖에서는 안전하지 않습니다.

- **전송은 UDP 평문입니다.** 영상·소리·입력 패킷을 deckd 가 따로 암호화하지 않습니다. 암호화와 기기 인증은 Tailscale(WireGuard)이 맡습니다.
- **토큰 태그는 암호 인증이 아닙니다.** 모든 패킷에 `SHA-256(토큰)` 앞 8바이트를 붙이고, 태그가 다른 패킷은 버립니다. 태그는 토큰마다 고정이라 패킷을 엿볼 수 있는 쪽은 태그를 그대로 붙여 입력을 보낼 수 있습니다. 그래서 평문 패킷이 남에게 보이지 않는 망(tailnet)에서만 씁니다.
- **tailnet 안의 기기는 믿습니다.** 같은 tailnet 에 있고 토큰을 아는 기기는 맥 화면을 보고 키보드·마우스를 조작할 수 있습니다. deckd 는 화면 기록과 손쉬운 사용 권한을 갖고 있으므로 이 조작 범위는 맥 전체입니다. tailnet 을 다른 사람과 나눠 쓴다면 Tailscale ACL 로 UDP 8790 에 닿을 수 있는 기기를 줄이세요.
- **바인딩.** `--bind` 를 주지 않으면 deckd 는 Tailscale 주소를 찾아 그 주소에서만 받습니다. Tailscale 주소로 보는 것은 utun 인터페이스에 붙은 100.64.0.0/10 주소뿐입니다. 휴대폰 핫스팟처럼 en0 에 같은 대역 주소가 붙는 경우는 Tailscale 로 보지 않습니다. 찾지 못하면 127.0.0.1 로 엽니다(이 맥 밖에서는 접속할 수 없습니다). 모든 인터페이스(`0.0.0.0`)는 `--bind 0.0.0.0` 을 직접 준 경우에만 열고, 그때는 기동 로그에 경고를 찍습니다. `run.sh` 는 Tailscale 주소를 못 찾으면 띄우지 않고 멈춥니다.
- **시험 모드는 이 맥 안에서만 열립니다.** 환경변수 `DECKD_TEST_MODE=1` 로 띄우면 127.0.0.1 에만 열고, 127.x 가 아닌 `--bind` 는 거절하고 종료합니다(아래 [시험](#시험) 절).
- **세션 주인은 한 기기입니다.** 마지막으로 HELLO 를 보낸 기기만 영상을 받고 입력을 보낼 수 있습니다. 다른 기기는 PING 에 PONG 만 받습니다.
- **토큰 파일** `~/.config/deckd/token` 은 처음 실행할 때 만들고 권한을 600 으로 둡니다.

보안 문제는 GitHub 저장소의 Security 탭 → Report a vulnerability(비공개 제보)로 알려 주세요.

## 준비물

- macOS 14 이상(확인은 macOS 26), Swift 5.10 이상 툴체인
- Android SDK, JDK 21, 무선 디버깅이 켜진 안드로이드 폰(확인은 Galaxy Z Fold8)
- 폰과 맥이 같은 [Tailscale](https://tailscale.com) 망에 있을 것. 폰은 상시 VPN으로 켜 두는 편이 좋습니다.
- 음성 받아쓰기의 온디바이스 인식은 구글 음성 인식 서비스에 의존합니다(갤럭시 기준).

## 설치와 설정

### 1. 맥 (deckd)

```bash
cd mac
./run.sh sign-setup   # 맥마다 한 번. 자체 서명 인증서를 만들어 전용 키체인에 넣는다(선택이지만 권장)
./run.sh build        # 릴리스 빌드 + 서명
./run.sh install      # launchd 에 등록 → 로그인할 때 뜬다
./run.sh token        # 폰에 넣을 토큰 출력 (~/.config/deckd/token, 첫 실행 때 생성)
```

그다음 시스템 설정 → 개인정보 보호 및 보안에서 `~/.local/bin/deckd`에 **화면 기록**과 **손쉬운 사용** 두 권한을 주고 `./run.sh restart` 합니다. 권한이 실제로 붙었는지는 `./run.sh tcc`로 확인합니다. 권한이 없으면 에러 없이 조용히 실패하니 이 단계는 꼭 확인하세요.

### 2. 폰 (FoldLab)

```bash
cp config.example.properties android/local.properties
# android/local.properties 에서 sdk.dir 와 deck.servers 를 채운다
#   deck.servers=노트북@<맥의 Tailscale 주소 또는 이름>:8790

cd android
./dev.sh pair <IP:페어링포트> <6자리코드>   # 처음 한 번 (무선 디버깅)
./dev.sh connect <IP:포트>
./dev.sh run                                 # 빌드 → 설치 → 실행
```

앱이 뜨면 「토큰 설정」에 1단계에서 본 토큰을 넣습니다. 서버 목록은 소스에 박혀 있지 않고 빌드할 때 `BuildConfig.DECK_SERVERS`로 들어갑니다. `local.properties` 대신 환경변수 `DECK_SERVERS`나 `-Pdeck.servers=...`로 줘도 됩니다. JDK 경로가 다르면 `JAVA_HOME`, SDK 경로가 다르면 `ANDROID_HOME`을 먼저 설정하세요.

### 3. iPhone·iPad (선택)

```bash
cd ios
xcodegen generate
# 실기기에 설치하려면 서명 팀 ID 와 접속할 맥 목록을 Local.xcconfig 에 적는다(아래)
xcodebuild -project FoldLab.xcodeproj -scheme FoldLab -destination 'generic/platform=iOS' -allowProvisioningUpdates build
```

팀 ID 는 레포에 넣지 않습니다. `ios/Local.xcconfig`(gitignore 에 들어 있음)를 만들어 아래처럼 적습니다.

```
DEVELOPMENT_TEAM = XXXXXXXXXX
DECK_SERVERS = 노트북@<맥의 Tailscale 주소 또는 이름>:8790
```

`project.yml` 이 `ios/Config.xcconfig` 를 빌드 설정 파일로 쓰고, `Config.xcconfig` 는 `#include? "Local.xcconfig"` 로 이 파일을 읽습니다. 물음표가 붙은 include 라 파일이 없어도 빌드는 그대로 됩니다(시뮬레이터 빌드는 되고 실기기 서명만 안 됩니다). 자세한 내용은 `ios/README.md` 에 있습니다.

## 시험

폰이나 화면 권한 없이 맥 한 대에서 deckd 를 끝단까지 시험할 수 있습니다.

```bash
cd mac
swift test        # 송신 대기열·바인딩 주소 판단 로직 단위 시험
./run.sh e2e      # 시험 모드 deckd + 가짜 UDP 클라이언트 (약 15초)
```

`./run.sh e2e` 는 `mac/scripts/e2e.sh` 를 부릅니다. deckd 를 환경변수 `DECKD_TEST_MODE=1` 로 127.0.0.1 의 빈 포트에 띄우고, `mac/scripts/fake_client.py`(파이썬 표준 라이브러리만 씀)가 폰 대신 붙어 아래를 확인합니다.

- 바인딩: 127.0.0.1 에서만 받고, 시험 모드에서 `--bind 0.0.0.0` 은 거절합니다.
- 송신 대기열: 장면 전환처럼 큰 프레임이 몰려 대기열이 300ms 를 넘으면 영상을 버리고, 자리가 나면 서버가 키프레임을 한 번 다시 요청한 뒤 델타를 이어 보냅니다. 버린 프레임은 번호를 받지 않아 frameId 가 비지 않습니다.
- BYE 정리: 입력과 소리 모드 1 을 보낸 뒤 BYE 하면 영상·소리가 멈추고 음소거가 되돌려지며, 다시 HELLO 하면 새 세션이 열립니다.

시험 모드의 deckd 는 화면을 캡처하지 않고 합성 프레임을 보냅니다. 맥 출력 장치를 음소거하지 않고(가짜 음소거), 받은 입력은 풀어서 로그만 남기며 주입하지 않습니다. 손쉬운 사용 권한 창도 띄우지 않습니다. HOME 을 임시 폴더로 바꿔 띄우므로 `~/.config/deckd` 에도 아무것도 쓰지 않습니다. 자세한 내용은 `mac/README.md` 의 **시험 모드와 e2e** 절에 있습니다.

## 알려진 한계

- **개인용으로 만들었습니다.** 인증은 공유 토큰 하나이고 영상은 암호화하지 않습니다. Tailscale 같은 사설망 안에서만 쓰는 걸 전제로 합니다.
- 망 인식으로 넘어간 동안 마이크 틈(약 182ms) 때문에 단어가 빠질 때가 있습니다. 망 엔진은 한 마디마다 세션을 닫고 다시 여는데, 그 사이 마이크가 닫힌 시간을 로그(`MIC_END_OF_DATA` → `first mic audio buffer`)로 잰 값입니다(2026-09-23). `android/README.md` 의 282ms 는 조건이 다른 측정입니다(그 문서의 표 아래 설명).
- 온디바이스 인식이 가끔 먹통이 됩니다(인식 엔진이 안 붙는 상태). 원인이 된 조작은 아직 못 찾았고, 앱은 2초 감지 후 망 인식으로 넘깁니다.
- 멀티터치·더블탭은 계측 테스트로 검증했고, 손으로 하는 테스트는 한 번 더 남았습니다.
- 「폰이 끊기면 캡처 정지」는 코드와 로그로만 확인했고 실제 폰으로 끊는 흐름은 아직 확인하지 못했습니다.
- 커버 화면 세로 비율과 방향키 위 두 칸의 용도는 아직 다듬는 중입니다.
- 폴드8 이외의 폰, macOS 26 이외 버전에서는 확인하지 않았습니다.

## 만든 과정

Claude Code와 함께 며칠 동안 만들었습니다. 첫 동작 커밋부터 자체 서명까지 이틀 남짓 걸렸고, 계측 테스트는 0개에서 93개가 됐습니다. 기억에 남는 삽질은 이렇습니다.

1. **조용히 실패하는 UDP.** 영상은 오는데 입력만 하나도 안 가는 증상이 세 번 연달아 났습니다. UI 스레드에서 보낸 UDP가 `NetworkOnMainThreadException`으로 죽었는데 이 예외는 메시지가 null이라 로그엔 `send: null`만 남았습니다. 그다음엔 콜백 람다가 같은 이름의 멤버 함수로 해석돼 한 번도 호출되지 않았습니다. 교훈은 예외 로그에 늘 클래스 이름을 같이 찍고, 폰 탭 → UDP → 맥 창에 `hiA한글 `이 그대로 찍히는지 끝단에서 확인하는 것이었습니다.
2. **탭이 우클릭이 된다.** 주입한 모디파이어 플래그가 맥에 남아 이후 클릭이 전부 우클릭으로 바뀌었습니다. 보낸 쪽 로그만 봐서는 안 보였고, 듣기 전용 이벤트 탭으로 맥에 실제로 무엇이 도착했는지 보고 나서야 찾았습니다.
3. **AI가 제 화면을 건드린 사고.** 개발 중 자동 해상도 조정 옵션이 연결돼 있던 외장 모니터의 해상도를 실제로 바꿔 버렸고, 테스트로 주입한 ESC 키가 제가 쓰던 터미널의 작업을 끊었습니다. 그 뒤로 해상도 변경에는 안전장치를 세 겹 두었고, 쓰고 있는 맥에는 입력을 주입해 테스트하지 않는다는 규칙을 세웠습니다.
4. **캡처를 안 멈추면 넷플릭스가 까매진다.** 폰이 끊겨도 deckd가 화면 캡처를 계속 켜 두고 있어서 다른 앱의 보호 콘텐츠가 검게 나왔습니다. 끊김을 감지하면 캡처를 멈추도록 고쳤습니다.

<!-- VIDEO:START -->
### 홍보 영상

[![홍보 영상 미리보기 — 누르면 전체 영상(가로 16:9, 70초)이 재생됩니다](docs/images/video-preview.webp)](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-cyberdeck/fold-cyberdeck_16x9.mp4)

▶ [가로 16:9 · 70초](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-cyberdeck/fold-cyberdeck_16x9.mp4) · ▶ [세로 9:16 · 65초](https://pub-81d14e6ebfb841109968e9c0ee057d1b.r2.dev/android-mac-lab/videos/fold-cyberdeck/fold-cyberdeck_9x16.mp4) — 영상 속 화면은 설명용 목업이고, 책상 사진은 AI로 만든 배경입니다.
<!-- VIDEO:END -->

## 관련 프로젝트

폴드8과 맥을 잇는 다른 도구들은 허브 저장소에 모아 두었습니다: https://github.com/joonlab/android-mac-lab

## 라이선스

MIT — [LICENSE](LICENSE)
