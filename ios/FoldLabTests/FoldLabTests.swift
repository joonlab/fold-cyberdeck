import XCTest
import AVFoundation
@testable import FoldLab

/// 프로토콜 골든 — Protocol.swift(deckd 원본 그대로 복사)와 클라 인코더(ProtocolClient.swift)가
/// 안드로이드 Protocol.kt·deckd 와 **바이트 단위로** 같은지(androidTest ProtocolGoldenTest 와 같은 항목).
final class ProtocolGoldenTests: XCTestCase {

    func testD00_deckd_골든과_안드로이드_골든이_같다() {
        XCTAssertEqual(DisplayList.goldenHex, DisplayList.goldenHexAndroid)
    }

    func testD01_골든_목록을_그대로_읽는다() {
        let b = Data(hex: DisplayList.goldenHexAndroid)!
        let list = DisplayList.decode(b, offset: 0)
        XCTAssertEqual(list, [
            DisplayInfo(id: 1, width: 1512, height: 982, flags: DisplayList.builtin | DisplayList.main | DisplayList.current, name: "Built-in Retina Display"),
            DisplayInfo(id: 0xA1B2, width: 1920, height: 1200, flags: 0, name: "FlipAction16"),
            DisplayInfo(id: 0xFFFF_FFFE, width: 840, height: 525, flags: 0, name: "가상 화면"),
        ])
        // deckd 의 표본과도 같다
        XCTAssertEqual(list?.map(\.id), DisplayList.goldenEntries.map(\.id))
        XCTAssertEqual(list?.map(\.name), DisplayList.goldenEntries.map(\.name))
    }

    func testD02_헤더_뒤_오프셋에서도_읽는다() {
        var b = Data(count: 16); b.append(Data(hex: DisplayList.goldenHexAndroid)!)
        XCTAssertEqual(DisplayList.decode(b, offset: 16)?.count, 3)
    }

    func testD03_잘린_패킷은_nil() {
        let b = Data(hex: DisplayList.goldenHexAndroid)!
        XCTAssertNil(DisplayList.decode(b, offset: 0, end: b.count - 3))
        XCTAssertNil(DisplayList.decode(Data(), offset: 0))
    }

    func testD04_현재_화면과_짧은_이름() {
        let list = DisplayList.decode(Data(hex: DisplayList.goldenHexAndroid)!, offset: 0)!
        XCTAssertTrue(list[0].isCurrent && list[0].isBuiltin && list[0].isMain)
        XCTAssertEqual(list[0].shortLabel, "내장")
        XCTAssertEqual(list[1].shortLabel, "FlipAction")
    }

    func testI01_INPUT_골든을_그대로_인코딩한다() {
        XCTAssertEqual(InputGolden.sample().toBytes().hex, InputGolden.hex)
    }

    /// deckd 의 디코더(같은 Protocol.swift)로 풀면 안드로이드가 기대한 뜻이 나온다 — `run.sh golden` 의 INPUT 대조와 같다.
    func testI02_deckd_디코더로_풀면_기대한_뜻이다() {
        let ev = InputEvent.decodeBatch(Data(hex: InputGolden.hex)!, offset: 0)
        XCTAssertEqual(ev?.map(\.label).joined(separator: " "), InputGolden.decoded)
    }

    func testI03_모디파이어_없는_클릭은_옛_인코딩_그대로() {
        var a = InputBatch(); a.mouse(true, 0); a.mouse(false, 0)
        XCTAssertEqual(a.toBytes().hex, "020500" + "0600")
    }

    func testI04_버튼_마스크는_모디파이어와_무관하다() {
        var b = InputBatch(); b.mouse(true, 1, MacFlags.command)
        XCTAssertEqual(b.maskSet, 1 << 1)
        var u = InputBatch(); u.mouse(false, 1, MacFlags.command)
        XCTAssertEqual(u.maskClear, 1 << 1)
    }

    func testI05_모든_입력_종류가_deckd_에서_풀린다() {
        var b = InputBatch()
        b.key(true, MacKey.A, MacFlags.command); b.key(false, MacKey.A, MacFlags.command)
        b.moveRel(-5, 7); b.scroll(-120, 3); b.text("한글 abc")
        let ev = InputEvent.decodeBatch(b.toBytes(), offset: 0)
        XCTAssertEqual(ev, [.keyDown(0, 0x100000), .keyUp(0, 0x100000), .moveRel(-5, 7), .scroll(-120, 3), .text("한글 abc")])
    }

    func testH01_헤더() {
        let tag = Packet.tokenTag("x")
        let f = Packet.frame(.ping, tokenTag: tag, body: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        XCTAssertEqual(f.prefix(8).hex, "4445434b01300000")
        XCTAssertEqual(f.count, 24)
        XCTAssertEqual(Packet.parse(f, expectedTag: tag)?.0, .ping)
        XCTAssertNil(Packet.parse(f, expectedTag: Packet.tokenTag("y")))
    }
}

final class HangulTests: XCTestCase {
    private func type(_ keys: String) -> String {
        let h = Hangul(); var out = ""
        for c in keys { out += h.input(Hangul.jamoFor(c)!) }
        return out + h.finish()
    }
    func testAnnyeong() { XCTAssertEqual(type("dkssudgktpdy"), "안녕하세요") }
    func testHangeul() { XCTAssertEqual(type("gksrmf"), "한글") }
    func testDoubleJong() { XCTAssertEqual(type("dlfr"), "읽"); XCTAssertEqual(type("dlfrj"), "일거"); XCTAssertEqual(type("dlfrdj"), "읽어") }
    func testDoubleVowel() { XCTAssertEqual(type("rhk"), "과") }
    func testShift() { XCTAssertEqual(Hangul.jamoFor("Q"), "ㅃ"); XCTAssertEqual(Hangul.jamoFor("A"), "ㅁ") }
    func testBackspace() {
        let h = Hangul()
        _ = h.input("ㄱ"); _ = h.input("ㅏ"); _ = h.input("ㄴ")
        XCTAssertEqual(h.composing, "간")
        XCTAssertTrue(h.backspace()); XCTAssertEqual(h.composing, "가")
        XCTAssertTrue(h.backspace()); XCTAssertEqual(h.composing, "ㄱ")
        XCTAssertTrue(h.backspace()); XCTAssertFalse(h.hasComposing)
        XCTAssertFalse(h.backspace())
    }
}

/// 멀티터치 판정(안드로이드 GestureTest 와 같은 항목) — 엔진에 손가락 위치를 직접 흘린다.
final class GestureEngineTests: XCTestCase {
    final class Rec: GestureSink {
        var events: [String] = []
        func placeCursor(at: CGPoint) { events.append("place") }
        func scroll(dy: Int, dx: Int) { events.append("scroll") }
        func moveRel(dx: Int, dy: Int) { events.append("move") }
        func zoom(change: CGFloat, fx: CGFloat, fy: CGFloat) { events.append(change > 1.001 ? "zoomIn" : change < 0.999 ? "zoomOut" : "zoom") }
        func macGesture(_ c: UInt16) { events.append("mac:\(c)") }
        func tap(at: CGPoint) { events.append("tap") }
    }
    private func engine(_ p: GestureProfile) -> (GestureEngine, Rec) {
        let e = GestureEngine(profile: p); let r = Rec(); e.sink = r; e.size = CGSize(width: 400, height: 200); return (e, r)
    }

    func testG01_탭은_즉시_한_번() {
        let (e, r) = engine(.stream(invertScroll: false, zoomLevel: 1, tapEnabled: true))
        e.update([0: CGPoint(x: 10, y: 10)]); e.update([0: CGPoint(x: 11, y: 10)]); e.update([:])
        XCTAssertEqual(r.events, ["tap"])
    }
    func testG02_스트림_한손가락_드래그는_커서_옮기고_스크롤() {
        let (e, r) = engine(.stream(invertScroll: false, zoomLevel: 1, tapEnabled: true))
        e.update([0: CGPoint(x: 100, y: 100)])
        for i in 1...10 { e.update([0: CGPoint(x: 100, y: 100 + CGFloat(i) * 5)]) }
        e.update([:])
        XCTAssertEqual(r.events.first, "place")
        XCTAssertTrue(r.events.contains("scroll")); XCTAssertFalse(r.events.contains("tap"))
    }
    func testG03_트랙패드_한손가락은_커서_이동() {
        let (e, r) = engine(.trackpad(sensitivity: 2, zoomLevel: 1))
        e.update([0: CGPoint(x: 100, y: 100)])
        for i in 1...10 { e.update([0: CGPoint(x: 100 + CGFloat(i) * 4, y: 100)]) }
        e.update([:])
        XCTAssertTrue(r.events.allSatisfy { $0 == "move" }); XCTAssertFalse(r.events.isEmpty)
    }
    func testG04_트랙패드_두손가락_같이_밀면_스크롤로_고정() {
        let (e, r) = engine(.trackpad(sensitivity: 2, zoomLevel: 1))
        e.update([0: CGPoint(x: 100, y: 100), 1: CGPoint(x: 160, y: 100)])
        for i in 1...12 { e.update([0: CGPoint(x: 100, y: 100 + CGFloat(i) * 4), 1: CGPoint(x: 160, y: 100 + CGFloat(i) * 4)]) }
        e.update([:])
        XCTAssertTrue(r.events.contains("scroll")); XCTAssertFalse(r.events.contains { $0.hasPrefix("zoom") })
    }
    func testG05_트랙패드_두손가락_벌리면_줌으로_고정() {
        let (e, r) = engine(.trackpad(sensitivity: 2, zoomLevel: 1))
        e.update([0: CGPoint(x: 150, y: 100), 1: CGPoint(x: 170, y: 100)])
        for i in 1...12 { e.update([0: CGPoint(x: 150 - CGFloat(i) * 4, y: 100), 1: CGPoint(x: 170 + CGFloat(i) * 4, y: 100)]) }
        e.update([:])
        XCTAssertTrue(r.events.contains("zoomIn")); XCTAssertFalse(r.events.contains("scroll"))
    }
    func testG06_세손가락_왼쪽으로_쓸면_오른쪽_스페이스_한번() {
        let (e, r) = engine(.stream(invertScroll: false, zoomLevel: 1, tapEnabled: true))
        let base: [Int: CGPoint] = [0: CGPoint(x: 200, y: 100), 1: CGPoint(x: 230, y: 100), 2: CGPoint(x: 260, y: 100)]
        e.update(base)
        for i in 1...20 { e.update(base.mapValues { CGPoint(x: $0.x - CGFloat(i) * 5, y: $0.y) }) }
        e.update([:])
        XCTAssertEqual(r.events, ["mac:\(MacKey.right)"])
    }
    func testG07_세손가락_위는_미션컨트롤() {
        let (e, r) = engine(.trackpad(sensitivity: 2, zoomLevel: 1))
        let base: [Int: CGPoint] = [0: CGPoint(x: 100, y: 150), 1: CGPoint(x: 130, y: 150), 2: CGPoint(x: 160, y: 150)]
        e.update(base)
        for i in 1...20 { e.update(base.mapValues { CGPoint(x: $0.x, y: $0.y - CGFloat(i) * 3) }) }
        e.update([:])
        XCTAssertEqual(r.events, ["mac:\(MacKey.up)"])
    }
    func testG08_두손가락_탭은_클릭이_아니다() {
        let (e, r) = engine(.stream(invertScroll: false, zoomLevel: 1, tapEnabled: true))
        e.update([0: CGPoint(x: 10, y: 10)]); e.update([0: CGPoint(x: 10, y: 10), 1: CGPoint(x: 50, y: 10)]); e.update([:])
        XCTAssertFalse(r.events.contains("tap"))
    }
}

final class KeysTests: XCTestCase {
    private func reachable(_ rows: [[KeyDef]]) -> Set<Character> {
        var s = Set<Character>()
        for k in rows.flatMap({ $0 }) { if case .ch(let c) = k.action { s.insert(c); s.insert(MacKey.shiftChar(c)) } }
        return s
    }
    private let ascii = Set((32...126).map { Character(UnicodeScalar($0)!) })

    func testC01_펼침_키보드로_ASCII_전부() {
        let all = reachable([KeyRows.row1, KeyRows.row2, KeyRows.row3, KeyRows.row4, KeyRows.row5])
        XCTAssertEqual(ascii.subtracting(all), [])
    }
    func testC02_10열_키보드도_123_레이어까지_ASCII_전부() {
        let all = reachable([KeyRows.cRow1, KeyRows.cRow2, KeyRows.cRow3, KeyRows.cNum1, KeyRows.cNum2, KeyRows.cNum3, KeyRows.cRow5])
        XCTAssertEqual(ascii.subtracting(all), [])
        for r in [KeyRows.cRow1, KeyRows.cRow2, KeyRows.cRow3, KeyRows.cNum1, KeyRows.cNum2, KeyRows.cNum3] { XCTAssertEqual(r.count, 10) }
    }
    func testC03_4_5행_폭이_역T자와_맞는다() {
        XCTAssertEqual(KeyRows.row4.reduce(0) { $0 + $1.weight }, KeyRows.leftW, accuracy: 0.001)
        XCTAssertEqual(KeyRows.row5.reduce(0) { $0 + $1.weight }, KeyRows.leftW, accuracy: 0.001)
        // 10열 4행은 안드로이드와 같이 5.5(행 안에서 비율로 나눠 덩어리 폭을 채운다) — 덩어리 폭은 5.8
        XCTAssertEqual(KeyRows.cRow5.reduce(0) { $0 + $1.weight }, KeyRows.cLeftW, accuracy: 0.001)
    }
    func testK09_opt_표기는_세_군데_같다() {
        for rows in [KeyRows.row5, KeyRows.cRow4(false), KeyRows.essential] {
            XCTAssertTrue(rows.contains { $0.label == "opt" }); XCTAssertFalse(rows.contains { $0.label == "alt" || $0.label == "⌥" })
        }
    }
    func testHW01_하드웨어_키_표() {
        XCTAssertEqual(HwKeys.keys[0x04]?.mac, MacKey.A)
        XCTAssertEqual(HwKeys.keys[0x1D]?.mac, MacKey.Z)
        XCTAssertEqual(HwKeys.keys[0x1E]?.mac, MacKey.n1)
        XCTAssertEqual(HwKeys.keys[0x27]?.mac, MacKey.n0)
        XCTAssertEqual(HwKeys.keys[0x28]?.mac, MacKey.returnKey)
        XCTAssertEqual(HwKeys.keys[0x2A]?.mac, MacKey.delete)
        XCTAssertEqual(HwKeys.keys[0x35]?.mac, MacKey.grave)
        XCTAssertEqual(HwKeys.keys[0x50]?.mac, MacKey.left)
        XCTAssertEqual(HwKeys.extraFlags(MacKey.left), MacFlags.fn | MacFlags.numpad)
        XCTAssertEqual(HwKeys.extraFlags(MacKey.home), MacFlags.fn)
        XCTAssertEqual(HwKeys.extraFlags(MacKey.A), 0)
        XCTAssertEqual(HwKeys.mods[0xE3]?.mac, 0x37)
        XCTAssertEqual(HwKeys.mods[0xE2]?.flag, MacFlags.option)
        XCTAssertEqual(HwKeys.macFlags([.command, .shift]), MacFlags.command | MacFlags.shift)
        // 글자·숫자·기호 키가 빠짐없이 있다
        for u in 0x04...0x38 { XCTAssertNotNil(HwKeys.keys[u], "HID \(u)") }
    }
    func testHW02_ISO_JIS_PC_키와_F13_이상의_fn() {
        XCTAssertEqual(HwKeys.keys[0x64]?.mac, 0x0A)          // ISO Non-US \| → kVK_ISO_Section
        XCTAssertEqual(HwKeys.keys[0x88]?.mac, 0x68)          // かな → kVK_JIS_Kana
        XCTAssertEqual(HwKeys.keys[0x91]?.mac, 0x66)          // 英数
        XCTAssertEqual(HwKeys.keys[0x46]?.mac, MacKey.f13)    // PrintScreen
        XCTAssertEqual(HwKeys.keys[0x47]?.mac, MacKey.f14)    // ScrollLock
        XCTAssertEqual(HwKeys.keys[0x48]?.mac, MacKey.f15)    // Pause
        for f in [MacKey.f13, MacKey.f16, MacKey.f20] { XCTAssertEqual(HwKeys.extraFlags(f), MacFlags.fn) }
        XCTAssertNil(HwKeys.keys[HwKeys.langKeyUsage])        // 한/영 은 표가 아니라 ^Space 로 따로
    }
}

import AVFoundation

final class DecoderLayerTests: XCTestCase {
    /// 세로↔가로: SwiftUI 가 새 뷰를 먼저 만들고 옛 뷰를 나중에 치워도 새 레이어가 남아야 한다.
    func testV01_새_뷰가_먼저_붙고_옛_뷰가_나중에_떨어져도_새_레이어가_남는다() {
        let d = H264Decoder(onNeedKeyframe: {})
        let old = AVSampleBufferDisplayLayer(), new = AVSampleBufferDisplayLayer()
        d.attach(old)
        d.attach(new)                      // make(new)
        XCTAssertFalse(d.detach(old))      // dismantle(old) — 남의 레이어는 안 뗀다
        XCTAssertTrue(d.attachedLayer === new)
    }
    func testV02_옛_뷰가_먼저_떨어지는_순서도_맞다() {
        let d = H264Decoder(onNeedKeyframe: {})
        let old = AVSampleBufferDisplayLayer(), new = AVSampleBufferDisplayLayer()
        d.attach(old)
        XCTAssertTrue(d.detach(old))
        XCTAssertNil(d.attachedLayer)
        d.attach(new)
        XCTAssertTrue(d.attachedLayer === new)
    }
}

final class DictationFallbackTests: XCTestCase {
    func testS01_무음_끝과_취소는_온디바이스_실패가_아니다() {
        let af = "kAFAssistantErrorDomain"
        XCTAssertFalse(Dictation.isOnDeviceFailure(NSError(domain: af, code: 1110), gotResult: false))
        XCTAssertFalse(Dictation.isOnDeviceFailure(NSError(domain: af, code: 216), gotResult: false))
        XCTAssertFalse(Dictation.isOnDeviceFailure(NSError(domain: af, code: 301), gotResult: false))
        // 결과를 낸 세션의 끝 오류도 아니다
        XCTAssertFalse(Dictation.isOnDeviceFailure(NSError(domain: af, code: 1700), gotResult: true))
        // 결과 없이 다른 오류 = 온디바이스가 안 된다 → 망으로
        XCTAssertTrue(Dictation.isOnDeviceFailure(NSError(domain: af, code: 1700), gotResult: false))
    }
}

final class TelemetryNarrowTests: XCTestCase {
    func testT01_좁은_폭은_zone_칩이_맨_앞() {
        let chips = ["SP<", "SP>", "MC", "앱창", "zone", "abs", "han", "tap", "end"].map { ChipSpec(id: $0, label: $0) }
        let o = narrowOrder(chips).map(\.id)
        XCTAssertEqual(Array(o.prefix(5)), ["zone", "han", "abs", "tap", "end"])
        XCTAssertEqual(o.count, chips.count)
    }
}

/// 소리(deckd README «오디오») — 바이트·순번 거르기·지터 버퍼·모드 재전송 규칙·맥별 기억·Opus 디코더.
final class AudioTests: XCTestCase {

    func testA01_오디오_골든은_deckd_인코더와_같다() {
        XCTAssertEqual(AudioGolden.hex(AudioGolden.welcome), AudioGoldenClient.AUDIO_GOLDEN_WELCOME)
        XCTAssertEqual(AudioGolden.hex(AudioGolden.audioMode), AudioGoldenClient.AUDIO_GOLDEN_AUDIO_MODE)
        XCTAssertEqual(AudioGolden.hex(AudioGolden.audioState), AudioGoldenClient.AUDIO_GOLDEN_AUDIO_STATE)
        XCTAssertEqual(AudioGolden.hex(AudioGolden.audio), AudioGoldenClient.AUDIO_GOLDEN_AUDIO)
    }

    func testA02_클라가_보내는_AUDIO_MODE_바이트() {
        XCTAssertEqual(audioModeBody(.mac).hex, "00")
        XCTAssertEqual(audioModeBody(.device).hex, AudioGoldenClient.AUDIO_GOLDEN_AUDIO_MODE)   // 모드 B = 01
        XCTAssertEqual(audioModeBody(.both).hex, "02")
        // 16바이트 헤더 + 본문 1, 타입 0x70
        let pkt = Packet.frame(.audioMode, tokenTag: Data(count: 8), body: audioModeBody(.device))
        XCTAssertEqual(pkt.count, 17)
        XCTAssertEqual(Packet.parse(pkt, expectedTag: Data(count: 8))?.0, .audioMode)
    }

    func testA03_WELCOME_19바이트면_소리_지원_11바이트면_옛_deckd() {
        let w = Data(hex: AudioGoldenClient.AUDIO_GOLDEN_WELCOME)!
        XCTAssertEqual(AudioSupport(caps: AudioCaps.decode(welcome: w, offset: 0)), .supported(canMute: true))
        XCTAssertEqual(AudioSupport(caps: AudioCaps.decode(welcome: w.prefix(11), offset: 0)), .unsupported)
        var noMute = w; noMute[11] = AudioCaps.canStream
        XCTAssertEqual(AudioSupport(caps: AudioCaps.decode(welcome: noMute, offset: 0)), .supported(canMute: false))
        var off = w; off[11] = 0
        XCTAssertEqual(AudioSupport(caps: AudioCaps.decode(welcome: off, offset: 0)), .unsupported)   // --no-audio
        // 헤더 뒤 오프셋
        var h = Data(count: 16); h.append(w)
        XCTAssertEqual(AudioCaps.decode(welcome: h, offset: 16)?.sampleRate, 48_000)
    }

    func testA04_AUDIO_STATE_골든을_읽는다() {
        let st = AudioState.decode(Data(hex: AudioGoldenClient.AUDIO_GOLDEN_AUDIO_STATE)!, offset: 0)
        XCTAssertEqual(st, AudioState(mode: 1, flags: AudioState.streaming | AudioState.macMuted, kbps: 96))
    }

    func testA05_모드_재전송_규칙() {
        let ok = AudioSupport.supported(canMute: true)
        XCTAssertNil(audioModeToSend(desired: .both, support: .unsupported, state: nil))        // 옛 deckd 에는 안 보낸다
        XCTAssertNil(audioModeToSend(desired: .both, support: .unknown, state: nil))
        XCTAssertEqual(audioModeToSend(desired: .both, support: ok, state: nil), .both)          // WELCOME 뒤
        XCTAssertNil(audioModeToSend(desired: .mac, support: ok, state: nil))                    // 서버 기본이 0
        XCTAssertNil(audioModeToSend(desired: .both, support: ok, state: AudioState(mode: 2, flags: 1, kbps: 96)))
        XCTAssertEqual(audioModeToSend(desired: .both, support: ok, state: AudioState(mode: 0, flags: 0, kbps: 96)), .both) // 3초 복귀·유실
        XCTAssertEqual(audioModeToSend(desired: .mac, support: ok, state: AudioState(mode: 2, flags: 1, kbps: 96)), .mac)
    }

    func testA05b_캡처_실패면_재전송을_늦춘다() {
        XCTAssertEqual(audioModeRetryInterval(state: nil), 1)
        XCTAssertEqual(audioModeRetryInterval(state: AudioState(mode: 0, flags: 0, kbps: 96)), 1)
        XCTAssertEqual(audioModeRetryInterval(state: AudioState(mode: 0, flags: AudioState.unavailable, kbps: 0)), 30)
    }

    func testA05c_디코더_실패_판정과_받아쓰기_감쇠() {
        XCTAssertFalse(opusDecoderLooksBroken(decodedTotal: 0, errors: 24))
        XCTAssertTrue(opusDecoderLooksBroken(decodedTotal: 0, errors: 25))
        XCTAssertFalse(opusDecoderLooksBroken(decodedTotal: 1, errors: 99))       // 한 번이라도 풀었으면 패킷 손상으로 본다
        XCTAssertEqual(duckGainForRoute([.builtInSpeaker]), 0)
        XCTAssertEqual(duckGainForRoute([]), 0)
        XCTAssertEqual(duckGainForRoute([.headphones]), 0.25)
        XCTAssertEqual(duckGainForRoute([.bluetoothA2DP]), 0.25)
    }

    func testA06_AUDIO_골든_두_프레임은_오래된_것부터() {
        let p = AudioPacket.decode(Data(hex: AudioGoldenClient.AUDIO_GOLDEN_AUDIO)!, offset: 0)!
        var t = AudioSeqTracker(); t.reset(session: 0xA1B2_C3D4)
        let out = t.accept(p)
        XCTAssertEqual(out.map(\.frame.hex), ["fc01", "fcfffe"])        // [1]=seq−1 먼저, [0]=seq
        XCTAssertEqual(t.last, 0xFFFF_FFFF)
        // 같은 패킷 다시 = 중복 → 버린다
        XCTAssertTrue(t.accept(p).isEmpty)
        // 32비트 랩: seq 0 은 다음 순번
        let n = AudioPacket(sessionId: 0xA1B2_C3D4, seq: 0, timestamp: 0, frames: [Data([0xfc])])
        XCTAssertEqual(t.accept(n).first?.silenceBefore, 0)
        // 빈 순번 2개 → 무음 2프레임
        let g = AudioPacket(sessionId: 0xA1B2_C3D4, seq: 3, timestamp: 0, frames: [Data([0xfc])])
        XCTAssertEqual(t.accept(g).first?.silenceBefore, 2)
        // 거꾸로 온 것(seq 1) → 버린다
        XCTAssertTrue(t.accept(AudioPacket(sessionId: 0xA1B2_C3D4, seq: 1, timestamp: 0, frames: [Data([0xfc])])).isEmpty)
        // 다른 세션 → 버린다
        XCTAssertTrue(t.accept(AudioPacket(sessionId: 7, seq: 4, timestamp: 0, frames: [Data([0xfc])])).isEmpty)
        // 큰 빈칸은 메우지 않는다
        XCTAssertEqual(t.accept(AudioPacket(sessionId: 0xA1B2_C3D4, seq: 100, timestamp: 0, frames: [Data([0xfc])])).first?.silenceBefore, 0)
    }

    private func pull(_ jb: inout JitterBuffer, _ n: Int) -> (Int, [Float]) {
        var l = [Float](repeating: 9, count: n), r = [Float](repeating: 9, count: n)
        let k = l.withUnsafeMutableBufferPointer { lp in r.withUnsafeMutableBufferPointer { rp in jb.pull(left: lp.baseAddress!, right: rp.baseAddress!, count: n) } }
        return (k, l)
    }
    private func frame(_ v: Float) -> [Float] { [Float](repeating: v, count: JitterBuffer.frameSamples * 2) }

    func testA07_지터버퍼_60ms_채우고_시작_비면_목표를_늘린다() {
        var jb = JitterBuffer()
        jb.push(frame(0.5)); jb.push(frame(0.5))
        XCTAssertEqual(pull(&jb, 480).0, 0)             // 40ms — 아직 채우는 중(무음)
        jb.push(frame(0.5))
        let (k, l) = pull(&jb, 480)
        XCTAssertEqual(k, 480); XCTAssertEqual(l[0], 0.5)
        XCTAssertEqual(jb.targetMs, 60)
        // 다 빼고 더 달라고 하면 = 늦은 프레임 → 목표 80ms, 다시 채우기
        _ = pull(&jb, 3000)                              // 남은 2400 보다 많이
        XCTAssertEqual(jb.underruns, 1); XCTAssertEqual(jb.targetMs, 80); XCTAssertTrue(jb.prebuffering)
        for _ in 0..<30 { _ = pull(&jb, 480) }          // 계속 비면 최대 200 까지만
        XCTAssertLessThanOrEqual(jb.targetMs, 200)
    }

    func testA08_지터버퍼_너무_차면_버려서_줄인다() {
        var jb = JitterBuffer()
        for _ in 0..<3 { jb.push(frame(0.1)) }
        _ = pull(&jb, 480)                               // 재생 시작
        for _ in 0..<10 { jb.push(frame(0.1)) }          // 몰려온 200ms
        XCTAssertLessThanOrEqual(jb.queuedMs, 60 + 60)
        XCTAssertGreaterThan(jb.drops, 0)
    }

    func testA09_빈_순번은_무음으로_메운다() {
        var jb = JitterBuffer()
        jb.pushSilence(frames: 3)
        XCTAssertEqual(jb.queuedMs, 60)
        let (k, l) = pull(&jb, 960)
        XCTAssertEqual(k, 960); XCTAssertEqual(l[100], 0)
    }

    func testA10_소리_선택은_맥별로_기억한다() {
        let d = UserDefaults(suiteName: "audio-test-\(UUID().uuidString)")!
        XCTAssertEqual(DeckModel.loadAudioPref(host: "192.0.2.20", defaults: d), .mac)          // 기본 = 맥에서
        DeckModel.saveAudioPref(.both, host: "192.0.2.20", defaults: d)
        DeckModel.saveAudioPref(.device, host: "192.0.2.40", defaults: d)
        XCTAssertEqual(DeckModel.loadAudioPref(host: "192.0.2.20", defaults: d), .both)
        XCTAssertEqual(DeckModel.loadAudioPref(host: "192.0.2.40", defaults: d), .device)
        XCTAssertEqual(DeckModel.loadAudioPref(host: "192.0.2.10", defaults: d), .mac)
    }

    /// Opus 왕복 — 이 기기(시뮬레이터)의 AudioToolbox 로 사인파를 인코딩해 OpusDecoder 로 푼다. 인코더가 없으면 건너뛴다.
    func testA11_Opus_디코더_왕복() throws {
        var pcmF = OpusDecoder.pcmFormat, opusF = OpusDecoder.inputFormat
        var enc: AudioConverterRef?
        guard AudioConverterNew(&pcmF, &opusF, &enc) == noErr, let enc else { throw XCTSkip("이 런타임에 Opus 인코더가 없다") }
        defer { AudioConverterDispose(enc) }
        var br: UInt32 = 96_000
        AudioConverterSetProperty(enc, kAudioConverterEncodeBitRate, 4, &br)
        let dec = try XCTUnwrap(OpusDecoder())
        let amp: Float = 0.5
        var t = 0
        var outRms: [Double] = []
        final class Src { var buf: [Float] = []; var fed = false }
        let src = Src()
        for _ in 0..<20 {
            src.buf = (0..<960).flatMap { _ -> [Float] in
                let v = amp * sin(2 * .pi * 440 * Float(t) / 48_000); t += 1; return [v, v]
            }
            src.fed = false
            var pkt = [UInt8](repeating: 0, count: 1500)
            var n: UInt32 = 1
            var desc = AudioStreamPacketDescription()
            let st: OSStatus = pkt.withUnsafeMutableBytes { pb in
                var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 1500, mData: pb.baseAddress))
                return AudioConverterFillComplexBuffer(enc, { _, ioN, ioData, _, user in
                    let s = Unmanaged<Src>.fromOpaque(user!).takeUnretainedValue()
                    if s.fed { ioN.pointee = 0; return 1 }
                    s.fed = true
                    ioN.pointee = 960
                    s.buf.withUnsafeMutableBytes { b in
                        ioData.pointee.mBuffers.mData = b.baseAddress
                        ioData.pointee.mBuffers.mDataByteSize = UInt32(b.count)
                    }
                    ioData.pointee.mBuffers.mNumberChannels = 2
                    return noErr
                }, Unmanaged.passUnretained(src).toOpaque(), &n, &abl, &desc)
            }
            guard n == 1, st == noErr || st == 1 else { continue }
            let opus = Data(pkt[Int(desc.mStartOffset)..<Int(desc.mStartOffset) + Int(desc.mDataByteSize)])
            if let pcm = dec.decode(opus) {
                // 첫 패킷은 코덱 지연(pre-skip 120)만큼 짧게 나온다(실측 840) — 그 뒤는 960
                if outRms.isEmpty { XCTAssertLessThanOrEqual(pcm.count, 960 * 2) } else { XCTAssertEqual(pcm.count, 960 * 2) }
                outRms.append((pcm.reduce(0) { $0 + Double($1 * $1) } / Double(pcm.count)).squareRoot())
            }
        }
        guard outRms.count >= 10 else { throw XCTSkip("Opus 인코더가 패킷을 \(outRms.count)개만 냈다") }
        // 처음 몇 프레임은 코덱 지연 — 뒤쪽 RMS 가 사인(0.5/√2 ≈ 0.354)에 가깝다
        let tail = outRms.suffix(5).reduce(0, +) / 5
        XCTAssertEqual(tail, 0.354, accuracy: 0.05)
        XCTAssertEqual(dec.errors, 0)
    }
}

/// 서버 목록은 빌드 설정 DECK_SERVERS 로만 들어온다 — 안드로이드 parseDeckServers 와 같은 규칙인지 본다.
final class DeckServersParseTests: XCTestCase {
    func testS01_formats() {
        let l = parseDeckServers(" 노트북@my-laptop.example:8790, my-desktop.example ,집@[::1]:9000x ")
        XCTAssertEqual(l.map(\.name), ["노트북", "Mac", "집"])
        XCTAssertEqual(l.map(\.host), ["my-laptop.example", "my-desktop.example", "[::1]"])
        XCTAssertEqual(l.map(\.port), [8790, 8790, 8790])
    }
    func testS02_emptyGivesPlaceholder() {
        XCTAssertEqual(parseDeckServers(""), [DeckServer(name: "Mac", host: "my-mac.local", port: 8790)])
        XCTAssertEqual(parseDeckServers(" , "), [DeckServer(name: "Mac", host: "my-mac.local", port: 8790)])
    }
}
