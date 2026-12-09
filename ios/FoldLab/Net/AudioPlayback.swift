import Foundation
import AVFoundation
import AudioToolbox
import os

// ─────────────────────────────────────────────────────────────────────────────
// 맥 소리를 이 기기에서 낸다(deckd README «오디오» 절이 정본).
//   AUDIO(0x71) → AudioSeqTracker(세션·순번 거르기) → OpusDecoder(AudioConverter) → JitterBuffer(적응형) → AVAudioSourceNode
// 재전송은 없다. 빠진 순번은 20ms 무음으로 메운다.
// ─────────────────────────────────────────────────────────────────────────────

extension AudioMode {
    /// 설정·메뉴에 쓰는 이름
    var title: String { switch self { case .mac: return "맥에서"; case .device: return "이 기기로"; case .both: return "둘 다" } }
    /// 칩에 쓰는 짧은 이름
    var chipLabel: String { switch self { case .mac: return "♪맥"; case .device: return "♪기기"; case .both: return "♪둘다" } }
    var detail: String {
        switch self {
        case .mac: return "소리는 맥 스피커에서만 난다(기본 · 소리를 보내지 않는다)"
        case .device: return "맥 소리를 이 기기로 보내고 맥 스피커는 음소거한다(끝나면 원래대로)"
        case .both: return "맥 소리를 이 기기로 보내고 맥 스피커도 그대로 둔다"
        }
    }
    var next: AudioMode { switch self { case .mac: return .device; case .device: return .both; case .both: return .mac } }
}

/// WELCOME 꼬리로 본 «이 맥이 소리를 보낼 수 있나». 19바이트 미만(옛 deckd)이면 caps 가 nil.
enum AudioSupport: Equatable {
    case unknown          // 아직 WELCOME 을 못 받았다
    case unsupported      // 옛 deckd(오디오 꼬리 없음) 또는 audioCaps bit0 = 0(--no-audio)
    case supported(canMute: Bool)

    init(caps: AudioCaps?) {
        guard let c = caps, c.flags & AudioCaps.canStream != 0, c.codec == AudioCaps.codecOpus else { self = .unsupported; return }
        self = .supported(canMute: c.flags & AudioCaps.canMuteMac != 0)
    }
    var canStream: Bool { if case .supported = self { return true }; return false }
}

/// 원하는 모드와 서버가 알려 준 상태를 보고 AUDIO_MODE 를 (다시) 보낼지 정한다. nil = 보내지 않는다.
/// - 오디오를 모르는 서버(caps nil·bit0 0)에는 보내지 않는다.
/// - AUDIO_STATE 를 아직 못 받았으면 원하는 모드가 0 이 아닐 때만 보낸다(서버 기본이 0 이다).
/// - 받았으면 그 mode 가 원하는 값과 다를 때 보낸다(UDP 유실·HELLO 뒤 3초 복귀 대비).
func audioModeToSend(desired: AudioMode, support: AudioSupport, state: AudioState?) -> AudioMode? {
    guard support.canStream else { return nil }
    if let s = state { return s.mode == desired.rawValue ? nil : desired }
    return desired == .mac ? nil : desired
}

/// 원하는 모드를 다시 보낼 간격(초). 서버가 «지금 소리를 못 보낸다»(bit3)고 했으면 30초로 늦춘다 —
/// 1초마다 보내면 서버가 그때마다 같은 SCStream 의 소리 캡처를 다시 켜려 해 영상까지 흔들 수 있다.
func audioModeRetryInterval(state: AudioState?) -> Double {
    if let s = state, s.flags & AudioState.unavailable != 0 { return 30 }
    return 1
}

/// 디코더가 쓸모없다고 볼 때 — 한 번도 못 풀었는데 25번 실패했다(0.5초 분량).
func opusDecoderLooksBroken(decodedTotal: Int, errors: Int) -> Bool { decodedTotal == 0 && errors >= 25 }

/// 받아쓰기 중 재생 이득 — 내장 스피커·수화기면 0(에코로 맥 소리를 받아 적지 않게), 그 밖에는 25%.
func duckGainForRoute(_ outputs: [AVAudioSession.Port]) -> Float {
    outputs.contains(where: { $0 == .builtInSpeaker || $0 == .builtInReceiver }) || outputs.isEmpty ? 0 : 0.25
}

/// AUDIO_MODE 본문(u8 mode).
func audioModeBody(_ m: AudioMode) -> Data { Data([m.rawValue]) }

/// AUDIO 패킷 거르기 — sessionId 가 다르면 버리고, 거꾸로 온(이미 지난) 순번도 버린다.
/// count ≥ 2 이면 [i] = seq−i 의 프레임이다(오래된 것부터 내준다). 빈 순번 수를 함께 돌려준다(무음으로 메울 몫).
struct AudioSeqTracker {
    var sessionId: UInt32 = 0
    private(set) var last: UInt32?
    private(set) var dropped = 0
    /// 이보다 큰 빈칸은 메우지 않는다(서버가 쉬었다 다시 보낸 것 — 지터 버퍼가 다시 채워 시작한다)
    static let maxFill = 10

    mutating func reset(session: UInt32) { sessionId = session; last = nil }

    mutating func accept(_ p: AudioPacket) -> [(silenceBefore: Int, frame: Data)] {
        guard p.sessionId == sessionId, p.codec == AudioCaps.codecOpus, !p.frames.isEmpty else { dropped += 1; return [] }
        var out: [(Int, Data)] = []
        for i in stride(from: p.frames.count - 1, through: 0, by: -1) {
            let s = p.seq &- UInt32(i)
            var gap = 0
            if let l = last {
                let d = Int32(bitPattern: s &- l)
                if d <= 0 { continue }   // 중복·거꾸로 온 것
                gap = Int(d) - 1
            }
            last = s
            out.append((gap <= Self.maxFill ? gap : 0, p.frames[i]))
        }
        if out.isEmpty { dropped += 1 }
        return out
    }
}

/// 적응형 지터 버퍼(48kHz 스테레오, 인터리브 Float32 링).
/// - 시작 60ms 를 채우고 나서 낸다(prebuffer).
/// - 비면(늦은 프레임) 목표를 20ms 늘리고(최대 200ms) 다시 채운다.
/// - 목표보다 60ms 넘게 차면 곧바로, 20ms 넘게 1초 동안 차 있으면 가장 오래된 프레임을 하나 버린다(클럭 차가 쌓인 것).
/// - 15초 동안 안 비면 목표를 20ms 줄인다(최소 60ms).
struct JitterBuffer {
    static let rate = 48_000
    static let channels = 2
    static let frameSamples = 960            // 20ms
    static let startMs = 60, stepMs = 20, maxMs = 200, minMs = 60
    static func samples(ms: Int) -> Int { rate / 1000 * ms }

    private var ring: [Float]
    private var head = 0          // 읽을 자리(프레임 단위가 아니라 «샘플·채널» 단위 인덱스)
    private(set) var queued = 0   // 채널당 샘플 수
    private(set) var targetMs = JitterBuffer.startMs
    private(set) var prebuffering = true
    private(set) var underruns = 0
    private(set) var drops = 0
    private var overCount = 0
    private var sinceUnderrun = 0

    init(capacityMs: Int = 1000) { ring = [Float](repeating: 0, count: Self.samples(ms: capacityMs) * Self.channels) }

    var queuedMs: Int { queued * 1000 / Self.rate }
    private var capacity: Int { ring.count / Self.channels }

    mutating func reset() {
        head = 0; queued = 0; prebuffering = true; overCount = 0; sinceUnderrun = 0
        targetMs = Self.startMs
    }

    /// 디코딩한 한 프레임(인터리브 L R L R …). 길이가 960×2 가 아니어도 받는다.
    mutating func push(_ pcm: UnsafeBufferPointer<Float>) {
        let n = pcm.count / Self.channels
        if queued + n > capacity { dropOldest(queued + n - capacity) }
        var w = (head + queued * Self.channels) % ring.count
        for i in 0..<(n * Self.channels) { ring[w] = pcm[i]; w += 1; if w == ring.count { w = 0 } }
        queued += n
        trim()
    }
    mutating func push(_ pcm: [Float]) { pcm.withUnsafeBufferPointer { push($0) } }

    /// 빈 순번을 무음으로 메운다.
    mutating func pushSilence(frames: Int) {
        guard frames > 0 else { return }
        let z = [Float](repeating: 0, count: Self.frameSamples * Self.channels)
        for _ in 0..<frames { push(z) }
    }

    private mutating func dropOldest(_ n: Int) {
        let k = min(n, queued)
        head = (head + k * Self.channels) % ring.count
        queued -= k
    }

    private mutating func trim() {
        guard !prebuffering else { overCount = 0; return }
        let target = Self.samples(ms: targetMs)
        if queued > target + Self.samples(ms: 60) {
            dropOldest(queued - target); drops += 1; overCount = 0
        } else if queued > target + Self.samples(ms: 20) {
            overCount += 1
            if overCount >= 50 { dropOldest(Self.frameSamples); drops += 1; overCount = 0 }
        } else {
            overCount = 0
        }
    }

    /// 재생 쪽이 n 샘플을 달라고 한다. 모자라면 0 으로 채운다. 반환 = 진짜 소리로 채운 샘플 수.
    @discardableResult
    mutating func pull(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, count n: Int) -> Int {
        if prebuffering {
            if queued >= Self.samples(ms: targetMs) { prebuffering = false } else {
                left.update(repeating: 0, count: n); right.update(repeating: 0, count: n); return 0
            }
        }
        let k = min(n, queued)
        var r = head
        for i in 0..<k {
            left[i] = ring[r]; right[i] = ring[r + 1]
            r += 2; if r >= ring.count { r = 0 }
        }
        head = r; queued -= k
        if k < n {
            for i in k..<n { left[i] = 0; right[i] = 0 }
            underruns += 1
            targetMs = min(Self.maxMs, targetMs + Self.stepMs)
            prebuffering = true
            sinceUnderrun = 0
        } else {
            sinceUnderrun += n
            if sinceUnderrun >= Self.rate * 15 && targetMs > Self.minMs {
                targetMs -= Self.stepMs; sinceUnderrun = 0
            }
        }
        return k
    }
}

/// Opus(RFC 6716 날 패킷) → Float32 인터리브 48k 스테레오. AudioToolbox 내장 코덱만 쓴다(외부 라이브러리 없음).
final class OpusDecoder {
    private var conv: AudioConverterRef?
    private let inBuf = UnsafeMutableRawPointer.allocate(byteCount: 4000, alignment: 16)
    private let desc = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    private var inBytes = 0
    private var fed = false
    private var out = [Float](repeating: 0, count: 960 * 2 * 2)
    private(set) var errors = 0

    static let inputFormat: AudioStreamBasicDescription = {
        var f = AudioStreamBasicDescription()
        f.mSampleRate = 48_000; f.mFormatID = kAudioFormatOpus; f.mChannelsPerFrame = 2; f.mFramesPerPacket = 960
        return f
    }()
    static let pcmFormat: AudioStreamBasicDescription = {
        var f = AudioStreamBasicDescription()
        f.mSampleRate = 48_000; f.mFormatID = kAudioFormatLinearPCM
        f.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked
        f.mChannelsPerFrame = 2; f.mBitsPerChannel = 32; f.mFramesPerPacket = 1
        f.mBytesPerFrame = 8; f.mBytesPerPacket = 8
        return f
    }()

    init?() {
        var i = Self.inputFormat, o = Self.pcmFormat
        var c: AudioConverterRef?
        let st = AudioConverterNew(&i, &o, &c)
        guard st == noErr, let c else { os_log("Opus 디코더 생성 실패 %d", st); return nil }
        conv = c
    }
    deinit {
        if let c = conv { AudioConverterDispose(c) }
        inBuf.deallocate(); desc.deallocate()
    }

    private static let noMore: OSStatus = 0x6e6f6d72   // 'nomr' — «이번엔 더 줄 것 없음»

    /// 한 패킷을 풀어 PCM(인터리브)을 돌려준다. 실패하면 nil.
    func decode(_ pkt: Data) -> [Float]? {
        guard let conv, !pkt.isEmpty, pkt.count <= 4000 else { errors += 1; return nil }
        pkt.copyBytes(to: inBuf.assumingMemoryBound(to: UInt8.self), count: pkt.count)
        inBytes = pkt.count; fed = false
        desc.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(pkt.count))
        let maxFrames = out.count / 2
        var produced: UInt32 = UInt32(maxFrames)
        let st: OSStatus = out.withUnsafeMutableBytes { ob in
            var abl = AudioBufferList(mNumberBuffers: 1,
                                      mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(ob.count), mData: ob.baseAddress))
            return AudioConverterFillComplexBuffer(conv, { _, ioN, ioData, outDesc, user in
                let me = Unmanaged<OpusDecoder>.fromOpaque(user!).takeUnretainedValue()
                if me.fed { ioN.pointee = 0; return OpusDecoder.noMore }
                me.fed = true
                ioN.pointee = 1
                ioData.pointee.mNumberBuffers = 1
                ioData.pointee.mBuffers.mData = me.inBuf
                ioData.pointee.mBuffers.mDataByteSize = UInt32(me.inBytes)
                ioData.pointee.mBuffers.mNumberChannels = 2
                outDesc?.pointee = me.desc
                return noErr
            }, Unmanaged.passUnretained(self).toOpaque(), &produced, &abl, nil)
        }
        guard st == noErr || st == Self.noMore, produced > 0 else { errors += 1; return nil }
        return Array(out[0..<(Int(produced) * 2)])
    }
}

/// 이 앱의 AVAudioSession 을 한 곳에서 정한다 — 받아쓰기(마이크)와 맥 소리 재생이 서로의 설정을 덮어쓰지 않게.
///
/// | 재생 | 받아쓰기 | 카테고리 |
/// |---|---|---|
/// | × | × | 비활성 |
/// | ○ | × | `.playback` + mixWithOthers (다른 앱 소리를 끊지 않는다) |
/// | × | ○ | `.record` / `.measurement` + duckOthers (받아쓰기만 쓸 때 — 지금까지와 같다) |
/// | ○ | ○ | `.playAndRecord` + defaultToSpeaker·allowBluetoothA2DP·mixWithOthers — 받아쓰는 동안 맥 소리는 25%로 줄인다(마이크가 맥 소리를 받아 적지 않게) |
final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()
    private let lock = NSLock()
    private var playback = false
    private var record = false
    /// 마지막으로 정한 조합(같은 걸 다시 정하지 않는다 — 카테고리를 바꾸면 돌던 엔진이 멈춘다)
    private var applied: (Bool, Bool)? = nil
    var onRecordingChanged: ((Bool) -> Void)?

    func setPlayback(_ on: Bool) { lock.lock(); playback = on; apply(); lock.unlock() }
    func setRecording(_ on: Bool) {
        lock.lock(); record = on; apply(); lock.unlock()
        onRecordingChanged?(on)
    }
    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return record }

    private func apply() {
        if let a = applied, a == (playback, record) { return }
        let s = AVAudioSession.sharedInstance()
        do {
            switch (playback, record) {
            case (false, false):
                try s.setActive(false, options: .notifyOthersOnDeactivation)
            case (true, false):
                try s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try s.setActive(true)
            case (false, true):
                try s.setCategory(.record, mode: .measurement, options: [.duckOthers])
                try s.setActive(true, options: .notifyOthersOnDeactivation)
            case (true, true):
                try s.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
                try s.setActive(true)
            }
            applied = (playback, record)
            os_log("오디오 세션: 재생=%d 받아쓰기=%d → %{public}@", playback ? 1 : 0, record ? 1 : 0, s.category.rawValue)
        } catch {
            os_log("오디오 세션 설정 실패: %{public}@", error.localizedDescription)
            applied = nil
        }
    }
}

/// 맥 소리 재생기. enqueue 는 DeckClient 의 큐에서만 부른다(디코더는 그 큐 전용).
final class AudioPlayer {
    struct Snapshot { var bufferedMs = 0, targetMs = 0, underruns = 0, drops = 0, decoded = 0, decodeErrors = 0
                      var running = false, levelDb: Double = -120, silenceFilled = 0 }

    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let ctl = DispatchQueue(label: "deck.audio.ctl")
    /// 렌더 스레드와 나누는 잠금 — 주소가 바뀌지 않게 힙에 따로 둔다(저장 프로퍼티에 & 를 넘기면 주소 보장이 없다)
    private let jbLock: UnsafeMutablePointer<os_unfair_lock> = {
        let p = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1); p.initialize(to: os_unfair_lock()); return p
    }()
    private var jb = JitterBuffer()
    private var decoder: OpusDecoder?
    private var wantRunning = false
    private var decoded = 0, silenceFilled = 0
    /// 이 기기에서 Opus 를 못 푼다(디코더 생성 실패, 또는 첫 25패킷이 모두 실패). DeckClient 큐에서만.
    private(set) var decoderBroken = false
    // 렌더 스레드가 쓰는 값(잠금 안에서만)
    private var sumSq: Double = 0, sumN = 0
    private var gainBase: Float = 1
    private var ducked = false
    private var duckGain: Float = 0.25
    private var observers: [NSObjectProtocol] = []

    /// QA: `-qaAudioGain 0` — 소리는 끝까지 돌리되 스피커로는 안 낸다(레벨 로그는 이득 전 값).
    static let qaGain: Float? = {
        #if DEBUG
        let d = UserDefaults.standard
        return d.object(forKey: "qaAudioGain") != nil ? Float(d.double(forKey: "qaAudioGain")) : nil
        #else
        return nil
        #endif
    }()

    init() {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let src = AVAudioSourceNode(format: fmt) { [unowned self] _, _, frameCount, abl -> OSStatus in
            let bufs = UnsafeMutableAudioBufferListPointer(abl)
            let n = Int(frameCount)
            guard bufs.count >= 2, let l = bufs[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = bufs[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            os_unfair_lock_lock(self.jbLock)
            self.jb.pull(left: l, right: r, count: n)
            var s: Double = 0
            for i in 0..<n { s += Double(l[i] * l[i]) + Double(r[i] * r[i]) }
            self.sumSq += s; self.sumN += n * 2
            let g = (Self.qaGain ?? self.gainBase) * (self.ducked ? self.duckGain : 1)
            os_unfair_lock_unlock(self.jbLock)
            if g != 1 { for i in 0..<n { l[i] *= g; r[i] *= g } }
            return noErr
        }
        source = src
        engine.attach(src)
        engine.connect(src, to: engine.mainMixerNode, format: fmt)
        let nc = NotificationCenter.default
        // 카테고리가 바뀌거나(받아쓰기 시작·끝) 출력 장치가 바뀌면 엔진이 멈춘다 → 원하던 상태면 다시 켠다
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.ctl.async { self?.restartIfWanted("구성 변경") }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] n in
            guard let t = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, t == AVAudioSession.InterruptionType.ended.rawValue else { return }
            self?.ctl.async { self?.restartIfWanted("인터럽션 끝") }
        })
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver); jbLock.deinitialize(count: 1); jbLock.deallocate() }

    private func restartIfWanted(_ why: String) {
        guard wantRunning else { return }
        if !engine.isRunning {
            do { try engine.start(); os_log("오디오 엔진 재시작(%{public}@)", why) } catch { os_log("오디오 엔진 재시작 실패: %{public}@", error.localizedDescription) }
        }
        os_unfair_lock_lock(jbLock); jb.reset(); os_unfair_lock_unlock(jbLock)
    }

    /// 받아쓰는 동안 맥 소리를 줄인다. 내장 스피커로 나가면 아예 끈다 — 에코 제거가 없어서
    /// 맥 소리 속 사람 말을 받아 적어 맥에 입력으로 칠 수 있다. 이어폰·블루투스면 25%로만 줄인다.
    func setDucked(_ on: Bool) {
        let g: Float = on ? duckGainForRoute(AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)) : 0.25
        os_unfair_lock_lock(jbLock); ducked = on; duckGain = g; os_unfair_lock_unlock(jbLock)
    }

    var isRunning: Bool { engine.isRunning }

    func start() {
        ctl.async {
            guard !self.wantRunning else { return }
            self.wantRunning = true
            AudioSessionCoordinator.shared.setPlayback(true)
            do { self.engine.prepare(); try self.engine.start(); os_log("오디오 재생 시작") }
            catch { os_log("오디오 엔진 시작 실패: %{public}@", error.localizedDescription) }
        }
    }

    func stop() {
        ctl.async {
            guard self.wantRunning else { return }
            self.wantRunning = false
            self.engine.stop()
            os_unfair_lock_lock(self.jbLock); self.jb.reset(); os_unfair_lock_unlock(self.jbLock)
            AudioSessionCoordinator.shared.setPlayback(false)
            os_log("오디오 재생 정지")
        }
    }

    /// 사용자가 다시 고르면 디코더를 한 번 더 시도한다.
    func clearDecoderFailure() { decoderBroken = false; decoder = nil }

    /// 버퍼만 비운다(세션이 바뀌었을 때 — 옛 세션 소리가 새 세션 앞에 끼지 않게).
    func flush() { os_unfair_lock_lock(jbLock); jb.reset(); os_unfair_lock_unlock(jbLock); decoder = nil }

    /// Opus 프레임 하나(빈 순번 수와 함께). DeckClient 큐에서만.
    func enqueue(silenceBefore: Int, opus: Data) {
        if decoderBroken { return }
        if decoder == nil { decoder = OpusDecoder() }
        guard let dec = decoder else { decoderBroken = true; os_log("Opus 디코더를 만들 수 없다 — 이 기기에서 소리를 못 푼다"); return }
        let pcm = dec.decode(opus)
        if opusDecoderLooksBroken(decodedTotal: decoded, errors: dec.errors) { decoderBroken = true; os_log("Opus 디코드가 계속 실패한다 — 이 기기에서 소리를 못 푼다") }
        os_unfair_lock_lock(jbLock)
        if silenceBefore > 0 { jb.pushSilence(frames: silenceBefore); silenceFilled += silenceBefore }
        if let pcm { jb.push(pcm); decoded += 1 } else { jb.pushSilence(frames: 1) }
        os_unfair_lock_unlock(jbLock)
    }

    /// 상태 한 장(레벨은 지난 스냅샷 뒤의 RMS, 이득 전).
    func snapshot() -> Snapshot {
        os_unfair_lock_lock(jbLock)
        var s = Snapshot(bufferedMs: jb.queuedMs, targetMs: jb.targetMs, underruns: jb.underruns, drops: jb.drops,
                         decoded: decoded, decodeErrors: decoder?.errors ?? 0, running: engine.isRunning, silenceFilled: silenceFilled)
        if sumN > 0 { let rms = (sumSq / Double(sumN)).squareRoot(); s.levelDb = rms > 0 ? 20 * log10(rms) : -120 }
        sumSq = 0; sumN = 0
        os_unfair_lock_unlock(jbLock)
        return s
    }
}
