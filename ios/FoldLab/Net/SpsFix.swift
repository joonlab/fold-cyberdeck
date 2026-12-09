import Foundation

/// H.264 SPS 에 «재정렬 없음»(VUI bitstream_restriction: max_num_reorder_frames=0)을 써 넣는다.
/// 안드로이드 net/SpsFix.kt 를 그대로 옮겼다.
///
/// 왜 — 맥 VideoToolbox SPS 에는 VUI 가 없다. 그러면 디코더는 표준대로 «최대 DPB 장수만큼 순서가 바뀔 수 있다»고 보고
/// 그만큼 출력을 쌓아 둔다(폴드8 실측 340ms). deckd 인코더는 B 프레임을 안 쓰므로(AllowFrameReordering=false)
/// «재정렬 0» 은 사실이다. iOS VideoToolbox 에서도 같은 SPS 를 넘기면 출력 지연 판단이 같아지게 한다.
/// VUI 가 이미 있거나 모르는 형식(스케일링 행렬·poc_type 1 등)이면 손대지 않고 원본을 돌려준다.
enum SpsFix {

    /// Annex-B 액세스 유닛 안의 SPS NAL 을 고쳐 쓴 새 AU. 고칠 게 없으면 원본 그대로.
    static func patchAu(_ au: [UInt8]) -> [UInt8] {
        var i = 0
        while i + 4 <= au.count {
            let sc: Int
            if au[i] == 0, au[i + 1] == 0, au[i + 2] == 1 { sc = 3 }
            else if au[i] == 0, au[i + 1] == 0, au[i + 2] == 0, au[i + 3] == 1 { sc = 4 }
            else { sc = 0 }
            if sc == 0 { i += 1; continue }
            let start = i + sc
            if start < au.count, au[start] & 0x1f == 7 {
                var end = start + 1
                while end + 3 <= au.count &&
                        !(au[end] == 0 && au[end + 1] == 0 &&
                          (au[end + 2] == 1 || (end + 3 < au.count && au[end + 2] == 0 && au[end + 3] == 1))) {
                    end += 1
                }
                if end + 3 > au.count { end = au.count }
                guard let fixed = patchNal(Array(au[start..<end])) else { return au }
                return Array(au[0..<start]) + fixed + Array(au[end...])
            }
            i = start
        }
        return au
    }

    /// NAL 헤더부터 시작하는 SPS NAL → 고친 NAL. 못 고치면 nil.
    static func patchNal(_ nal: [UInt8]) -> [UInt8]? {
        guard nal.count > 4 else { return nil }
        let rbsp = unescape(nal, from: 1)
        var r = BitReader(d: rbsp)
        var w = BitWriter()
        func u(_ n: Int) throws -> Int { let v = try r.u(n); w.u(n, v); return v }
        func ue() throws -> Int { let v = try r.ue(); w.ue(v); return v }
        var maxRefFrames = 1
        do {
            let profile = try u(8); _ = try u(8); _ = try u(8)     // profile_idc · constraint · level_idc
            _ = try ue()                                            // seq_parameter_set_id
            if [100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135].contains(profile) {
                if try ue() == 3 { _ = try u(1) }                   // chroma_format_idc · separate_colour_plane
                _ = try ue(); _ = try ue(); _ = try u(1)            // bit_depth_luma/chroma · qpprime_y_zero
                if try u(1) == 1 { return nil }                     // seq_scaling_matrix_present — 안 다룬다
            }
            _ = try ue()                                            // log2_max_frame_num_minus4
            switch try ue() {                                       // pic_order_cnt_type
            case 0: _ = try ue()
            case 1: return nil
            default: break
            }
            maxRefFrames = try ue()
            _ = try u(1)                                            // gaps_in_frame_num_allowed
            _ = try ue(); _ = try ue()                              // pic_width_in_mbs · pic_height_in_map_units
            if try u(1) == 0 { _ = try u(1) }                       // frame_mbs_only · mb_adaptive
            _ = try u(1)                                            // direct_8x8_inference
            if try u(1) == 1 { _ = try ue(); _ = try ue(); _ = try ue(); _ = try ue() } // frame_cropping
            if try r.u(1) == 1 { return nil }                       // vui 가 이미 있다 — 손대지 않는다
        } catch { return nil }

        w.u(1, 1)                                                   // vui_parameters_present_flag
        w.u(1, 0); w.u(1, 0); w.u(1, 0); w.u(1, 0)                  // aspect · overscan · video_signal · chroma_loc
        w.u(1, 0); w.u(1, 0); w.u(1, 0); w.u(1, 0)                  // timing · nal_hrd · vcl_hrd · pic_struct
        w.u(1, 1)                                                   // bitstream_restriction_flag
        w.u(1, 1)                                                   // motion_vectors_over_pic_boundaries
        w.ue(2); w.ue(1)                                            // max_bytes_per_pic_denom · max_bits_per_mb_denom
        w.ue(16); w.ue(16)                                          // log2_max_mv_length_h/v
        w.ue(0)                                                     // ★ max_num_reorder_frames = 0
        w.ue(max(1, maxRefFrames))                                  // max_dec_frame_buffering
        w.u(1, 1)                                                   // rbsp_stop_one_bit
        return [nal[0]] + escape(w.bytes())
    }

    // ── RBSP ↔ NAL (emulation prevention 0x000003)
    static func unescape(_ b: [UInt8], from: Int) -> [UInt8] {
        var out: [UInt8] = []; out.reserveCapacity(b.count)
        var zeros = 0
        for i in from..<b.count {
            let v = b[i]
            if zeros >= 2 && v == 3 { zeros = 0; continue }
            out.append(v); zeros = v == 0 ? zeros + 1 : 0
        }
        return out
    }

    static func escape(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []; out.reserveCapacity(b.count + 4)
        var zeros = 0
        for v in b {
            if zeros >= 2 && v <= 3 { out.append(3); zeros = 0 }
            out.append(v); zeros = v == 0 ? zeros + 1 : 0
        }
        return out
    }

    struct EOS: Error {}

    struct BitReader {
        let d: [UInt8]
        var pos = 0
        mutating func bit() throws -> Int {
            guard pos >> 3 < d.count else { throw EOS() }
            let v = (Int(d[pos >> 3]) >> (7 - (pos & 7))) & 1; pos += 1; return v
        }
        mutating func u(_ n: Int) throws -> Int { var v = 0; for _ in 0..<n { v = (v << 1) | (try bit()) }; return v }
        mutating func ue() throws -> Int {
            var z = 0
            while try bit() == 0 { z += 1; if z > 31 { throw EOS() } }
            return (1 << z) - 1 + (try u(z))
        }
    }

    struct BitWriter {
        private var out: [UInt8] = []
        private var cur = 0, n = 0
        mutating func bit(_ b: Int) { cur = (cur << 1) | (b & 1); n += 1; if n == 8 { out.append(UInt8(cur)); cur = 0; n = 0 } }
        mutating func u(_ bits: Int, _ v: Int) { var i = bits - 1; while i >= 0 { bit((v >> i) & 1); i -= 1 } }
        mutating func ue(_ v: Int) {
            let x = v + 1
            let len = Int.bitWidth - x.leadingZeroBitCount
            for _ in 0..<(len - 1) { bit(0) }
            u(len, x)
        }
        /// 바이트 경계까지 0 으로 채운다(stop bit 는 호출자가 이미 썼다).
        mutating func bytes() -> [UInt8] { while n != 0 { bit(0) }; return out }
    }
}
