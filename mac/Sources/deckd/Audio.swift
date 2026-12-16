import Foundation
import AudioToolbox
import CoreAudio
import CoreMedia

// ─────────────────────────────────────────────────────────────────────────────
// 오디오 — ScreenCaptureKit 소리 → Opus(AudioConverter) → AUDIO 패킷
//          모드 1(이 기기로) 일 때 맥 기본 출력 장치 음소거 + 원래대로 되돌리기
// README «오디오» 절이 정본이다.
// ─────────────────────────────────────────────────────────────────────────────

/// 48kHz 스테레오 Float32 → Opus 20ms 프레임.
///
/// AudioConverter 의 Opus 인코더(macOS 내장)를 쓴다 — libopus 를 끌어오지 않는다.
/// 2026-11-08 실측(노트북·홈맥): 인코더 생성 OK · 최대 패킷 1276B · 사인 왕복 RMS 0.353/0.354.
final class OpusEncoder {
    static let sampleRate = 48_000.0
    static let channels: UInt32 = 2
    static let frameSamples = 960            // 20ms

    private var conv: AudioConverterRef?
    private let maxPacket: Int
    /// 인터리브된 Float32 대기열(L R L R …). 960 프레임이 차면 하나 인코딩한다.
    private var fifo: [Float] = []
    private var feedBuf: [Float] = []
    let kbps: Int

    /// 프레임 하나가 나올 때마다 (Opus 패킷, 그 프레임의 시작 샘플 번호).
    var onPacket: ((Data, UInt32) -> Void)?
    private var samplePos: UInt32 = 0

    init?(kbps: Int) {
        self.kbps = kbps
        var pcm = AudioStreamBasicDescription(mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
                                              mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                              mBytesPerPacket: 4 * Self.channels, mFramesPerPacket: 1,
                                              mBytesPerFrame: 4 * Self.channels, mChannelsPerFrame: Self.channels,
                                              mBitsPerChannel: 32, mReserved: 0)
        var opus = AudioStreamBasicDescription(mSampleRate: Self.sampleRate, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                               mBytesPerPacket: 0, mFramesPerPacket: UInt32(Self.frameSamples),
                                               mBytesPerFrame: 0, mChannelsPerFrame: Self.channels, mBitsPerChannel: 0, mReserved: 0)
        var c: AudioConverterRef?
        guard AudioConverterNew(&pcm, &opus, &c) == noErr, let c else { return nil }
        var br = UInt32(kbps * 1000)
        AudioConverterSetProperty(c, kAudioConverterEncodeBitRate, 4, &br)
        var mp: UInt32 = 0; var sz = UInt32(4)
        AudioConverterGetProperty(c, kAudioConverterPropertyMaximumOutputPacketSize, &sz, &mp)
        conv = c
        maxPacket = Int(max(mp, 1500))
    }

    deinit { if let c = conv { AudioConverterDispose(c) } }

    /// 타임스탬프를 0 부터 다시 센다(모드 전환·캡처 재시작).
    func reset() {
        fifo.removeAll(keepingCapacity: true)
        samplePos = 0
        if let c = conv { AudioConverterReset(c) }
    }

    /// ScreenCaptureKit 오디오 샘플 버퍼(Float32, 대개 non-interleaved 2ch)를 넣는다.
    func append(_ sb: CMSampleBuffer) {
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee,
              asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0, asbd.mBitsPerChannel == 32 else { return }
        let frames = CMSampleBufferGetNumSamples(sb)
        guard frames > 0 else { return }
        var need = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: &need, bufferListOut: nil,
            bufferListSize: 0, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, blockBufferOut: nil)
        guard need > 0 else { return }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: need, alignment: 16)
        defer { raw.deallocate() }
        let ablp = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        var blk: CMBlockBuffer?
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(sb, bufferListSizeNeededOut: nil, bufferListOut: ablp,
            bufferListSize: need, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, blockBufferOut: &blk) == noErr else { return }
        let bufs = UnsafeMutableAudioBufferListPointer(ablp)
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        fifo.reserveCapacity(fifo.count + frames * 2)
        if nonInterleaved {
            guard let l = bufs.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
            let r = (bufs.count > 1 ? bufs[1].mData?.assumingMemoryBound(to: Float.self) : nil) ?? l   // 모노면 복제
            for i in 0..<frames { fifo.append(l[i]); fifo.append(r[i]) }
        } else {
            guard let p = bufs.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
            let ch = Int(max(asbd.mChannelsPerFrame, 1))
            for i in 0..<frames { fifo.append(p[i * ch]); fifo.append(p[i * ch + (ch > 1 ? 1 : 0)]) }
        }
        drain()
    }

    /// 합성 소리(시험용) — 인터리브 스테레오 Float32 를 바로 넣는다.
    func appendInterleaved(_ s: [Float]) { fifo.append(contentsOf: s); drain() }

    private final class Feed { var ptr: UnsafeMutablePointer<Float>?; var frames = 0; var given = false }

    private func drain() {
        guard let conv else { return }
        let per = Self.frameSamples * 2
        while fifo.count >= per {
            feedBuf = Array(fifo[0..<per])
            fifo.removeFirst(per)
            let feed = Feed()
            var out = [UInt8](repeating: 0, count: maxPacket)
            var desc = AudioStreamPacketDescription()
            var n: UInt32 = 1
            let st: OSStatus = feedBuf.withUnsafeMutableBufferPointer { fb in
                feed.ptr = fb.baseAddress; feed.frames = Self.frameSamples
                return out.withUnsafeMutableBytes { ob in
                    var abl = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: Self.channels,
                                              mDataByteSize: UInt32(ob.count), mData: ob.baseAddress))
                    return AudioConverterFillComplexBuffer(conv, { _, ioN, ioData, _, user in
                        let f = Unmanaged<Feed>.fromOpaque(user!).takeUnretainedValue()
                        // 한 번에 프레임 960개를 다 준다. 두 번째로 부르면 «지금은 더 없다»(1) — 변환기는 상태를 들고 기다린다.
                        if f.given || f.ptr == nil { ioN.pointee = 0; return 1 }
                        f.given = true
                        ioData.pointee.mNumberBuffers = 1
                        ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(f.ptr!)
                        ioData.pointee.mBuffers.mDataByteSize = UInt32(f.frames * 8)
                        ioData.pointee.mBuffers.mNumberChannels = 2
                        ioN.pointee = UInt32(f.frames)
                        return noErr
                    }, Unmanaged.passUnretained(feed).toOpaque(), &n, &abl, &desc)
                }
            }
            _ = st   // 1 = 입력 소진(정상). 패킷이 나왔는지는 n 으로 본다.
            if n > 0, desc.mDataByteSize > 0 {
                let s = Int(desc.mStartOffset), e = s + Int(desc.mDataByteSize)
                if e <= out.count { onPacket?(Data(out[s..<e]), samplePos) }
            }
            samplePos &+= UInt32(Self.frameSamples)
        }
    }
}

// MARK: - 맥 출력 음소거 (모드 1)

/// 모드 1 에서 맥 기본 출력 장치를 조용히 만들고, 끝나면 **원래대로** 되돌린다.
///
/// 🧪 2026-11-08 홈맥 실측: ScreenCaptureKit 오디오는 **출력 음량·음소거와 무관하게 원 신호 그대로** 담긴다
///    (−23.0 dBFS 시험음 → 음소거·음량0·음량6%·BlackHole 출력 넷 다 −23.0 dBFS). 그래서 «출력 장치 바꾸기»
///    같은 큰 수술 없이 **기본 출력 장치 음소거**로 충분하다.
///
/// 🚨 안전 규칙
///   1. 바꾸기 **전에** 원래 값을 복원 파일(`~/.config/deckd/audio-restore-<port>.json`)에 쓴다 — 크래시해도 다음 기동이 되돌린다.
///   2. 되돌릴 때는 **아직 우리가 둔 값일 때만** 되돌린다. 그 사이 사용자가 직접 음소거를 풀었거나 음량을 올렸으면 건드리지 않는다.
///   3. 음소거 속성이 없는 장치(일부 HDMI·USB DAC)는 음량을 0 으로. 그것도 없으면 **아무것도 안 하고** «못 함»(muteFailed) 을 알린다.
///   4. 모드 1 인 동안 기본 출력 장치가 바뀌면(이어폰 연결 등) 새 장치도 같은 규칙으로 조용히 만든다.
final class MacOutputMuter {
    struct Touched: Codable {
        var uid: String
        var setMute: Bool
        var origMute: UInt32
        var setVolume: Bool
        var origVolume: Float
    }

    private let file: URL
    private let q = DispatchQueue(label: "deck.audio.mute")
    private var touched: [Touched] = []
    private(set) var engaged = false
    /// 마지막 engage 에서 소리를 못 줄인 장치가 있었나.
    private(set) var failed = false
    /// 우리가 건드리기 전부터 이미 조용했던 장치(음소거·음량0) — 건드리지 않았지만 «맥은 조용함»으로 알린다.
    private var alreadySilent = false
    private var listening = false
    var log: ((String) -> Void)?
    /// 시험 모드(`DECKD_TEST_MODE=1`)용 가짜 음소거. 상태 플래그와 로그만 바꾸고
    /// CoreAudio 장치·복원 파일은 건드리지 않는다.
    let dryRun: Bool

    init(port: UInt16, dryRun: Bool = false) {
        self.dryRun = dryRun
        file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/deckd/audio-restore-\(port).json")
    }

    var isMuted: Bool { q.sync { engaged && (!touched.isEmpty || alreadySilent) } }
    var didFail: Bool { q.sync { failed } }

    /// 음소거할 수 있는 장치인가(지금 기본 출력 장치 기준) — WELCOME 의 canMuteMac.
    static func canMuteDefault() -> Bool {
        let d = CA.defaultOutput()
        return d != 0 && (CA.settable(d, kAudioDevicePropertyMute) || CA.settable(d, kAudioHardwareServiceDeviceProperty_VirtualMainVolume))
    }

    func engage() {
        if dryRun {
            q.sync { engaged = true; alreadySilent = true; failed = false }
            log?("🧪 맥 음소거(가짜) — 장치는 건드리지 않는다")
            return
        }
        q.sync {
            engaged = true
            muteCurrentDefault()
            if !listening { listening = true; CA.onDefaultOutputChange(queue: q) { [weak self] in self?.defaultChanged() } }
        }
    }

    func restore(_ why: String) {
        if dryRun {
            let was = q.sync { () -> Bool in
                let w = engaged; engaged = false; alreadySilent = false; failed = false; return w
            }
            if was { log?("🧪 맥 음소거 되돌림(가짜) — \(why)") }
            return
        }
        q.sync { restoreLocked(why) }
    }

    /// 크래시·강제종료(SIGKILL) 뒤 다음 기동에서 부른다.
    func recoverFromFile() {
        if dryRun { return }
        q.sync {
            guard let d = try? Data(contentsOf: file), let t = try? JSONDecoder().decode([Touched].self, from: d), !t.isEmpty else { return }
            touched = t
            log?("🔈 지난번에 되돌리지 못한 맥 음소거가 있다(복원 파일) — 되돌린다")
            restoreLocked("기동 시 복원 파일")
        }
    }

    // ── 이하 q 위에서만

    private func defaultChanged() {
        guard engaged else { return }
        log?("🔈 기본 출력 장치가 바뀌었다 → \(CA.name(CA.defaultOutput())) — 모드 1 이라 이것도 조용히 만든다")
        muteCurrentDefault()
    }

    private func muteCurrentDefault() {
        let dev = CA.defaultOutput()
        guard dev != 0 else { failed = true; return }
        let uid = CA.uid(dev)
        if touched.contains(where: { $0.uid == uid }) { return }
        var t = Touched(uid: uid, setMute: false, origMute: 0, setVolume: false, origVolume: 0)
        if CA.settable(dev, kAudioDevicePropertyMute), let m = CA.u32(dev, kAudioDevicePropertyMute) {
            t.origMute = m
            if m == 1 { log?("🔈 \(CA.name(dev)) 은 이미 음소거 상태 — 건드리지 않는다"); failed = false; alreadySilent = true; return }
            t.setMute = true
        } else if CA.settable(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume),
                  let v = CA.f32(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            t.origVolume = v
            if v == 0 { failed = false; alreadySilent = true; return }
            t.setVolume = true
        } else {
            failed = true
            log?("⚠️ \(CA.name(dev)) 에는 음소거·음량 조절이 없다 — 맥 소리를 끌 수 없다(소리는 그대로 보낸다)")
            return
        }
        // ① 먼저 기록한다 — 쓰고 나서 바꾼다. 반대 순서면 그 사이 크래시가 «되돌릴 수 없는 음소거»가 된다.
        touched.append(t)
        persist()
        if t.setMute { CA.setU32(dev, kAudioDevicePropertyMute, 1) }
        if t.setVolume { CA.setF32(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, 0) }
        failed = false
        log?("🔇 맥 출력 음소거 — \(CA.name(dev)) (\(t.setMute ? "음소거 \(t.origMute)→1" : "음량 \(t.origVolume)→0"))")
    }

    private func restoreLocked(_ why: String) {
        engaged = false
        for t in touched {
            guard let dev = CA.device(uid: t.uid) else {
                log?("🔈 \(t.uid) 장치가 지금 없다 — 되돌리지 못했다(장치가 돌아오면 원래 상태일 가능성이 크다)"); continue
            }
            if t.setMute {
                // 아직 우리가 둔 값(1)일 때만. 사용자가 그 사이 직접 풀었으면 그대로 둔다.
                if CA.u32(dev, kAudioDevicePropertyMute) == 1 { CA.setU32(dev, kAudioDevicePropertyMute, t.origMute) }
            }
            if t.setVolume {
                if CA.f32(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) == 0 {
                    CA.setF32(dev, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, t.origVolume)
                }
            }
            log?("🔈 맥 출력 되돌림 — \(CA.name(dev)) (\(why))")
        }
        touched.removeAll()
        failed = false
        alreadySilent = false
        try? FileManager.default.removeItem(at: file)
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if touched.isEmpty { try? FileManager.default.removeItem(at: file); return }
        if let d = try? JSONEncoder().encode(touched) {
            try? d.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// 시그널 처리기용 — 큐를 거치지 않고 지금 바로 되돌린다(이미 종료 중이다).
    func restoreNowForExit() { restore("종료") }
}

/// CoreAudio 얇은 래퍼.
enum CA {
    static func addr(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func defaultOutput() -> AudioDeviceID {
        var id = AudioDeviceID(0); var sz = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &id)
        return id
    }
    static func str(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String {
        var a = addr(sel); var s: Unmanaged<CFString>?; var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &s) == noErr, let v = s else { return "" }
        return v.takeRetainedValue() as String
    }
    static func uid(_ dev: AudioDeviceID) -> String { str(dev, kAudioDevicePropertyDeviceUID) }
    static func name(_ dev: AudioDeviceID) -> String { let n = str(dev, kAudioObjectPropertyName); return n.isEmpty ? "장치 \(dev)" : n }
    static func device(uid: String) -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDevices); var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(sz) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &ids) == noErr else { return nil }
        return ids.first { self.uid($0) == uid }
    }
    static func settable(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> Bool {
        var a = addr(sel, kAudioDevicePropertyScopeOutput)
        guard AudioObjectHasProperty(dev, &a) else { return false }
        var s: DarwinBoolean = false
        return AudioObjectIsPropertySettable(dev, &a, &s) == noErr && s.boolValue
    }
    static func u32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> UInt32? {
        var a = addr(sel, kAudioDevicePropertyScopeOutput); guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v = UInt32(0); var sz = UInt32(4)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &v) == noErr ? v : nil
    }
    static func f32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> Float? {
        var a = addr(sel, kAudioDevicePropertyScopeOutput); guard AudioObjectHasProperty(dev, &a) else { return nil }
        var v = Float32(0); var sz = UInt32(4)
        return AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &v) == noErr ? v : nil
    }
    @discardableResult static func setU32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ v: UInt32) -> Bool {
        var a = addr(sel, kAudioDevicePropertyScopeOutput); var x = v
        return AudioObjectSetPropertyData(dev, &a, 0, nil, 4, &x) == noErr
    }
    @discardableResult static func setF32(_ dev: AudioDeviceID, _ sel: AudioObjectPropertySelector, _ v: Float) -> Bool {
        var a = addr(sel, kAudioDevicePropertyScopeOutput); var x = Float32(v)
        return AudioObjectSetPropertyData(dev, &a, 0, nil, 4, &x) == noErr
    }
    static func onDefaultOutputChange(queue: DispatchQueue, _ f: @escaping () -> Void) {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue) { _, _ in f() }
    }
}
