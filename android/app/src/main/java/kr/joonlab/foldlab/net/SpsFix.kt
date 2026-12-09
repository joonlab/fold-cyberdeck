package kr.joonlab.foldlab.net

/**
 * H.264 SPS 에 «재정렬 없음»(VUI bitstream_restriction: max_num_reorder_frames=0)을 써 넣는다.
 *
 * 🚨 왜 — 맥 VideoToolbox SPS 에는 VUI 가 없다. 그러면 디코더는 표준대로 «최대 DPB 장수만큼
 *    순서가 바뀔 수 있다»고 보고 그만큼 출력을 쌓아 둔다. 폴드8 `c2.qti.avc.decoder` 는 KEY_LOW_LATENCY 도,
 *    퀄컴 저지연 키도 안 먹어서(FEATURE_LowLatency=false) **레벨 5.0 · 2048x1330 = DPB 10장 ≈ 340ms** 를
 *    늘 늦게 그렸다(2026-10-12 실측: 디코드→화면 평균 340ms). 우리 인코더는 B 프레임을 안 쓰므로
 *    (AllowFrameReordering=false) «재정렬 0» 은 사실이다 — 거짓말이 아니라 빠진 신고를 채우는 것.
 *
 * VUI 가 이미 있거나 모르는 형식(스케일링 행렬·poc_type 1 등)이면 손대지 않고 원본을 돌려준다.
 */
object SpsFix {

    /** Annex-B 액세스 유닛 안의 SPS NAL 을 고쳐 쓴 새 AU. 고칠 게 없으면 원본 그대로. */
    fun patchAu(au: ByteArray): ByteArray {
        var i = 0
        while (i + 4 <= au.size) {
            val sc = when {
                au[i] == 0.toByte() && au[i + 1] == 0.toByte() && au[i + 2] == 1.toByte() -> 3
                i + 4 <= au.size && au[i] == 0.toByte() && au[i + 1] == 0.toByte() && au[i + 2] == 0.toByte() && au[i + 3] == 1.toByte() -> 4
                else -> 0
            }
            if (sc == 0) { i++; continue }
            val start = i + sc
            if (start < au.size && (au[start].toInt() and 0x1f) == 7) {
                var end = start + 1
                while (end + 3 <= au.size && !(au[end] == 0.toByte() && au[end + 1] == 0.toByte() &&
                            (au[end + 2] == 1.toByte() || (end + 3 < au.size && au[end + 2] == 0.toByte() && au[end + 3] == 1.toByte())))) end++
                if (end + 3 > au.size) end = au.size
                val fixed = patchNal(au.copyOfRange(start, end)) ?: return au
                return au.copyOfRange(0, start) + fixed + au.copyOfRange(end, au.size)
            }
            i = start
        }
        return au
    }

    /** 시작코드를 포함한 SPS(csd-0) 를 고친다. */
    fun patchCsd(sps: ByteArray): ByteArray {
        val sc = if (sps.size > 4 && sps[2] == 1.toByte()) 3 else 4
        val fixed = patchNal(sps.copyOfRange(sc, sps.size)) ?: return sps
        return sps.copyOfRange(0, sc) + fixed
    }

    /** NAL 헤더부터 시작하는 SPS NAL → 고친 NAL. 못 고치면 null. */
    fun patchNal(nal: ByteArray): ByteArray? = runCatching {
        val rbsp = unescape(nal, 1)
        val r = BitReader(rbsp)
        val w = BitWriter()
        fun u(n: Int) = r.u(n).also { w.u(n, it) }
        fun ue() = r.ue().also { w.ue(it) }

        val profile = u(8); u(8); u(8)          // profile_idc · constraint · level_idc
        ue()                                     // seq_parameter_set_id
        if (profile in setOf(100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135)) {
            if (ue() == 3) u(1)                  // chroma_format_idc · separate_colour_plane
            ue(); ue(); u(1)                     // bit_depth_luma/chroma · qpprime_y_zero
            if (u(1) == 1) return null           // seq_scaling_matrix_present — 안 다룬다
        }
        ue()                                     // log2_max_frame_num_minus4
        when (ue()) {                            // pic_order_cnt_type
            0 -> ue()
            1 -> return null
        }
        val maxRefFrames = ue()
        u(1)                                     // gaps_in_frame_num_allowed
        ue(); ue()                               // pic_width_in_mbs · pic_height_in_map_units
        if (u(1) == 0) u(1)                      // frame_mbs_only · mb_adaptive
        u(1)                                     // direct_8x8_inference
        if (u(1) == 1) { ue(); ue(); ue(); ue() } // frame_cropping
        if (r.u(1) == 1) return null             // vui 가 이미 있다 — 손대지 않는다

        w.u(1, 1)                                // vui_parameters_present_flag
        w.u(1, 0); w.u(1, 0); w.u(1, 0); w.u(1, 0) // aspect · overscan · video_signal · chroma_loc
        w.u(1, 0); w.u(1, 0); w.u(1, 0); w.u(1, 0) // timing · nal_hrd · vcl_hrd · pic_struct
        w.u(1, 1)                                // bitstream_restriction_flag
        w.u(1, 1)                                // motion_vectors_over_pic_boundaries
        w.ue(2); w.ue(1)                         // max_bytes_per_pic_denom · max_bits_per_mb_denom (기본값)
        w.ue(16); w.ue(16)                       // log2_max_mv_length_h/v (기본값)
        w.ue(0)                                  // ★ max_num_reorder_frames = 0
        w.ue(maxOf(1, maxRefFrames))             // max_dec_frame_buffering
        w.u(1, 1)                                // rbsp_stop_one_bit
        byteArrayOf(nal[0]) + escape(w.bytes())
    }.getOrNull()

    // ── RBSP ↔ NAL (emulation prevention 0x000003)
    private fun unescape(b: ByteArray, from: Int): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var zeros = 0
        for (i in from until b.size) {
            val v = b[i].toInt() and 0xff
            if (zeros >= 2 && v == 3) { zeros = 0; continue }
            out.write(v); zeros = if (v == 0) zeros + 1 else 0
        }
        return out.toByteArray()
    }

    private fun escape(b: ByteArray): ByteArray {
        val out = java.io.ByteArrayOutputStream()
        var zeros = 0
        for (x in b) {
            val v = x.toInt() and 0xff
            if (zeros >= 2 && v <= 3) { out.write(3); zeros = 0 }
            out.write(v); zeros = if (v == 0) zeros + 1 else 0
        }
        return out.toByteArray()
    }

    private class BitReader(val d: ByteArray) {
        var pos = 0
        fun bit(): Int { val v = (d[pos ushr 3].toInt() ushr (7 - (pos and 7))) and 1; pos++; return v }
        fun u(n: Int): Int { var v = 0; repeat(n) { v = (v shl 1) or bit() }; return v }
        fun ue(): Int { var z = 0; while (bit() == 0) z++; return (1 shl z) - 1 + u(z) }
    }

    private class BitWriter {
        private val out = java.io.ByteArrayOutputStream()
        private var cur = 0; private var n = 0
        fun bit(b: Int) { cur = (cur shl 1) or (b and 1); n++; if (n == 8) { out.write(cur); cur = 0; n = 0 } }
        fun u(bits: Int, v: Int) { for (i in bits - 1 downTo 0) bit((v ushr i) and 1) }
        fun ue(v: Int) { val x = v + 1; val len = 32 - Integer.numberOfLeadingZeros(x); repeat(len - 1) { bit(0) }; u(len, x) }
        /** 바이트 경계까지 0 으로 채운다(stop bit 는 호출자가 이미 썼다). */
        fun bytes(): ByteArray { while (n != 0) bit(0); return out.toByteArray() }
    }
}
