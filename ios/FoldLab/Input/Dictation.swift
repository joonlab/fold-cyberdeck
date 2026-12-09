import Foundation
import Speech
import AVFoundation
import os

enum DictationEngine { case onDevice, network }

/// 받아쓰기 — 말한 걸 맥으로 친다(안드로이드 input/Dictation.kt 의 iOS 판, SFSpeechRecognizer).
///
/// 안드로이드에서 정한 규칙을 그대로 지킨다:
/// - **온디바이스 우선.** `supportsOnDeviceRecognition` 이면 `requiresOnDeviceRecognition` 으로 건다(기기 밖으로 안 나간다).
///   그 언어가 온디바이스에 없거나 실패하면 망 엔진으로 내려가고 버튼에 `망` 이라고 쓴다. 60초 뒤 온디바이스를 다시 노린다.
/// - **문장 단위로 보낸다.** 부분 결과는 폰 아래 초록 띠에만 — 맥에 실시간으로 쓰면 고칠 때마다 ⌫ 를 보내야 한다.
///   SFSpeech 는 세션이 끝날 때까지 isFinal 을 안 주므로, 부분 결과가 **1초 동안 안 바뀌면** 한 마디로 보고 확정·전송한 뒤
///   같은 마이크로 새 요청을 건다(안드로이드의 분절 세션과 같은 효과).
/// - 같은 말이 1.5초 안에 두 번 오면 접는다(세션 끝의 중복 전달).
/// - 끈 뒤에 오는 콜백은 무시한다(세대 번호로 가른다) — 「잘 되는데 오류라고 뜬다」를 막는다.
/// - 언어는 한/영 키를 따른다(ko-KR / en-US). 앱이 배경으로 가면 마이크를 놓는다.
/// - 2분 무음이면 스스로 끈다.
@MainActor
final class Dictation: ObservableObject {
    @Published private(set) var listening = false
    @Published private(set) var partial = ""
    @Published private(set) var message: String?
    @Published private(set) var engine: DictationEngine = .onDevice

    var onSegment: ((String) -> Void)?

    private let audio = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var gen = 0
    private var lang = "ko-KR"
    private var segmentTimer: Timer?
    private var lastHeardAt = Date()
    private var idleTimer: Timer?
    private var lastSent: (String, Date)?
    /// 온디바이스에서 실패한 언어 → 그 시각. 영구로 막지 않는다(60초 뒤 다시 노린다).
    private var onDeviceFailedAt: [String: Date] = [:]
    /// 지금 요청(세대 gen)이 결과를 한 번이라도 냈나 — 냈다면 그 뒤 오류는 «온디바이스가 안 된다»가 아니다
    private var gotResult = false
    /// 탭 콜백(오디오 스레드)이 쓰는 현재 요청
    private let reqLock = NSLock()
    private nonisolated(unsafe) var tapRequest: SFSpeechAudioBufferRecognitionRequest?

    static let segmentSilence: TimeInterval = 1.0
    static let idleStop: TimeInterval = 120
    static let onDeviceRetry: TimeInterval = 60

    func toggle(_ lang: String) { listening ? stop() : start(lang) }

    func start(_ lang: String) {
        self.lang = lang
        message = nil
        SFSpeechRecognizer.requestAuthorization { st in
            Task { @MainActor in
                guard st == .authorized else { self.message = "음성 인식 권한 없음 — 설정에서 허용"; return }
                AVAudioApplication.requestRecordPermission { ok in
                    Task { @MainActor in
                        guard ok else { self.message = "마이크 권한 없음 — 설정에서 허용"; return }
                        self.begin()
                    }
                }
            }
        }
    }

    /// 듣는 도중 한/영을 바꾸면 그 언어로 다시 건다(마이크는 그대로).
    func retarget(_ lang: String) {
        guard lang != self.lang else { return }
        self.lang = lang
        if listening { restartRequest(commit: true) }
    }

    func stop() {
        gen += 1
        listening = false
        partial = ""
        segmentTimer?.invalidate(); idleTimer?.invalidate()
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        reqLock.lock(); tapRequest = nil; reqLock.unlock()
        if audio.isRunning { audio.stop(); audio.inputNode.removeTap(onBus: 0) }
        // 세션은 조정자가 정한다 — 맥 소리를 재생 중이면 .playback 으로 돌려 놓고, 아니면 비활성
        if AudioSessionCoordinator.shared.isRecording { AudioSessionCoordinator.shared.setRecording(false) }
    }

    /// 맥 소리 재생이 켜지거나 꺼지면 세션 카테고리가 바뀌어 마이크 엔진이 멈춘다 → 듣는 중이면 다시 건다.
    private var configObserver: NSObjectProtocol?
    private func watchConfig() {
        guard configObserver == nil else { return }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.listening, !self.audio.isRunning else { return }
                os_log("받아쓰기: 오디오 구성 변경 — 마이크 다시 건다")
                self.installTapAndStart()
            }
        }
    }

    @discardableResult
    private func installTapAndStart() -> Bool {
        let input = audio.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0 else { message = "마이크 입력이 없다"; return false }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buf, _ in
            guard let self else { return }
            self.reqLock.lock(); let r = self.tapRequest; self.reqLock.unlock()
            r?.append(buf)
        }
        audio.prepare()
        do { try audio.start() } catch { message = "마이크 시작 실패: \(error.localizedDescription)"; return false }
        return true
    }

    private func begin() {
        // 카테고리는 조정자가 정한다: 맥 소리를 재생 중이면 .playAndRecord, 아니면 지금까지처럼 .record/.measurement
        AudioSessionCoordinator.shared.setRecording(true)
        watchConfig()
        guard installTapAndStart() else { AudioSessionCoordinator.shared.setRecording(false); return }
        listening = true
        lastHeardAt = Date()
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.listening else { return }
                if Date().timeIntervalSince(self.lastHeardAt) > Self.idleStop { self.message = "2분 무음 — 받아쓰기를 껐다"; self.stop() }
            }
        }
        restartRequest(commit: false)
    }

    private func preferOnDevice(_ r: SFSpeechRecognizer) -> Bool {
        guard r.supportsOnDeviceRecognition else { return false }
        if let t = onDeviceFailedAt[lang], Date().timeIntervalSince(t) < Self.onDeviceRetry { return false }
        return true
    }

    /// 지금 요청을 끝내고(필요하면 들은 말을 확정해 보내고) 새 요청을 건다.
    private func restartRequest(commit: Bool) {
        if commit { commitPartial() }
        gen += 1
        let g = gen
        task?.cancel(); task = nil
        request?.endAudio()
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: lang)), r.isAvailable else {
            message = "\(lang) 음성 인식을 쓸 수 없다"; stop(); return
        }
        recognizer = r
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        req.addsPunctuation = true
        gotResult = false
        let onDevice = preferOnDevice(r)
        req.requiresOnDeviceRecognition = onDevice
        engine = onDevice ? .onDevice : .network
        request = req
        reqLock.lock(); tapRequest = req; reqLock.unlock()
        task = r.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in self?.onResult(g, result, error, onDevice: onDevice) }
        }
    }

    private func onResult(_ g: Int, _ result: SFSpeechRecognitionResult?, _ error: Error?, onDevice: Bool) {
        guard g == gen, listening else { return }   // 끈 뒤·갈아탄 뒤에 온 콜백은 «오류»가 아니다
        if let result {
            gotResult = true
            let text = result.bestTranscription.formattedString
            if text != partial {
                partial = text
                lastHeardAt = Date()
                segmentTimer?.invalidate()
                segmentTimer = Timer.scheduledTimer(withTimeInterval: Self.segmentSilence, repeats: false) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, g == self.gen, self.listening else { return }
                        self.restartRequest(commit: true)
                    }
                }
            }
            if result.isFinal { restartRequest(commit: true) }
            return
        }
        if let error {
            let ns = error as NSError
            os_log("Dictation error %{public}@ %d onDevice=%d", ns.domain, ns.code, onDevice ? 1 : 0)
            if onDevice && Self.isOnDeviceFailure(ns, gotResult: gotResult) {
                // 온디바이스가 진짜 안 됐다 → 그 언어를 잠시 망 엔진으로. 60초 뒤 다시 노린다.
                // 무음 끝(1110)·취소(216/301)·이미 결과를 낸 세션은 정상 종료라 망으로 내리지 않는다(온디바이스 우선).
                onDeviceFailedAt[lang] = Date()
            }
            // 무음으로 끝난 세션(1110 No speech) 등 — 조용히 다시 건다
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, g == self.gen, self.listening else { return }
                self.restartRequest(commit: true)
            }
        }
    }

    /// 온디바이스 엔진이 «못 한다»는 오류인가. 정상 종료로 오는 오류 코드는 빼고 본다.
    /// kAFAssistantErrorDomain: 1110 = No speech detected, 216 = 요청 취소, 301 = 인식 취소, 1101 = 세션 정리 중 연결 끊김(무해).
    nonisolated static func isOnDeviceFailure(_ e: NSError, gotResult: Bool) -> Bool {
        if gotResult { return false }
        let benign: Set<Int> = [1110, 216, 301, 1101]
        if e.domain == "kAFAssistantErrorDomain" && benign.contains(e.code) { return false }
        if e.domain == NSCocoaErrorDomain && e.code == NSUserCancelledError { return false }
        return true
    }

    private func commitPartial() {
        segmentTimer?.invalidate()
        let t = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""
        guard !t.isEmpty else { return }
        if let (s, at) = lastSent, s == t, Date().timeIntervalSince(at) < 1.5 { return }
        lastSent = (t, Date())
        onSegment?(t)
    }
}
