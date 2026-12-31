import Foundation

/// 폰 트랙패드의 접촉(손가락 수·위치)을 이 맥에서 도는 트랙패드 조작판 앱에 넘긴다.
/// 같은 맥 안에서만 쓰는 UDP(127.0.0.1) 한 방향 전송이다. 받는 쪽이 없으면 그냥 버려진다.
final class TouchForwarder {
    static let shared = TouchForwarder()
    static let port: UInt16 = 47811

    private let fd: Int32
    private var addr: sockaddr_in

    private init() {
        fd = socket(AF_INET, SOCK_DGRAM, 0)
        addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = TouchForwarder.port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    }

    func send(count: UInt8, x: UInt16, y: UInt16, aspect: UInt16) {
        guard fd >= 0 else { return }
        // "JPT1" + count + x + y + aspect (큰 끝)
        var bytes: [UInt8] = [0x4A, 0x50, 0x54, 0x31, count]
        for v in [x, y, aspect] { bytes.append(UInt8(v >> 8)); bytes.append(UInt8(v & 0xFF)) }
        var a = addr
        _ = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }
}
