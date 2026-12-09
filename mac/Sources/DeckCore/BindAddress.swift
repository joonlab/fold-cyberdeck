/// deckd 가 어느 주소에 소켓을 열지 정한다.
///
/// 기본값은 Tailscale 주소(100.64.0.0/10)다. 찾지 못하면 127.0.0.1 로 연다.
/// 모든 인터페이스(0.0.0.0)로 여는 것은 `--bind 0.0.0.0` 을 직접 준 경우뿐이고, 그때는 경고를 낸다.
/// UDP 는 평문이라 0.0.0.0 으로 열면 같은 망의 누구나 패킷을 볼 수 있다(README «보안 모델»).
public enum BindAddress {
    public struct Interface: Equatable, Sendable {
        public let name: String
        public let ipv4: String
        public init(name: String, ipv4: String) { self.name = name; self.ipv4 = ipv4 }
    }

    public struct Decision: Equatable, Sendable {
        public enum Source: Equatable, Sendable { case explicit, tailscale, loopbackFallback }
        public let address: String
        public let source: Source
        /// 기동 로그에 그대로 찍을 경고 줄. 비어 있으면 경고 없음.
        public let warnings: [String]
    }

    public static let loopback = "127.0.0.1"
    public static let any = "0.0.0.0"

    /// 점 표기 IPv4 를 32비트 정수로. 형식이 틀리면 nil.
    public static func parseIPv4(_ s: String) -> UInt32? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var v: UInt32 = 0
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy(\.isNumber), let n = UInt32(p), n <= 255 else { return nil }
            v = v << 8 | n
        }
        return v
    }

    /// Tailscale 이 주는 CGNAT 대역 100.64.0.0/10 인가.
    public static func isTailscale(_ ip: String) -> Bool {
        guard let v = parseIPv4(ip) else { return false }
        return v & 0xFFC0_0000 == 0x6440_0000
    }

    /// - Parameters:
    ///   - explicit: `--bind` 로 받은 값. 없으면 nil.
    ///   - interfaces: 지금 올라와 있는 IPv4 인터페이스 목록(getifaddrs 순서).
    public static func decide(explicit: String?, interfaces: [Interface]) -> Decision {
        if let e = explicit {
            if e == any {
                return Decision(address: e, source: .explicit, warnings: [
                    "⚠️ --bind 0.0.0.0 — 모든 인터페이스에서 받는다. 영상·입력은 UDP 평문이라",
                    "   같은 망의 누구나 패킷을 볼 수 있고, 토큰을 아는 쪽은 맥을 조작할 수 있다.",
                    "   믿을 수 있는 망에서만 쓰고, 평소에는 Tailscale 주소로 연다(README «보안 모델»).",
                ])
            }
            return Decision(address: e, source: .explicit, warnings: [])
        }
        // utun 계열에 붙은 100.64/10 을 먼저 고르고, 없으면 이름과 상관없이 그 대역의 첫 주소.
        let ts = interfaces.filter { isTailscale($0.ipv4) }
        if let pick = ts.first(where: { $0.name.hasPrefix("utun") }) ?? ts.first {
            return Decision(address: pick.ipv4, source: .tailscale, warnings: [])
        }
        return Decision(address: loopback, source: .loopbackFallback, warnings: [
            "⚠️ Tailscale 주소(100.64.0.0/10)를 찾지 못해 127.0.0.1 로 연다 — 이 맥 밖에서는 접속할 수 없다.",
            "   Tailscale 을 켠 뒤 다시 띄우거나, 주소를 --bind <ip> 로 직접 준다.",
        ])
    }
}
