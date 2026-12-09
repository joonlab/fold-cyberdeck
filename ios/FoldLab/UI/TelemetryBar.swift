import SwiftUI

/// 맥 선택 목록 — 열려 있는 동안 2초마다 각 맥에 PING(8바이트)을 쏴 «응답 ms / 응답 없음 / 다른 기기가 보는 중»을 붙인다.
/// 붙어 있는 맥은 쏘지 않고 스트림의 net ms 를 쓴다.
struct ServerMenu: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var stats: StatsStore
    let close: () -> Void
    @State private var rtt: [Int: ProbeResult?] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.servers.enumerated()), id: \.offset) { i, sv in
                let live = i == model.serverIdx && stats.stats.connected
                Button { close(); model.pickServer(i) } label: {
                    HStack(spacing: 8) {
                        Text(i == model.serverIdx ? "✓" : " ").font(mono(13)).foregroundStyle(DeckColors.accent).frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(sv.name).font(.system(size: 14, weight: .bold)).foregroundStyle(DeckColors.text)
                            Text(sv.host).font(mono(9)).foregroundStyle(DeckColors.textDim)
                        }.frame(width: 110, alignment: .leading)
                        mark(i, live: live)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("server:\(sv.name)")
            }
        }
        .padding(.vertical, 6)
        .background(DeckColors.bg)
        .task(id: "\(model.serverIdx)-\(stats.stats.connected)-\(model.token.count)") { await probeLoop() }
    }

    @ViewBuilder private func mark(_ i: Int, live: Bool) -> some View {
        if live {
            Text(verbatim: "● \(stats.stats.netMs)ms").font(mono(11)).foregroundStyle(DeckColors.ok)
        } else if let r = rtt[i] {
            if let r {
                Text(verbatim: r.busy ? "● \(r.ms)ms 사용 중" : "● \(r.ms)ms").font(mono(11)).foregroundStyle(r.busy ? DeckColors.warn : DeckColors.ok)
            } else {
                Text(QAGuard.allows(model.servers[i].host) ? "○ 응답 없음" : "○ QA 차단").font(mono(11)).foregroundStyle(DeckColors.textDim)
            }
        } else {
            Text("…").font(mono(11)).foregroundStyle(DeckColors.textDim)
        }
    }

    private func probeLoop() async {
        guard !model.token.isEmpty else { return }
        while !Task.isCancelled {
            let token = model.token
            let skip = stats.stats.connected ? model.serverIdx : -1
            let list = model.servers
            var out: [Int: ProbeResult?] = [:]
            await withTaskGroup(of: (Int, ProbeResult?).self) { g in
                for (i, s) in list.enumerated() where i != skip {
                    g.addTask { (i, await probeDeck(host: s.host, port: s.port, token: token)) }
                }
                for await (i, r) in g { out[i] = r }
            }
            rtt = out
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}

/// 붙어 있는(붙으려는) 맥 — 탭하면 목록을 펼친다. 상태는 글리프가 아니라 점으로 그린다.
struct ServerTag: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var stats: StatsStore
    var big = false
    @State private var open = QA.menu
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(stats.stats.connected ? DeckColors.ok : DeckColors.textDim).frame(width: big ? 7 : 5, height: big ? 7 : 5)
            Text("\(model.server.name) ▾").font(mono(big ? 12 : 10, .bold)).foregroundStyle(DeckColors.text).lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, big ? 6 : 3)
        .background(RoundedRectangle(cornerRadius: 3).fill(DeckColors.keycap))
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .accessibilityIdentifier("server")
        .popover(isPresented: $open) {
            ServerMenu(model: model, stats: stats) { open = false }
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// 보고 있는 맥 화면. 탭하면 다음 화면으로. 화면이 하나면 아예 안 그린다(죽은 컨트롤을 두지 않는다).
struct DisplayTag: View {
    let name: String
    let onTap: () -> Void
    var big = false
    var body: some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).stroke(DeckColors.text, lineWidth: 1).frame(width: 8, height: 6)
            Text(name).font(mono(big ? 12 : 10, .bold)).foregroundStyle(DeckColors.text).lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.vertical, big ? 6 : 3)
        .background(RoundedRectangle(cornerRadius: 3).fill(DeckColors.keycap))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .accessibilityIdentifier("display")
    }
}

struct ToggleChip: View {
    let chip: ChipSpec
    var big = false
    let action: () -> Void
    var body: some View {
        Text(chip.label).font(mono(big ? 12 : 10, .bold)).lineLimit(1)
            .foregroundStyle(chip.on ? DeckColors.bg : (big ? DeckColors.text : DeckColors.textDim))
            .padding(.horizontal, big ? 9 : 6).padding(.vertical, big ? 6 : 3)
            .frame(minWidth: big ? 44 : 0)
            .background(RoundedRectangle(cornerRadius: big ? 5 : 3).fill(chip.on ? DeckColors.accent : DeckColors.keycap))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .accessibilityIdentifier("chip:" + chip.id)
    }
}

/// 스트림과 키보드 사이의 얇은 텔레메트리 + 토글 행: `T1 0.10Mbps 14fps net 25ms 704x536 UDP (6)`
///
/// 좁은 세로(폭 < 600 — iPhone 세로·iPad Split View)에선 칩이 가로 스크롤 밖으로 밀려 키보드를 여는
/// zone 칩(PAD/KB+PAD)·한/영·END 가 안 보였다. 그래서 좁을 땐 ① 텔레메트리 글을 `fps·net` 만으로 줄이고
/// ② 자주 쓰는 칩(zone·한/영·ABS·TAP·END)을 앞으로 당긴다. 나머지는 여전히 가로로 굴려 닿는다.
struct TelemetryBar: View {
    @ObservedObject var model: DeckModel
    @ObservedObject var stats: StatsStore
    var narrow = false
    var body: some View {
        let s = stats.stats
        HStack(spacing: 0) {
            ServerTag(model: model, stats: stats)
            Spacer().frame(width: 3)
            if let d = model.displayName { DisplayTag(name: d) { model.nextDisplay() }; Spacer().frame(width: 6) }
            else { Spacer().frame(width: 3) }
            let netColor = !s.connected ? DeckColors.bad : (s.netMs > 120 ? DeckColors.warn : DeckColors.ok)
            Text(s.connected ? "T1" : "--").font(mono(9, .bold)).foregroundStyle(netColor)
            Spacer().frame(width: 5)
            Text(narrow ? telemetryShort(s) : telemetry(s) + audioTelemetry(s)).font(mono(9)).foregroundStyle(DeckColors.textDim).lineLimit(1).fixedSize()
            Spacer(minLength: 4)
            // 다 들어가면 오른쪽 끝에 붙이고, 안 들어가면 가로로 굴린다(안드로이드 horizontalScroll).
            ViewThatFits(in: .horizontal) {
                chipRow
                ScrollView(.horizontal, showsIndicators: false) { chipRow }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(Color.black)
    }
}

extension TelemetryBar {
    var chipRow: some View {
        HStack(spacing: 3) { ForEach(narrow ? narrowOrder(model.chips) : model.chips) { c in DeckChip(model: model, chip: c) } }
    }
}

/// 좁은 폭에서 먼저 보일 칩 — 화면 키보드를 여는 zone 이 맨 앞.
let narrowChipFirst = ["zone", "han", "abs", "tap", "end"]
func narrowOrder(_ chips: [ChipSpec]) -> [ChipSpec] {
    let first = narrowChipFirst.compactMap { id in chips.first { $0.id == id } }
    return first + chips.filter { !narrowChipFirst.contains($0.id) }
}

/// 소리를 받는 중이면 `  ♪80ms` (지터 버퍼에 쌓인 양)
func audioTelemetry(_ s: DeckStats) -> String {
    guard let st = s.audioState, st.flags & AudioState.streaming != 0, s.audioPps > 0 else { return "" }
    return "  ♪\(s.audioBufMs)ms"
}

/// 칩 하나 — «snd» 만 메뉴가 달린 SoundChip, 나머지는 ToggleChip.
struct DeckChip: View {
    @ObservedObject var model: DeckModel
    let chip: ChipSpec
    var big = false
    var body: some View {
        if chip.id == "snd" { SoundChip(model: model, chip: chip, big: big) }
        else { ToggleChip(chip: chip, big: big) { model.onChip(chip.id) } }
    }
}

/// 소리 칩 — 지금 적용된 모드(AUDIO_STATE 기준)를 보이고, 탭하면 세 가지 중 고르는 메뉴가 뜬다.
struct SoundChip: View {
    @ObservedObject var model: DeckModel
    let chip: ChipSpec
    var big = false
    @State private var open = false
    var body: some View {
        ToggleChip(chip: chip, big: big) { open = true }
            .popover(isPresented: $open) {
                SoundMenu(model: model) { open = false }.presentationCompactAdaptation(.popover)
            }
    }
}

/// 소리 메뉴(칩 팝오버와 설정 시트가 같이 쓴다).
struct SoundMenu: View {
    @ObservedObject var model: DeckModel
    var close: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("소리 — \(model.server.name)").font(mono(11, .bold)).foregroundStyle(DeckColors.textDim)
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4)
            ForEach([AudioMode.mac, .device, .both], id: \.rawValue) { m in
                Button { model.setAudio(m); close?() } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text(model.audioPref == m ? "✓" : " ").font(mono(13)).foregroundStyle(DeckColors.accent).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.system(size: 14, weight: .bold)).foregroundStyle(DeckColors.text)
                            Text(m.detail).font(.system(size: 11)).foregroundStyle(DeckColors.textDim).fixedSize(horizontal: false, vertical: true)
                            if m == .device, case .supported(canMute: false) = model.audioSupport {
                                Text("⚠️ 이 맥은 출력 음소거를 못 한다").font(.system(size: 11)).foregroundStyle(DeckColors.warn)
                            }
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .disabled(m != .mac && model.audioSupport == .unsupported)
                .accessibilityIdentifier("sound:\(m.rawValue)")
            }
            Text(model.audioStatusText).font(mono(10)).foregroundStyle(DeckColors.textDim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .accessibilityIdentifier("sound:status")
        }
        .frame(width: 300)
        .background(DeckColors.bg)
    }
}

func telemetryShort(_ s: DeckStats) -> String {
    var t = "\(s.fps)fps \(s.netMs)ms"
    if s.lostFragments > 0 { t += " (\(s.lostFragments))" }
    return t
}

func telemetry(_ s: DeckStats) -> String {
    var t = String(format: "%.2fMbps", Double(s.bitrateBps) / 1_000_000) + "  \(s.fps)fps  net \(s.netMs)ms  \(s.streamW)x\(s.streamH)  UDP"
    if s.lostFragments > 0 { t += " (\(s.lostFragments))" }
    return t
}

/// 스트림 우상단 상태 배지: 한/EN + 지금 눌려 있는 모디파이어. 하드웨어 키보드면 «맥 입력기».
struct ModeBadge: View {
    let korean: Bool
    let mods: UInt32
    let macIme: Bool
    var body: some View {
        let active = [(MacFlags.shift, "⇧"), (MacFlags.control, "^"), (MacFlags.option, "opt"), (MacFlags.command, "⌘")]
            .filter { mods & $0.0 != 0 }.map(\.1).joined(separator: " ")
        HStack(spacing: 4) {
            if macIme { pill("⌨ 맥 입력기", on: false) } else { pill(korean ? "한" : "EN", on: korean) }
            if !active.isEmpty { pill(active, on: true) }
        }
        .allowsHitTesting(false)
    }
    private func pill(_ t: String, on: Bool) -> some View {
        Text(t).font(mono(12, .bold)).foregroundStyle(on ? DeckColors.bg : DeckColors.textDim)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(on ? DeckColors.accent : Color(hex: 0x202631, alpha: 0.6)))
    }
}

/// 스트림 위 상태 알약(가로 전체화면용). ⚠️ 탭을 달지 않는다 — 빗나간 탭이 맥 클릭이 된다.
struct TelemetryPill: View {
    @ObservedObject var stats: StatsStore
    let serverName: String
    var body: some View {
        let s = stats.stats
        Text(s.connected ? String(format: "%@ · T1 %.2fMbps %dfps net %dms", serverName, Double(s.bitrateBps) / 1_000_000, s.fps, s.netMs)
                         : "\(serverName) · 연결 안 됨")
            .font(mono(10)).foregroundStyle(s.connected ? DeckColors.textDim : DeckColors.bad).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x0D1117, alpha: 0.7)))
            .allowsHitTesting(false)
    }
}
