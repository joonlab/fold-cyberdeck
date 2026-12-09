import Foundation
import Security

struct DeckServer: Identifiable, Equatable {
    let name: String
    let host: String
    let port: UInt16
    var id: String { host }
}

/// 서버 목록은 소스에 넣지 않는다. 빌드 설정 `DECK_SERVERS` → Info.plist `DeckServers` 로 들어온다
/// (안드로이드의 BuildConfig.DECK_SERVERS 와 같은 형식). README «서버» 절 참고.
let deckServers: [DeckServer] = parseDeckServers(Bundle.main.object(forInfoDictionaryKey: "DeckServers") as? String ?? "")

/// `이름@호스트:포트,이름@호스트:포트` 를 읽는다. 포트를 생략하면 8790.
/// 비어 있거나 전부 잘못됐으면 자리표시자 하나를 돌려준다(앱은 뜨고, 접속만 실패한다). 안드로이드 parseDeckServers 와 같다.
func parseDeckServers(_ spec: String) -> [DeckServer] {
    let list: [DeckServer] = spec.split(separator: ",").compactMap { raw in
        let item = raw.trimmingCharacters(in: .whitespaces)
        if item.isEmpty { return nil }
        let at = item.firstIndex(of: "@")
        let name = at.map { item[..<$0].trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        let addr = at.map { String(item[item.index(after: $0)...]).trimmingCharacters(in: .whitespaces) } ?? item
        var host = addr
        var port: UInt16 = 8790
        if let colon = addr.lastIndex(of: ":"), colon > addr.startIndex {
            host = String(addr[..<colon])
            port = UInt16(addr[addr.index(after: colon)...]) ?? 8790
        }
        return host.isEmpty ? nil : DeckServer(name: name, host: host, port: port)
    }
    return list.isEmpty ? [DeckServer(name: "Mac", host: "my-mac.local", port: 8790)] : list
}

/// 토큰 보관. 정본은 Keychain. UserDefaults `token` 에 값이 있으면(시뮬레이터 QA 의 `simctl spawn … defaults write`)
/// 한 번 Keychain 으로 옮기고 UserDefaults 에서는 지운다 — 평문으로 남겨 두지 않는다.
enum TokenStore {
    private static let service = "kr.joonlab.foldlab.deckd"
    private static let account = "token"

    static func load() -> String {
        if let migrated = UserDefaults.standard.string(forKey: "token"), !migrated.isEmpty {
            save(migrated)
            UserDefaults.standard.removeObject(forKey: "token")
            return migrated
        }
        var q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                  kSecAttrAccount: account, kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return "" }
        q.removeAll()
        return String(decoding: d, as: UTF8.self)
    }

    static func save(_ token: String) {
        let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(base as CFDictionary)
        guard !token.isEmpty else { return }
        var add = base
        add[kSecValueData] = Data(token.utf8)
        add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// DEBUG QA 실행 인자(`-qaWidth 507` 처럼). 릴리스에는 아무 효과가 없다.
enum QA {
    #if DEBUG
    static let d = UserDefaults.standard
    static var width: CGFloat? { let v = d.double(forKey: "qaWidth"); return v > 0 ? v : nil }
    static var height: CGFloat? { let v = d.double(forKey: "qaHeight"); return v > 0 ? v : nil }
    static var server: Int? { d.object(forKey: "qaServer") != nil ? d.integer(forKey: "qaServer") : nil }
    static var zone: String? { d.string(forKey: "qaZone") }
    static var dock: String? { d.string(forKey: "qaDock") }
    static var hwKeyboard: Bool? { d.object(forKey: "qaHwKeyboard") != nil ? d.bool(forKey: "qaHwKeyboard") : nil }
    static var hwPointer: Bool? { d.object(forKey: "qaHwPointer") != nil ? d.bool(forKey: "qaHwPointer") : nil }
    static var numLayer: Bool { d.bool(forKey: "qaNumLayer") }
    static var korean: Bool { d.bool(forKey: "qaKorean") }
    static var menu: Bool { d.bool(forKey: "qaMenu") }
    static var setup: Bool { d.bool(forKey: "qaSetup") }
    static var noConnect: Bool { d.bool(forKey: "qaNoConnect") }
    /// `-qaFlip N` — 접속 뒤 4초마다 qaWidth↔qaHeight 를 바꿔 세로↔가로 배치 전환을 N번 흉내 낸다(스트림 뷰 재생성 확인용)
    static var flip: Int { d.integer(forKey: "qaFlip") }
    /// `-qaPort 8797` — 고른 맥의 포트를 바꾼다(다른 포트로 띄운 임시 deckd 시험용)
    static var port: UInt16? { let v = d.integer(forKey: "qaPort"); return v > 0 && v < 65536 ? UInt16(v) : nil }
    /// `-qaAudio 0|1|2` — 처음 소리 모드(저장하지 않는다)
    static var audio: AudioMode? { d.object(forKey: "qaAudio") != nil ? AudioMode(rawValue: UInt8(clamping: d.integer(forKey: "qaAudio"))) : nil }
    /// `-qaAudioSeq "2,0,2"` — 8초마다 소리 모드를 차례로 바꾼다(실행 중 전환 시험). 콘솔에 `QAAUDIO i mode=`
    static var audioSeq: [AudioMode] { (d.string(forKey: "qaAudioSeq") ?? "").split(separator: ",").compactMap { UInt8($0.trimmingCharacters(in: .whitespaces)).flatMap(AudioMode.init(rawValue:)) } }
    #else
    static let audioSeq: [AudioMode] = []
    static let width: CGFloat? = nil, height: CGFloat? = nil, server: Int? = nil
    static let zone: String? = nil, dock: String? = nil, hwKeyboard: Bool? = nil, hwPointer: Bool? = nil
    static let numLayer = false, korean = false, menu = false, setup = false, noConnect = false
    static let flip = 0
    static let port: UInt16? = nil
    static let audio: AudioMode? = nil
    #endif
}
