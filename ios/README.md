# FoldLab 사이버덱 — iOS 판 (SwiftUI)

안드로이드 FoldLab(`kr.joonlab.foldlab`, `../README.md` 가 정본)을 iPhone·iPad 로 옮긴 앱.
맥 쪽 짝은 그대로 이 레포의 `mac/`(deckd) 다(화면 = ScreenCaptureKit → H.264 → UDP 8790, 입력 = UDP → CGEvent).

- 번들 `kr.joonlab.foldlab` · 팀 ID 는 레포에 넣지 않음(아래 "서명 팀 ID") · iOS 17+ · `TARGETED_DEVICE_FAMILY "1,2"` · iPad 4방향 · `UIRequiresFullScreen` 없음(Split View 됨)
- 외부 패키지 없음(Foundation·Darwin 소켓·VideoToolbox·AVFoundation·Speech·GameController·CryptoKit)
- 2026-11-08 작성. 시뮬레이터(iPad Air 13 · iPhone 17, iOS 26.5)에서 **홈맥 deckd 스트림 수신·표시 확인**, `generic/platform=iOS` 서명 빌드 통과. 실기기 설치는 아직 안 했다.

## 빌드

```bash
cd ios && xcodegen generate      # 레포 루트에서
# 시뮬레이터 (접속할 맥 목록은 DECK_SERVERS 로 준다. 아래 "서버" 절)
xcodebuild -project FoldLab.xcodeproj -scheme FoldLab -destination 'generic/platform=iOS Simulator' -derivedDataPath build DECK_SERVERS='노트북@my-laptop.example:8790' build
# 단위 테스트 50개(프로토콜 골든·한글·제스처·키 표·디코더 레이어·받아쓰기 폴백·좁은 칩 순서·소리 11개)
xcodebuild -project FoldLab.xcodeproj -scheme FoldLab -destination 'id=<시뮬레이터 UDID>' -derivedDataPath build test
# 프로토콜 대조(deckd 바이너리의 골든과)
./golden.sh
# 실기기용 서명 빌드(팀 ID·서버 목록은 Local.xcconfig 에서 읽는다. 아래 "서명 팀 ID")
xcodebuild -project FoldLab.xcodeproj -scheme FoldLab -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates build
```

### 서명 팀 ID

팀 ID 는 레포에 넣지 않는다. `ios/Local.xcconfig` 를 만들어 적는다(`.gitignore` 에 들어 있다).

```
DEVELOPMENT_TEAM = XXXXXXXXXX
DECK_SERVERS = 노트북@my-laptop.example:8790
```

- `project.yml` 의 `configFiles` 가 Debug·Release 모두 `Config.xcconfig` 를 쓴다. `Config.xcconfig` 는 두 값을 빈 값으로 두고
  마지막 줄 `#include? "Local.xcconfig"` 로 이 파일을 읽는다. 물음표가 붙은 include 라 파일이 없어도 오류 없이 빈 값으로 빌드된다
  (시뮬레이터 빌드는 되고 실기기 서명만 안 된다).
- `project.yml` 의 `settings` 에 `DEVELOPMENT_TEAM`·`DECK_SERVERS` 를 다시 적지 않는다. 적으면 xcconfig 값을 덮는다.
- 명령줄에서 `xcodebuild … DEVELOPMENT_TEAM=<팀 ID>` 로 주면 그 값이 가장 우선한다.
- 적용됐는지는 `xcodebuild -project FoldLab.xcodeproj -scheme FoldLab -showBuildSettings | grep DEVELOPMENT_TEAM` 으로 본다.

## 구조

```
project.yml                 xcodegen 정본 (.xcodeproj 는 생성물)
golden.sh                   Protocol.swift = deckd 원본인지 + DISPLAYS·INPUT·오디오 골든 4종 대조
FoldLab/Net/Protocol.swift  ★ deckd Sources/deckd/Protocol.swift 를 한 글자도 안 고치고 복사한 것
FoldLab/Net/ProtocolClient.swift  폰에만 있던 것(InputBatch 인코더·DisplayList.decode·InputGolden·MacFlags) — Protocol.kt 와 같은 바이트
FoldLab/Net/DeckClient.swift  UDP 세션·조각 재조립·NACK·키프레임 게이트·텔레메트리·PING 프로브·QA 안전장치
FoldLab/Net/H264Decoder.swift VTDecompressionSession → AVSampleBufferDisplayLayer(즉시 표시)
FoldLab/Net/AudioPlayback.swift 소리 — 순번 거르기·Opus 디코더(AudioConverter)·적응형 지터 버퍼·AVAudioEngine 재생·오디오 세션 조정
FoldLab/Net/SpsFix.swift      SPS 에 max_num_reorder_frames=0 을 써 넣는다(SpsFix.kt 그대로)
FoldLab/Input/                MacKey(가상 키코드) · Hangul(두벌식) · HwKeys(HID→맥) · Dictation(Speech)
FoldLab/UI/                   Gestures(판정 엔진 + 스트림/트랙패드 UIView) · Keyboard · TelemetryBar · FloatingDock · ContentView
FoldLab/App/                  DeckModel(입력 라우팅 — MainActivity 의 로직) · Settings(서버·토큰·QA 인자) · 앱 진입점 + 하드웨어 키 수신
FoldLabTests/                 안드로이드 androidTest 의 같은 항목(ProtocolGolden·Gesture·KeyCoverage)
```

### 프로토콜을 고칠 때
`Protocol.swift` 는 **여기서 고치지 않는다.** deckd 쪽을 고치고 다시 복사한다:
`cp mac/Sources/deckd/Protocol.swift ios/FoldLab/Net/Protocol.swift` → `ios/golden.sh` (레포 루트에서, mac/ 을 먼저 `swift build`).
폰 전용 부분(ProtocolClient.swift)을 고치면 안드로이드 `Protocol.kt` 도 같이 고친다.

## 설정

| 키 | 위치 | 뜻 |
|---|---|---|
| 토큰 | **Keychain** (`kr.joonlab.foldlab.deckd`/`token`) | 맥의 `~/.config/deckd/token`(0600). 코드에 없다 |
| `token` | UserDefaults | 시뮬레이터 주입용. 앱이 켜질 때 Keychain 으로 옮기고 **지운다** |
| `server` | UserDefaults | 고른 맥 번호(0~3) |

토큰 넣는 법
- 앱: 「토큰 설정」 → **「클립보드에서 토큰 붙여넣기」** → 저장하고 접속. 원문은 화면에 안 보인다(SecureField, 길이만 표시).
- 실기기: 맥에서 `pbcopy < ~/.config/deckd/token` → (Universal Clipboard 로) iPhone 에서 위 버튼 → 끝나면 맥에서 `printf '' | pbcopy`.
- 시뮬레이터: `T=$(cat ~/.config/deckd/token); xcrun simctl spawn <UDID> defaults write kr.joonlab.foldlab token "$T"; unset T`

## 서버

서버 목록은 소스에 넣지 않는다. 빌드 설정 `DECK_SERVERS` 가 Info.plist 의 `DeckServers` 로 들어가고,
앱은 안드로이드 `parseDeckServers` 와 같은 규칙으로 읽는다(`Settings.swift`).
형식은 `config.example.properties` 의 `deck.servers` 와 같다: `이름@호스트:포트` 를 쉼표로 잇고, 포트를 생략하면 8790.
비어 있으면 자리표시자 `my-mac.local` 하나가 들어가 앱은 뜨고 접속만 실패한다.

- 명령줄: `xcodebuild … DECK_SERVERS='노트북@my-laptop.example:8790,집 맥@my-desktop.example:8790' build`
- 늘 쓰는 목록은 `ios/Local.xcconfig` 에 `DECK_SERVERS = …` 로 적는다(위 "서명 팀 ID", 커밋되지 않는다).

서버 태그(`● 노트북 ▾`)를 누르면 목록이 뜨고, 열려 있는 동안 2초마다 각 맥에 PING(본문 8바이트)을 보내 응답 ms 를 붙인다.
붙어 있는 맥은 스트림의 net ms 를 쓴다. deckd 가 PONG 9번째 바이트로 "다른 기기가 보는 중"을 알려 주면 `사용 중` 이라고 쓴다(안드로이드에는 없던 표시).

## 폭별 배치 (창 크기 기준, 기기 종류가 아니다)

| 창 | 예 | 안드로이드 대응 | 배치 |
|---|---|---|---|
| 세로, 폭 ≥ 600pt | iPad Air 13 세로 1024×1366 | 펼침 세로 | 스트림 + 텔레메트리 22pt + **14열** 5행 키보드 + 트랙패드(L/R·마이크). `KB+PAD → PAD → 화면만` 칩 순환. 비율 1 : 0.62 : 0.36 |
| 세로, 폭 < 600pt | iPhone 세로 402×874 · iPad Split View 507×1366 | 접힘 커버 | **패드 우선**(기본 `PAD`, 비율 1 : 0.60) · 칩으로 펴면 **10열** 압축 키보드 + `123` 레이어(1 : 0.80 : 0.45). 텔레메트리는 `fps ms` 로 줄이고 칩은 `PAD/KB+PAD · 한/영 · ABS · TAP · END` 를 앞에 둔다(나머지는 가로 스크롤) |
| 가로 | iPad 1366×1024 · iPhone 874×402 | 펼침 가로 | 스트림 전체화면 + 오른쪽 아래 **플로팅 독**(접힘 `⌨ 입력` / 패널 / FULL). 독은 끌어 옮기되 화면 밖으로 못 나간다 |
| 가로, 높이 < 560pt | iPhone 가로 | 접힘 커버 가로 | FULL 이 높이 0.80 을 쓰고 트랙패드를 뺀다(키 글자가 안 잘리게) |
| 하드웨어 키보드 연결 | iPad + Magic Keyboard | 물리 키보드 | 기본 `PAD`, 배지 `⌨ 맥 입력기`, 칩에 `⌘⇥ ⌘␣ ^␣입력` 추가 |
| 하드웨어 키보드 **+ 트랙패드/마우스** | iPad + Magic Keyboard | — | 기본 **`화면만`**(스트림 최대). 화면 키보드는 칩으로 다시 편다 |

하드웨어 연결은 GameController(`GCKeyboard.coalesced`, `GCMouse.mice()`)로 보고, 붙거나 떨어지면 기본 배치를 다시 정한다.

## 입력

- **화면 키보드**: 안드로이드와 같은 키 배치(역T자 방향키 + Home/End, `opt` 표기, ⇧ 에 따라 각인이 바뀜, 토글 색 반전, 길게 누르면 420ms 뒤 55ms 연타).
  글자는 **유니코드**로 보낸다. 한글은 폰이 두벌식으로 조합하고 조합 중인 글자도 바로 넣는다(바뀌면 ⌫ 후 다시).
  ⌘·^·opt 가 켜져 있으면 키코드로 보낸다(⌘C 등).
- **트랙패드·스트림 제스처**: `UI/Gestures.swift` 의 판정 엔진 하나를 둘이 같이 쓴다. 표는 안드로이드 README 와 같다
  (1손가락: 스트림=스크롤·패드=커서 / 탭=즉시 클릭, 더블클릭은 deckd 가 만든다 / 2손가락: 스트림=줌+이동·패드=줌 또는 스크롤 한 번 판정 고정 /
  3손가락 ←→↑↓ = ^Fn 방향키로 스페이스·미션컨트롤·앱창). 이동량은 pt × 2.625(폴드 밀도)로 폴드와 같은 감도.
- **줌**: 핀치(손가락·하드웨어 트랙패드 모두) → VIEW(0x61)로 서버가 잘라 보낸다. `⤢` 칩으로 1→1.5→2→3→1.
- **받아쓰기**: 트랙패드 오른쪽 마이크. `SFSpeechRecognizer`, 지원하면 **온디바이스**(`기기`), 아니면 망(`망`) — 온디바이스가 **결과 없이 진짜 오류로** 끝난 언어만 60초 동안 망으로 내리고 그 뒤 다시 노린다. 무음 끝(1110)·취소(216/301)·이미 결과를 낸 세션의 끝은 실패로 치지 않는다(조용히 있었다고 소리가 기기 밖으로 나가지 않게).
  부분 결과는 스트림 아래 초록 띠에만, 1초 동안 안 바뀌면 한 마디로 확정해 뒤에 공백 하나 붙여 보낸다. 언어는 한/영을 따른다. 2분 무음이면 끈다.

### 하드웨어 키보드 대응표

앱이 앞에 있을 때 `pressesBegan/Ended` 로 받는 키는 전부 HID 자리 → 맥 가상 키코드로 보낸다(글자도 키코드 — 한글 조합은 deckd HangulComposer·맥 입력기).

| iPad 키 | 맥으로 | 비고 |
|---|---|---|
| a–z, 0–9, `-=[]\;',./` ``` ` ``` space | 같은 자리 키코드 | Caps Lock 은 보내지 않고 글자에 ⇧ 를 얹는다(대소문자만) |
| ↩ ⇥ ⌫ ⌦ esc | 0x24 0x30 0x33 0x75 0x35 | |
| ← → ↑ ↓ | 0x7B 0x7C 0x7E 0x7D + **Fn·숫자패드 플래그** | ^← 스페이스 전환이 먹게 진짜 맥 키보드와 같은 플래그 |
| Home End PgUp PgDn F1–F20 | 맥 키코드 + Fn | F13–F20 에도 Fn 을 얹는다 |
| PrintScreen · ScrollLock · Pause (PC 키보드) | F13 · F14 · F15 | 맥에 PC 키보드를 꽂았을 때와 같다 |
| ISO 배열 왼쪽 ⇧ 옆 키(HID 0x64) | kVK_ISO_Section 0x0A | 글자는 맥의 배열 설정이 정한다 |
| JIS ¥ _ 英数 かな(0x89 0x87 0x91 0x88) | 0x5D 0x5E 0x66 0x68 | LANG1(0x90)은 위 "한/영"으로 쓴다 |
| 숫자 패드 | kVK_ANSI_Keypad* + 숫자패드 플래그 | |
| ⌘ ⌥ ^ ⇧ (왼/오) | 0x37/0x36 · 0x3A/0x3D · 0x3B/0x3E · 0x38/0x3C | **쥐고 뗀다**(칩처럼 토글 아님). 앱이 포커스를 잃으면 맥에서도 놓는다 |
| 한국어 배열 "한/영"(LANG1) | ^Space | deckd 가 TIS 로 입력 소스를 바꾼다 |
| ⌘ 쥔 채 ⇧ 톡 → 글자 | ⌘⇧+글자 | OA-KB100 펌웨어 우회(안드로이드와 같은 규칙) |
| 키 꾹 누르기 | 420ms 뒤 55ms 간격 반복 | iOS 는 반복 이벤트를 안 준다 → 앱이 반복 |

**iPadOS 가 먼저 가져가는 조합** — 앱에 오지 않으므로 화면 칩으로 대신 보낸다(하드웨어 키보드가 붙었을 때만 보인다):

| 조합 | iPadOS 가 하는 일 | 대체 |
|---|---|---|
| ⌘Tab | 앱 전환기 | 칩 `⌘⇥` |
| ⌘Space | Spotlight | 칩 `⌘␣` |
| 지구본(🌐)·지구본+Space | 입력 언어 전환·시스템 단축키 | 칩 `^␣입력`(맥 입력 소스 순환) 또는 "한/영" 키 |
| ⌘H · ⌘⇧3/4 · 지구본+화살표 등 | 홈·스크린샷·창 관리 | 화면 키보드 `⌘` 칩 + 글자 |

### 하드웨어 트랙패드·마우스 (iPad)
- 스트림 위에서는 iPad 포인터를 숨기고(`UIPointerStyle.hidden`) **맥 커서가 포인터 위치를 그대로 따라간다**(호버 → 절대좌표 MOVE_ABS, 120Hz 상한).
- 클릭 = 그 자리 mouseDown/Up(오른쪽 버튼은 `buttonMask.secondary` → 우클릭), 누른 채 끌기 = 드래그.
- 두 손가락 스크롤 = 커서를 그 자리로 옮긴 뒤 SCROLL, 핀치 = 줌(VIEW).

## 소리 (2026-11-08)

맥 소리를 어디서 낼지 고른다. 서버 쪽 명세는 deckd README "오디오" 절이 정본이다.

| 선택 | 와이어 값 | 하는 일 |
|---|---|---|
| 맥에서 (기본) | 0 | 소리를 보내지 않는다. 지금까지와 같다 |
| 이 기기로 | 1 | 맥 소리를 iPad·iPhone 으로 받고, 맥 기본 출력 장치는 deckd 가 음소거한다(끝나면 원래대로) |
| 둘 다 | 2 | 맥 소리를 받고, 맥 출력은 그대로 둔다 |

- **어디서 고르나**: 텔레메트리 바·가로 독의 칩 `♪맥 / ♪기기 / ♪둘다` 를 누르면 세 가지 메뉴가 뜬다(설명·현재 상태 줄 포함). 「토큰 설정」 시트의 "소리" 칸에서도 고른다(끊겨 있을 때 미리 골라 둘 수 있다).
- **맥마다 기억한다**: UserDefaults `audioMode.<맥 주소>`. 맥을 바꾸면 그 맥에서 마지막으로 고른 값을 쓴다.
- **칩 글은 서버의 AUDIO_STATE 기준**이다. 원한 값과 다르면 `…`(알리는 중), 서버가 못 들어줬으면 `!`(음소거 실패 bit2 · 소리를 못 보냄 bit3). 붙어 있고 소리를 받는 중이면 넓은 텔레메트리 끝에 `♪114ms`(지터 버퍼에 쌓인 양).
- **옛 deckd**(WELCOME 19바이트 미만) 또는 `--no-audio`(audioCaps bit0 = 0)면 칩을 숨기고 AUDIO_MODE 를 보내지 않는다. 설정 시트의 선택칸도 잠근다. audioCaps bit1 이 0 이면 "이 기기로"에 "이 맥은 출력 음소거를 못 한다"를 미리 띄운다.

동작 규칙(deckd README "클라이언트가 지킬 것" 1~7)
1. WELCOME 을 받을 때마다 원하는 모드가 0 이 아니면 AUDIO_MODE 를 보낸다(서버는 HELLO 뒤 3초 안에 확인이 없으면 0 으로 돌아간다).
2. AUDIO_STATE.mode 가 원하는 값과 다르면 다시 보낸다(1초에 한 번까지, keepAlive 와 AUDIO_STATE 수신 때 본다). 판정은 `audioModeToSend()` 한 곳. 서버가 flags bit3(소리를 보낼 수 없음)을 붙였으면 30초에 한 번으로 늦춘다(`audioModeRetryInterval()` — 1초마다 보내면 서버가 같은 SCStream 의 소리 캡처를 계속 다시 켜려 한다). 이 기기가 Opus 를 못 풀면(디코더 생성 실패, 또는 한 번도 못 풀고 25번 실패) 원한 값과 상관없이 "맥에서"를 보내고 칩에 "!"·메뉴에 ⚠️ 를 띄운다. 사용자가 다시 고르면 한 번 더 시도한다.
3. AUDIO 는 sessionId 가 다르면 버리고, 거꾸로 온 순번(`Int32(seq − last) ≤ 0`)도 버린다. count ≥ 2 면 오래된 것부터 넣는다(`AudioSeqTracker`).
4. 빈 순번은 20ms 무음으로 메운다(10개 넘게 빈 것은 메우지 않고 버퍼를 다시 채운다).
5. 지터 버퍼(`JitterBuffer`): 60ms 를 채우고 시작 · 비면 목표 +20ms(최대 200ms) 후 다시 채움 · 목표보다 60ms 넘게 차면 곧바로, 20ms 넘게 1초 차 있으면 가장 오래된 20ms 를 버림(클럭 차) · 15초 동안 안 비면 목표 −20ms(최소 60ms).
6. 디코딩은 AudioToolbox `AudioConverter`(`kAudioFormatOpus` 48k 2ch 960 → Float32), 재생은 `AVAudioEngine` + `AVAudioSourceNode`. 외부 라이브러리 없음. 첫 패킷은 코덱 지연으로 840 샘플만 나온다(시뮬레이터 실측, 정상).
7. 끊길 때(END·서버 바꾸기·배경에서 접힘·세션 바뀜) 재생을 멈추고 버퍼를 비운다. AUDIO 가 5초 넘게 안 오면 재생기를 접고 오디오 세션을 놓는다(다음 AUDIO 에 다시 켠다).

받아쓰기·마이크와 함께 쓰기 — `AudioSessionCoordinator` 하나가 카테고리를 정한다.

| 맥 소리 재생 | 받아쓰기 | 카테고리 |
|---|---|---|
| × | × | 비활성 |
| ○ | × | `.playback` + mixWithOthers(다른 앱 소리를 끊지 않는다) |
| × | ○ | `.record`/`.measurement` + duckOthers(지금까지와 같다) |
| ○ | ○ | `.playAndRecord` + defaultToSpeaker·allowBluetoothA2DP·mixWithOthers. 받아쓰는 동안 내장 스피커로 나가면 맥 소리를 끄고, 이어폰·블루투스면 25% 로 줄인다(에코 제거가 없어서 마이크가 맥 소리 속 말을 받아 적지 않게, `duckGainForRoute()`) |

카테고리가 바뀌면 돌던 엔진이 멈추므로 재생기와 받아쓰기 둘 다 `AVAudioEngineConfigurationChange` 를 받아 다시 켠다.

배경 — `UIBackgroundModes: audio` 를 넣었다. **"이 기기로"·"둘 다"로 소리를 받는 중일 때만** 앱을 내려도 연결을 두고 소리를 계속 받는다(영상 패킷은 버리고, 앞으로 오면 키프레임부터 다시). 그 밖에는 지금처럼 배경에서 접는다. 앞으로 돌아올 때 그 사이 수신이 끊겼으면(소켓 오류·2.5초 넘게 STATS 없음) 다시 붙는다(`resumeIfStale()`). 수신 스레드가 소켓 오류로 끝나면 소켓을 놓고 1초 뒤 다시 붙는다(ECONNREFUSED 는 일시적으로 보고 계속 기다린다).

QA 인자(DEBUG): `-qaPort 8797`(고른 맥의 포트를 바꾼다) · `-qaAudio 0|1|2`(처음 모드, 저장 안 함) · `-qaAudioGain 0`(끝까지 돌리되 스피커로는 안 냄 — 레벨 로그는 이득 전 값) · `-qaAudioSeq "0,2,0"`(8초마다 모드 바꿈). 소리를 받는 동안 2초마다 콘솔에
`AUDIO pps= total= dec= decErr= fill= drop(seq)= buf=ms target=ms underrun= jbDrop= engine= level=dBFS mode= flags= kbps=` 한 줄.

### 2026-11-08 확인 기록 (소리)

- `./golden.sh`: Protocol.swift = deckd 원본(오디오 추가본을 다시 복사) · DISPLAYS·INPUT · **오디오 골든 4종 일치**(`AudioGoldenClient.AUDIO_GOLDEN_*` ↔ `deckd --print-audio-golden`). 단위 테스트 46/46(소리 11개: 골든·AUDIO_MODE 바이트(모드 B = `01`)·WELCOME 11/19바이트·AUDIO_STATE·재전송 규칙·순번(랩·중복·역순·다른 세션·빈칸)·지터 버퍼·맥별 기억·**Opus 인코드→디코드 왕복 RMS 0.354**(시뮬레이터 AudioToolbox)). `generic/platform=iOS` Release 서명 빌드 통과.
- 홈맥에 같은 deckd 빌드로 임시 인스턴스(:8797, 화면 기록 권한이 있는 터미널 안)를 띄우고 홈맥에서 −23 dBFS 시험음(afplay, 홈맥 스피커는 원래 음소거·음량 0)을 튼 채 iPad 시뮬레이터(`-qaObserve 1 -qaAllowHosts <맥 주소> -qaPort 8797 -qaAudio 2 -qaAudioGain 0`)로 붙었다.
  - 모드 C(둘 다): AUDIO_STATE `mode=2 flags=0x1 kbps=96`, 50패킷/s, 30초에 1401패킷 · 디코딩 오류 0 · 순번 버림 0 · 재생 엔진 on · **출력 레벨 −23.0 ~ −23.1 dBFS**(원음과 같다). 지터 버퍼는 시작 직후 3번 비어 목표가 120ms 까지 올랐다가 15초 뒤 100ms 로 내려옴(노트북↔홈맥 경로의 몰림). 칩 `♪둘다`, 텔레메트리 `♪114ms`.
  - 실행 중 전환 2→0→2→0: deckd 로그 `모드 2 → 0 (클라 요청)` 뒤 AUDIO 0 · `0 → 2` 뒤 다시 50패킷/s.
  - `--no-audio` 로 띄운 deckd: 칩이 사라지고 AUDIO_MODE 를 보내지 않음(서버 로그에 모드 변경 없음).
  - 모드 B 는 바이트만 확인했다(단위 테스트 A02). 맥 음소거 시험은 하지 않았다. 시험 전후 홈맥 출력 `BuiltInSpeakerDevice vol=0.0 mute=1` 같음, 복원 파일 없음, 상주 deckd(:8790)는 건드리지 않음. 임시 인스턴스·시험음·터미널 창은 끝나고 닫았다.
- **실기기에서 확인할 것**: iOS 실기기의 Opus 디코더(AudioToolbox, 시뮬레이터에서는 됨 — 안 되면 deckd README 의 AAC-ELD 대안), 받아쓰기 중 `.playAndRecord` 전환 때 끊김·에코, 배경 소리 유지, 블루투스 이어폰.

## 안드로이드 → iOS 에서 바뀐 것 · 못 한 것

| 안드로이드 | iOS |
|---|---|
| `MediaCodec` → Surface | `VTDecompressionSession` → `AVSampleBufferDisplayLayer`(즉시 표시). 키프레임 전에는 시작하지 않고, 오류면 세션을 버리고 키프레임을 다시 받는다 — `DecodeFrame` 반환 오류뿐 아니라 출력 콜백이 비동기로 알리는 오류도(다음 feed 에서 그 세션이 아직 현재 것일 때만 버린다). image 가 비어 오는 "버린 프레임"은 오류로 치지 않는다 |
| (Compose 는 Surface 하나) | 세로↔가로 배치가 바뀌면 SwiftUI 가 스트림 뷰를 새로 만든다. 옛 뷰를 치울 때 `decoder.detach(옛 레이어)` 는 **지금 붙은 레이어가 그 레이어일 때만** 뗀다 — 새 뷰가 먼저 붙는 순서에서도 화면이 검어지지 않는다 |
| `DatagramSocket` 수신버퍼 4MB | BSD UDP 소켓(`SO_RCVBUF` 4MB 요청). **Network.framework 를 쓰지 않은 이유**: `NWConnection` 은 받기 버퍼 크기를 정할 수 없다 — 키프레임 버스트가 버퍼에서 넘치면 "수신은 되는데 화면은 검은" 상태가 된다 |
| 접근성 서비스 "맥 단축키"(MacKeysService, 폰 전체) | **없다** — iOS 는 다른 앱의 키를 받을 수 없다. 사이버덱 안에서는 위 하드웨어 키 처리로 대체 |
| `SemWindowManager.requestMetaKeyEvent`(삼성 ⌘ 가로채기 우회) | 필요 없음 — iPadOS 는 ⌘ 조합을 앱에 준다(위 표의 시스템 조합만 예외) |
| 2벌식 Caps→한/영 KCM 등 One UI 설정 | 해당 없음 |
| 받아쓰기 `SpeechRecognizer` BUSY·먹통 대응(V07~V24) | `SFSpeechRecognizer` 는 그런 동시 세션 제약이 없어 대부분 불필요. 남긴 것: 온디바이스 우선·망 표시·60초 재시도·끈 뒤 콜백 무시·중복 접기·2분 무음 종료 |
| `onStop` 에서 소켓 접기(EPERM) | scenePhase background 에서 같은 일(마이크도 놓는다) |
| 한글 오토마타 | 같다. 단 "홀로 선 모음 뒤 자음"이 받침으로 숨던 경우는 앞 모음을 확정하도록 고쳤다 |
| 계측 테스트 23개(멀티터치·키 치수·자세 패리티) | 단위 테스트 35개 — 제스처는 판정 엔진에 손가락 좌표를 직접 흘린다. 키 치수·자세 패리티 픽셀 테스트는 옮기지 않았다(스크린샷으로 확인) |

## QA 실행 인자 (DEBUG)

| 인자 | 뜻 |
|---|---|
| `-qaObserve 1` | 🚨 **INPUT 패킷을 하나도 안 보낸다**, PING 본문 8바이트(버튼 대조 안 함). 사용 중인 맥에 입력이 가지 않게 |
| `-qaAllowHosts <맥 주소>` | 이 주소 밖으로는 접속·PING 프로브 모두 안 보낸다(목록에 `QA 차단`) |
| `-qaServer 1` | 처음 고를 맥 |
| `-qaWidth <pt> -qaHeight <pt>` | 창 크기 근사. 화면보다 크면 줄여 통째로 보여 준다(세로 기기에서 가로 배치 확인용) |
| `-qaZone full\|pad\|off` `-qaDock collapsed\|panel\|full` | 배치 강제 |
| `-qaHwKeyboard 0\|1` `-qaHwPointer 0\|1` | 하드웨어 연결 상태 강제(시뮬레이터는 맥 키보드를 하드웨어 키보드로 본다) |
| `-qaKorean 1` `-qaNumLayer 1` `-qaMenu 1` `-qaSetup 1` `-qaNoConnect 1` | 상태 강제(스크린샷용) |
| `-qaFlip N` | 4초마다 qaWidth↔qaHeight 를 바꿔 세로↔가로 전환을 N번 흉내 낸다. 콘솔에 `QAFLIP i flipped= frames=` (frames 가 계속 늘면 새 레이어에 그려지고 있다) |

`-qaObserve`·`-qaAllowHosts` 는 릴리스에서도 읽는다(안전장치라서). 나머지는 DEBUG 전용.

## 2026-11-08 확인 기록

- `./golden.sh`: Protocol.swift = deckd 원본 · DISPLAYS 골든 158자 일치 · INPUT 골든 `abs(100,200) btn↓0⌘ btn↑0⌘ btn↓0⇧ btn↑0⇧ btn↓1 btn↑1` 일치. 단위 테스트 30/30.
- 홈맥 deckd(<맥 주소>)에 `-qaObserve 1 -qaAllowHosts <맥 주소>` 로 접속 → iPad 세로 `2008x1304 26~32fps net 6~12ms`, iPhone 세로 `1206x782 34fps`.
  접속 전 홈맥 deckd 로그에 붙은 클라이언트가 없음을 확인했다. 에어는 다른 클라이언트가 스트리밍 중이라 건너뛰었고, 나머지 맥에는 접속·PING 둘 다 하지 않았다.
- 입력 경로(키·클릭·스크롤·받아쓰기)는 실제 맥에 보내 보지 않았다 — 골든·단위 테스트로만 확인. **실기기에서 확인할 것**: 손가락 제스처 감도, 하드웨어 키보드 키가 앱에 실제로 오는지(특히 Tab·방향키가 iPadOS 포커스 이동에 먹히지 않는지), 하드웨어 트랙패드 호버·스크롤·우클릭, 받아쓰기 온디바이스 여부.

### 2차 (검증 갭 수정)

- 회전 뒤 검은 화면 위험: `StreamView.dismantleUIView` 가 무조건 `attach(nil)` 하던 것을 `detach(자기 레이어)` 로. 단위 테스트 V01(새 뷰 먼저 → 옛 뷰 나중)·V02. 홈맥 스트림에 `-qaObserve 1 -qaFlip 5`(iPad 1024↔1366)·`-qaFlip 4`(iPhone 402↔874) — 전환마다 frames 108→200→290→393→508→578, 85→201→310→429→504 로 계속 늘고 마지막 레이어 붙어 있음.
- 비동기 디코딩 오류도 세션을 버리고 키프레임을 다시 받는다. 「디코딩 오류 0」 오표기 제거.
- 무음 받아쓰기가 60초 망 폴백을 일으키던 것 수정(`Dictation.isOnDeviceFailure`, 테스트 S01).
- 하드웨어 키 표에 ISO 0x64·JIS かな 0x88·PrintScreen/ScrollLock/Pause 추가, F13–F20 Fn 플래그(테스트 HW02).
- 좁은 세로 칩 순서·짧은 텔레메트리(테스트 T01). 스크린샷: iPhone 402 PAD/KB, iPad Split 507 PAD 에서 `PAD 한/영 ABS TAP END` 가 첫 화면에 보인다.
- 단위 테스트 35/35, `generic/platform=iOS` Release 서명 빌드 통과(개발자 팀 서명). 홈맥 deckd 로그에 다른 접속이 없음을 먼저 확인했고, 나머지 맥에는 접속하지 않았다.
