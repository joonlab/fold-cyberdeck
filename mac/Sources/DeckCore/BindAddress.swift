/// deckd 가 어느 주소에 소켓을 열지 정한다.
///
/// 기본값은 Tailscale 주소다. Tailscale 주소로 인정하는 것은 **utun 인터페이스에 붙은 100.64.0.0/10** 뿐이다.
/// 같은 대역이라도 utun 이 아닌 인터페이스(휴대폰 핫스팟·통신사 CGNAT 가 en0 에 주는 주소 등)는
/// Tailscale 이 아니므로 고르지 않는다. 그런 주소에 열면 핫스팟 망의 다른 기기가 평문 UDP 를 볼 수 있다.
/// 찾지 못하면 127.0.0.1 로 연다.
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

    /// CGNAT 대역 100.64.0.0/10 인가. Tailscale 도 이 대역을 쓰지만 통신사·핫스팟도 쓴다 —
    /// 이것만으로 Tailscale 이라고 판단하지 않는다([isTailscale(_:)] 를 쓴다).
    public static func isCGNAT(_ ip: String) -> Bool {
        guard let v = parseIPv4(ip) else { return false }
        return v & 0xFFC0_0000 == 0x6440_0000
    }

    /// Tailscale 주소로 인정하는가: utun 인터페이스이고 주소가 100.64.0.0/10.
    public static func isTailscale(_ i: Interface) -> Bool {
        i.name.hasPrefix("utun") && isCGNAT(i.ipv4)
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
        // utun 에 붙은 100.64/10 만 Tailscale 로 본다. 다른 인터페이스의 같은 대역은 고르지 않는다.
        if let pick = interfaces.first(where: isTailscale) {
            return Decision(address: pick.ipv4, source: .tailscale, warnings: [])
        }
        var warnings = [
            "⚠️ Tailscale 주소(utun 의 100.64.0.0/10)를 찾지 못해 127.0.0.1 로 연다 — 이 맥 밖에서는 접속할 수 없다.",
            "   Tailscale 을 켠 뒤 다시 띄우거나, 주소를 --bind <ip> 로 직접 준다.",
        ]
        let others = interfaces.filter { isCGNAT($0.ipv4) }
        if !others.isEmpty {
            let list = others.map { "\($0.name) \($0.ipv4)" }.joined(separator: ", ")
            warnings.append("   100.64.0.0/10 주소가 있지만 utun 이 아니라 Tailscale 로 보지 않았다: \(list)")
        }
        return Decision(address: loopback, source: .loopbackFallback, warnings: warnings)
    }
}
