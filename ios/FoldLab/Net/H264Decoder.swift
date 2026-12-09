import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia
import os

/// Annex-B H.264 액세스 유닛을 받아 VTDecompressionSession 으로 풀고, 풀린 픽셀 버퍼를
/// AVSampleBufferDisplayLayer(렌더러)에 «즉시 표시»로 넣는다. 안드로이드 net/H264Decoder.kt 와 같은 계약:
///
/// - 키프레임이 오기 전에는 시작하지 않는다 — SPS/PPS 없이 시작하면 에러 없이 «검은 화면»이 된다.
/// - 키프레임의 SPS 에 «재정렬 없음»을 써 넣는다(SpsFix) — 디코더가 프레임을 쌓아 두지 않게.
/// - 오류가 나면 세션을 버리고 키프레임을 다시 달라고 한다. DecodeFrame 의 반환값뿐 아니라
///   출력 콜백이 비동기로 알려 오는 오류(status != noErr)도 같다 — 콜백은 lock 을 쥔 feed 안에서
///   동기로 불릴 수도 있어 거기서 세션을 직접 만지지 않고 `asyncFailed` 표시만 남기고, 다음 feed 가 치운다.
///
/// 🚨 feed 는 수신 큐에서, attach/release 는 메인에서 부른다 → 전부 lock 아래에서만 세션을 만진다
///    (안드로이드에서 락 없이 use-after-release 가 났던 자리).
final class H264Decoder {
    private let lock = NSLock()
    private let onNeedKeyframe: () -> Void

    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps: [UInt8] = []
    private var pps: [UInt8] = []
    private var renderer: AVSampleBufferDisplayLayer?
    /// 출력 콜백이 남기는 «세션 망가짐» 표시. 콜백 스레드에서 쓰므로 별도 락.
    private let failLock = NSLock()
    private var asyncFailed: (session: VTDecompressionSession, status: OSStatus)?
    /// 디코더가 버린 프레임 수(status noErr·image nil — 오류가 아니다)
    private(set) var framesDropped: Int = 0
    /// 비교 측정용 스위치(실행 인자 `-spsfix 0`). 기본은 고친다.
    var spsFix = UserDefaults.standard.object(forKey: "spsfix") as? Bool ?? true

    private(set) var framesRendered: Int = 0
    private(set) var lastError: String?
    /// 디코드→표시 지연 평균(ms, 3초 창)
    private(set) var latencyMs: Int = 0
    private var latSum: Double = 0, latN = 0, latSince = CACurrentMediaTime()

    init(onNeedKeyframe: @escaping () -> Void) { self.onNeedKeyframe = onNeedKeyframe }

    /// 표시할 레이어를 바꾼다. 화면 배치가 바뀌면(세로↔가로) SwiftUI 가 뷰를 새로 만든다.
    /// 세션은 그대로 두고 레이어만 바꾸되, 새 레이어는 비어 있으니 키프레임을 다시 받는다
    /// (맥 캡처는 화면이 바뀔 때만 프레임을 보내서, 안 그러면 새 레이어가 다음 변화까지 검다).
    func attach(_ layer: AVSampleBufferDisplayLayer?) {
        lock.lock(); renderer = layer; let had = session != nil; lock.unlock()
        if layer != nil && had { onNeedKeyframe() }
    }

    /// `layer` 가 지금 표시 중인 레이어일 때만 뗀다(다른 뷰가 이미 붙었으면 그대로 둔다).
    @discardableResult
    func detach(_ layer: AVSampleBufferDisplayLayer) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard renderer === layer else { return false }
        renderer = nil
        return true
    }

    /// 지금 붙어 있는 레이어(테스트용)
    var attachedLayer: AVSampleBufferDisplayLayer? { lock.lock(); defer { lock.unlock() }; return renderer }

    func release() {
        lock.lock(); defer { lock.unlock() }
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil; format = nil; sps = []; pps = []
    }

    /// 스트림 크기가 바뀌면 다음 키프레임부터 새로 시작한다.
    func reset() { release(); onNeedKeyframe() }

    func feed(_ auIn: [UInt8], isKeyframe: Bool) {
        let au = (isKeyframe && spsFix) ? SpsFix.patchAu(auIn) : auIn
        lock.lock(); defer { lock.unlock() }
        failLock.lock(); let failed = asyncFailed; asyncFailed = nil; failLock.unlock()
        // 버린 옛 세션이 늦게 알려 온 오류는 무시한다(새 세션까지 버리면 끝없이 돈다)
        if let f = failed, let s = session, f.session === s {
            // 앞 프레임의 비동기 디코딩 오류 — 세션을 버리고 기준점을 새로 받는다(동기 오류와 같은 처리)
            os_log("async decode failed %d", f.status)
            VTDecompressionSessionInvalidate(s)
            session = nil
            needKey()
        }
        let nals = Self.splitNals(au)

        if isKeyframe {
            var newSps: [UInt8]?, newPps: [UInt8]?
            for n in nals {
                switch n.first.map({ $0 & 0x1f }) {
                case 7: if newSps == nil { newSps = n }
                case 8: if newPps == nil { newPps = n }
                default: break
                }
            }
            if let a = newSps, let b = newPps, (a != sps || b != pps || session == nil) {
                if !makeSession(sps: a, pps: b) { return }
            }
        }
        guard let s = session, let fmt = format else {
            if !isKeyframe { needKey() }
            return
        }

        // AVCC(길이 접두 4바이트)로 바꾼다. SPS/PPS/AUD 는 형식 설명에 있으니 빼고 넣는다.
        var avcc = Data(); avcc.reserveCapacity(au.count + 16)
        for n in nals {
            let t = n.first.map { $0 & 0x1f } ?? 0
            if t == 7 || t == 8 || t == 9 { continue }
            var len = UInt32(n.count).bigEndian
            withUnsafeBytes(of: &len) { avcc.append(contentsOf: $0) }
            avcc.append(contentsOf: n)
        }
        guard !avcc.isEmpty else { return }

        var block: CMBlockBuffer?
        let total = avcc.count
        var st = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: total,
                                                    blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                    offsetToData: 0, dataLength: total, flags: 0, blockBufferOut: &block)
        guard st == noErr, let bb = block else { return }
        st = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: total) }
        guard st == noErr else { return }
        var sample: CMSampleBuffer?
        var size = total
        st = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: fmt,
                                       sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                       sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample)
        guard st == noErr, let sb = sample else { return }

        let fedAt = CACurrentMediaTime()
        var info = VTDecodeInfoFlags()
        let rc = VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: [._1xRealTimePlayback], infoFlagsOut: &info) {
            [weak self, s] status, _, image, _, _ in
            guard let self else { return }
            if status != noErr {
                self.lastError = "디코딩 오류 \(status)"
                self.failLock.lock(); self.asyncFailed = (s, status); self.failLock.unlock()
                self.needKey()
                return
            }
            guard let image else { self.framesDropped += 1; return }   // 디코더가 버린 프레임 — 오류 아님
            self.present(image, fedAt: fedAt)
        }
        if rc != noErr {
            lastError = "디코딩 오류 \(rc)"
            os_log("decode failed %d", rc)
            // 세션이 망가졌다(백그라운드 진입 등 kVTInvalidSessionErr 포함) — 버리고 기준점을 새로 받는다
            VTDecompressionSessionInvalidate(s)
            session = nil
            needKey()
        }
    }

    private var lastKeyAsk: CFTimeInterval = 0
    private func needKey() {
        // feed(lock 아래)와 출력 콜백 스레드 양쪽에서 불린다 → lastKeyAsk 는 failLock 으로 지킨다
        let now = CACurrentMediaTime()
        failLock.lock()
        let go = now - lastKeyAsk > 0.25
        if go { lastKeyAsk = now }
        failLock.unlock()
        if go { DispatchQueue.global().async { self.onNeedKeyframe() } }
    }

    private func makeSession(sps a: [UInt8], pps b: [UInt8]) -> Bool {
        if let s = session { VTDecompressionSessionInvalidate(s) }
        session = nil; format = nil
        var fmt: CMFormatDescription?
        let st = a.withUnsafeBufferPointer { sp in
            b.withUnsafeBufferPointer { pp in
                let ptrs: [UnsafePointer<UInt8>] = [sp.baseAddress!, pp.baseAddress!]
                let sizes: [Int] = [a.count, b.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
            }
        }
        guard st == noErr, let f = fmt else { lastError = "SPS/PPS 해석 실패 \(st)"; needKey(); return false }
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var spec: [CFString: Any] = [:]
        #if !targetEnvironment(simulator)
        spec[kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder] = true
        #endif
        var s: VTDecompressionSession?
        let rc = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: f,
                                              decoderSpecification: spec as CFDictionary,
                                              imageBufferAttributes: attrs as CFDictionary,
                                              outputCallback: nil, decompressionSessionOut: &s)
        guard rc == noErr, let sess = s else { lastError = "디코더 시작 실패 \(rc)"; needKey(); return false }
        VTSessionSetProperty(sess, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = sess; format = f; sps = a; pps = b; lastError = nil
        os_log("H264 디코더 시작 SPS %{public}@ (고침=%d)", Data(a).hex, spsFix ? 1 : 0)
        return true
    }

    private func present(_ image: CVImageBuffer, fedAt: CFTimeInterval) {
        var fmt: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                           formatDescriptionOut: &fmt) == noErr, let f = fmt else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: image,
                                                       formatDescription: f, sampleTiming: &timing,
                                                       sampleBufferOut: &sb) == noErr, let s = sb else { return }
        if let arr = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let d = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(d, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let r = renderer
        guard let layer = r else { return }
        let ren = layer.sampleBufferRenderer
        if ren.status == .failed { ren.flush() }
        ren.enqueue(s)
        framesRendered += 1
        let ms = (CACurrentMediaTime() - fedAt) * 1000
        latSum += ms; latN += 1
        let now = CACurrentMediaTime()
        if now - latSince > 3, latN > 0 {
            latencyMs = Int(latSum / Double(latN))
            latSum = 0; latN = 0; latSince = now
        }
    }

    /// 시작코드(3/4바이트)로 NAL 을 나눈다(시작코드는 뺀다).
    static func splitNals(_ d: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        var i = 0, prevStart = -1
        let n = d.count
        while i + 3 <= n {
            let is4 = i + 4 <= n && d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 0 && d[i + 3] == 1
            let is3 = !is4 && d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1
            if is4 || is3 {
                if prevStart >= 0 { out.append(Array(d[prevStart..<i])) }
                i += is4 ? 4 : 3
                prevStart = i
            } else { i += 1 }
        }
        if prevStart >= 0 && prevStart <= n { out.append(Array(d[prevStart..<n])) }
        // 다음 NAL 의 4바이트 시작코드 앞 0 이 앞 NAL 꼬리에 붙는 경우는 is4 판정이 먼저라 생기지 않는다
        return out.filter { !$0.isEmpty }
    }
}
