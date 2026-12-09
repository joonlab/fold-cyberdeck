import SwiftUI

/// 사이버덱 화면. 배치는 **창의 폭·높이**로 정한다(기기 종류가 아니다 — iPad Split View 도 같은 식으로 맞는다).
///
/// | 창 | 안드로이드 대응 | 배치 |
/// |---|---|---|
/// | 가로(폭 > 높이) | 펼침 가로 | 스트림 전체화면 + 플로팅 독 (높이 < 560 이면 FULL 에서 트랙패드를 뺀다) |
/// | 세로·폭 ≥ 600 (iPad 세로) | 펼침 세로 | 스트림 + 텔레메트리 + 14열 키보드 + 트랙패드, zone 칩 3단 순환 |
/// | 세로·폭 < 600 (iPhone 세로·Split View) | 접힘 커버 | 패드 우선 + 10열 압축 키보드 |
struct ContentView: View {
    @StateObject private var model = DeckModel()
    @Environment(\.scenePhase) private var phase
    @State private var qaFlipped = false

    var body: some View {
        GeometryReader { g in
            let base = CGSize(width: QA.width ?? g.size.width, height: QA.height ?? g.size.height)
            let size = qaFlipped ? CGSize(width: base.height, height: base.width) : base
            // QA 크기가 실제 창보다 크면(세로 기기에서 가로 배치 근사) 줄여서 통째로 보이게 한다 — 스크린샷용
            let fit = min(1, g.size.width / size.width, g.size.height / size.height)
            DeckScreen(model: model, dictation: model.dictation, size: size, safe: g.safeAreaInsets)
                .frame(width: size.width, height: size.height)
                .clipped()
                .scaleEffect(fit, anchor: .topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(DeckColors.bg.ignoresSafeArea())
        .background(KeyCatcher(model: model).frame(width: 0, height: 0))
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(.hidden)
        .onChange(of: phase) { _, p in
            switch p {
            case .background: model.onBackground()
            case .active: model.onForeground()
            default: model.releaseHwMods()
            }
        }
        .sheet(isPresented: $model.showSetup) { TokenSheet(model: model) }
        .task {
            for (i, m) in QA.audioSeq.enumerated() {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                model.setAudio(m)
                print("QAAUDIO \(i + 1) mode=\(m.rawValue) chip=\(model.audioChipLabel)")
            }
        }
        .task {
            guard QA.flip > 0 else { return }
            for i in 0..<QA.flip {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                qaFlipped.toggle()
                print("QAFLIP \(i + 1) flipped=\(qaFlipped) frames=\(model.client.decoder.framesRendered)")
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            print("QAFLIP done frames=\(model.client.decoder.framesRendered) layer=\(model.client.decoder.attachedLayer != nil)")
        }
    }
}

struct DeckScreen: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var dictation: Dictation
    let size: CGSize
    let safe: EdgeInsets

    var landscape: Bool { size.width > size.height }
    var compact: Bool { min(size.width, size.height) < 600 }

    var body: some View {
        Group {
            if landscape {
                ZStack {
                    streamBox(showPill: true)
                    FloatingDock(model: model, stats: model.statsStore, container: size)
                }
            } else {
                portrait
            }
        }
        .onAppear { model.applyLayout(compact: compact) }
        .onChange(of: compact) { _, c in model.applyLayout(compact: c) }
        .onChange(of: model.hwKeyboard) { _, _ in model.applyLayout(compact: compact) }
        .onChange(of: model.hwPointer) { _, _ in model.applyLayout(compact: compact) }
    }

    /// 세로 — 스트림 1 : 키보드 0.62 : 트랙패드 0.36 (좁은 화면은 키보드 0.80 / 트랙패드 0.45, PAD 만이면 0.60)
    private var portrait: some View {
        GeometryReader { g in
            let avail = g.size.height - 22
            let kbW: CGFloat = model.zone == .full ? (compact ? 0.80 : 0.62) : 0
            let padW: CGFloat = model.zone == .off ? 0 : (model.zone == .padOnly ? 0.60 : (compact ? 0.45 : 0.36))
            let unit = avail / (1 + kbW + padW)
            VStack(spacing: 0) {
                streamBox(showPill: false).frame(height: unit)
                TelemetryBar(model: model, stats: model.statsStore, narrow: size.width < 600)
                if model.zone == .full {
                    Group {
                        if compact {
                            CompactKeyboard(korean: model.korean, mods: model.mods, numLayer: model.numLayer, onKey: model.onKey)
                        } else {
                            CyberdeckKeyboard(korean: model.korean, mods: model.mods, onKey: model.onKey)
                        }
                    }.frame(height: unit * kbW)
                }
                if model.zone != .off {
                    TrackpadStrip(model: model, dictation: dictation, compact: compact)
                        .padding(.horizontal, 2).padding(.vertical, 1)
                        .frame(height: unit * padW)
                }
            }
        }
    }

    private func streamBox(showPill: Bool) -> some View {
        ZStack {
            StreamView(model: model)
            VStack {
                HStack(alignment: .top) {
                    if showPill { TelemetryPill(stats: model.statsStore, serverName: model.server.name) }
                    Spacer()
                    ModeBadge(korean: model.korean, mods: model.badgeMods, macIme: model.hwKeyboard)
                }
                Spacer()
                hintBand
            }
            .padding(6)
            if !model.connected { ConnectOverlay(model: model, stats: model.statsStore) }
        }
        .background(Color.black)
        .clipped()
    }

    /// 아래쪽 알림 띠 — 초록 = 받아쓰는 중(아직 안 보낸 말) · 머스타드 = 한글 조합 중 · 빨강 = 알림
    @ViewBuilder private var hintBand: some View {
        let hint: (String, Color)? = !dictation.partial.isEmpty ? (dictation.partial, DeckColors.ok)
            : !model.composing.isEmpty ? (model.composing, DeckColors.accent)
            : dictation.message.map { ($0, DeckColors.bad) }
        if let (t, c) = hint {
            Text(t).font(mono(15, .bold)).foregroundStyle(DeckColors.bg).lineLimit(2)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(c))
                .padding(4)
                .allowsHitTesting(false)
        }
    }
}

struct ConnectOverlay: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var stats: StatsStore
    var body: some View {
        VStack(spacing: 0) {
            Text("사이버덱").font(mono(26, .bold)).foregroundStyle(DeckColors.accent)
            Text("연결 안 됨").font(mono(12)).foregroundStyle(DeckColors.textDim).padding(.top, 4)
            HStack(spacing: 8) {
                ServerTag(model: model, stats: stats, big: true)
                Text(model.server.host).font(mono(11)).foregroundStyle(DeckColors.textDim)
                Button("접속") {
                    model.endedByUser = false
                    if model.token.isEmpty { model.showSetup = true } else { model.connectNow() }
                }
                .buttonStyle(.borderedProminent).tint(DeckColors.accent).foregroundStyle(DeckColors.bg)
                .accessibilityIdentifier("connect")
            }.padding(.top, 18)
            Button("토큰 설정") { model.showSetup = true }.font(.system(size: 12)).padding(.top, 8)
            if !stats.log.isEmpty {
                Text(stats.log).font(mono(10)).foregroundStyle(DeckColors.textDim).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: 0x0D1117, alpha: 0.8))
    }
}

/// deckd 토큰 — 맥의 ~/.config/deckd/token(0600). 실기기는 «클립보드에서 붙여넣기»로 넣는다.
/// 원문은 화면에 보이지 않는다(SecureField · 길이만 표시).
struct TokenSheet: View {
    @ObservedObject var model: DeckModel
    @State private var t = ""
    @State private var note = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("토큰", text: $t).font(mono(13)).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("tokenField")
                    Button("클립보드에서 토큰 붙여넣기") {
                        let s = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if s.isEmpty { note = "클립보드가 비어 있다" } else { t = s; note = "붙여넣음 — \(s.count)자" }
                    }.accessibilityIdentifier("pasteToken")
                    if !note.isEmpty { Text(note).font(mono(11)).foregroundStyle(.secondary) }
                } header: { Text("deckd 토큰") } footer: {
                    Text("맥에서: cat ~/.config/deckd/token  (네 맥 공용)\n대상: \(model.server.name) \(model.server.host):\(String(model.server.port))")
                        .font(mono(10))
                }
                Section {
                    Picker("소리", selection: Binding(get: { model.audioPref }, set: { model.setAudio($0) })) {
                        ForEach([AudioMode.mac, .device, .both], id: \.rawValue) { m in Text(m.title).tag(m) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.audioSupport == .unsupported)
                    .accessibilityIdentifier("soundPicker")
                    Text(model.audioPref.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                } header: { Text("소리 — \(model.server.name) (맥마다 따로 기억)") } footer: {
                    Text(model.audioStatusText).font(mono(10))
                }
            }
            .navigationTitle("토큰 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { model.showSetup = false } }
                ToolbarItem(placement: .confirmationAction) { Button("저장하고 접속") { model.saveToken(t) }.disabled(t.isEmpty) }
            }
        }
        .onAppear { t = model.token; note = model.token.isEmpty ? "" : "저장된 토큰 \(model.token.count)자" }
        .preferredColorScheme(.dark)
    }
}
