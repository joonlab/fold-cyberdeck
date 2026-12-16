package kr.joonlab.foldlab.net

import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer

/**
 * Annex-B H.264 액세스 유닛을 받아 Surface 에 그린다.
 *
 * 키프레임이 오기 전에는 시작하지 않는다 — SPS/PPS 없이 configure 하면
 * 에러 없이 «검은 화면»이 되고, 원인을 화면 밖에서 찾게 된다.
 */
class H264Decoder(private val onNeedKeyframe: () -> Unit) {

    /**
     * 🚨 이 클래스는 **두 스레드가 동시에** 부른다 — 그래서 전부 이 락 아래에서만 코덱을 만진다.
     *
     * - `feed` : 수신 스레드(DeckClient.recvLoop)
     * - `attachSurface`·`setSize`·`release` : **메인 스레드**
     *   (`MainActivity` 의 `SurfaceHolder.Callback` — 접거나 펴면 창이 바뀌어 터진다)
     *
     * 락이 없던 동안 실기에서 이렇게 났다(2026-09-23):
     * `IllegalStateException: Invalid to call during stop()` @ `drain` / `codec is released already`.
     * `feed` 의 catch 가 삼켜서 자가복구처럼 보였지만 실체는 **use-after-release** 다.
     *
     * 덤으로 `surfaceDestroyed` 의 계약도 이 락이 지켜 준다 — 콜백이 돌아가기 전에
     * 그 서피스를 더는 안 쓰고 있어야 하는데, 전에는 수신 스레드가 계속 그리고 있었다.
     *
     * 락을 쥐는 최대 시간은 `dequeueInputBuffer` 타임아웃(8ms) + configure(수십 ms) 수준이라
     * 메인 스레드가 그만큼 기다린다. 접기/펴기는 잦지 않으므로 그 값을 치를 만하다.
     */
    private val lock = Any()

    private var codec: MediaCodec? = null
    private var surface: Surface? = null
    private var width = 0
    private var height = 0
    private var started = false
    private val info = MediaCodec.BufferInfo()
    @Volatile var framesRendered = 0L; private set
    @Volatile var lastError: String? = null; private set

    /**
     * 🚨 출력은 **따로 돌아야 한다.** 전에는 `feed` 직후 `dequeueOutputBuffer(0)` 를 한 번만 불렀다.
     *    디코딩엔 몇 ms 가 걸리니 방금 넣은 프레임은 대개 아직이고, 그 프레임은 **다음 프레임이 올 때** 나갔다.
     *    맥 캡처는 화면이 바뀔 때만 프레임을 보내므로, 글자 하나 치고 멈추면 그 글자가 디코더에 갇혀 있다가
     *    **다음 입력 때 같이** 나왔다 — 「뚝뚝 끊긴다」의 한 원인(2026-10-12).
     *    → 2ms 마다 완성된 출력을 내보내는 스레드. 락은 짧게(타임아웃 0)만 쥔다.
     */
    @Volatile var outputPoller = true
    /** 비교 측정용: `adb shell setprop debug.deck.spsfix 0` 이면 SPS 를 안 고친다(새 디코더부터). */
    private val spsFix get() = sysprop("debug.deck.spsfix") != "0"
    private var poller: Thread? = null

    private fun ensurePoller() {
        if (poller != null) return
        poller = Thread({
            var tick = 0
            while (true) {
                // 비교 측정용 스위치: `adb shell setprop debug.deck.poll 0` 이면 옛 동작(출력 스레드 끔)
                if (tick++ % 500 == 0) outputPoller = sysprop("debug.deck.poll") != "0"
                try {
                    if (outputPoller) synchronized(lock) { val c = codec; if (started && c != null) drain(c) }
                    Thread.sleep(2)
                } catch (_: InterruptedException) { return@Thread
                } catch (e: IllegalStateException) { /* 코덱이 바뀌는 순간 — 다음 바퀴에 */ }
            }
        }, "deck-decoder-out").apply { isDaemon = true; start() }
    }

    private fun sysprop(k: String): String = runCatching {
        Class.forName("android.os.SystemProperties").getMethod("get", String::class.java).invoke(null, k) as String
    }.getOrDefault("")

    // 측정 — 디코더에 넣은 때(presentationTime = 넣은 시각)부터 화면에 낸 때까지
    private var latSumUs = 0L; private var latMaxUs = 0L; private var latN = 0
    /** 마지막으로 넣은 시각(µs) — «다음 프레임이 들어와야 나왔다»를 가려낸다 */
    @Volatile private var lastFeedUs = 0L
    private var heldN = 0
    private var latSince = System.nanoTime()
    private fun noteLatency(us: Long) {
        latSumUs += us; latN++; if (us > latMaxUs) latMaxUs = us
        // 50ms 넘게 걸렸는데 방금(5ms 안) 다른 프레임이 들어왔다 → 다음 입력에 밀려 나온 것
        if (us > 50_000 && System.nanoTime() / 1000 - lastFeedUs < 5_000) heldN++
        val now = System.nanoTime()
        if (now - latSince > 3_000_000_000L && latN > 0) {
            Log.i("DeckLat", "디코드→화면 평균 ${latSumUs / latN / 1000}ms 최대 ${latMaxUs / 1000}ms (${latN}장/3초, 다음입력에밀림 ${heldN})")
            latSumUs = 0; latMaxUs = 0; latN = 0; heldN = 0; latSince = now
        }
    }

    fun attachSurface(s: Surface?) = synchronized(lock) {
        if (surface === s) return@synchronized
        surface = s
        restart()
    }

    fun setSize(w: Int, h: Int) = synchronized(lock) {
        if (w == width && h == height) return@synchronized
        width = w; height = h
        restart()
    }

    private fun restart() {
        release()
        if (surface != null && width > 0 && height > 0) onNeedKeyframe()
    }

    /** @param au 하나의 액세스 유닛(Annex-B, 키프레임이면 앞에 SPS/PPS 포함) */
    fun feed(auIn: ByteArray, isKeyframe: Boolean) = synchronized(lock) {
        // 키프레임 앞의 SPS 에 «재정렬 없음»을 써 넣는다 — 안 하면 디코더가 10장(≈340ms)을 쌓아 둔다(SpsFix)
        val au = if (isKeyframe && spsFix) SpsFix.patchAu(auIn) else auIn
        val s = surface ?: return@synchronized
        if (width <= 0 || height <= 0) return@synchronized

        if (!started) {
            if (!isKeyframe) { onNeedKeyframe(); return@synchronized }
            val (sps, pps) = extractParameterSets(au)
                ?: run { onNeedKeyframe(); return@synchronized }
            try {
                val fmt = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
                fmt.setByteBuffer("csd-0", ByteBuffer.wrap(sps))
                fmt.setByteBuffer("csd-1", ByteBuffer.wrap(pps))
                // 지연을 프레임 단위로 쌓지 않게 — 원격 조작에서는 화질보다 지연이 먼저다.
                fmt.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
                fmt.setInteger(MediaFormat.KEY_PRIORITY, 0)
                val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
                val ll = runCatching { c.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
                    .isFeatureSupported(android.media.MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency) }.getOrNull()
                Log.i("DeckLat", "SPS ${sps.joinToString("") { "%02x".format(it) }} (고침=$spsFix)")
                Log.i("DeckLat", "디코더 ${c.name} · FEATURE_LowLatency=$ll")
                c.configure(fmt, s, null, 0)
                c.start()
                codec = c
                started = true
                ensurePoller()
                lastError = null
            } catch (e: Exception) {
                lastError = "디코더 시작 실패: ${e.message}"
                Log.e(TAG, lastError!!, e)
                return@synchronized
            }
        }

        val c = codec ?: return@synchronized
        try {
            val idx = c.dequeueInputBuffer(8_000)
            if (idx >= 0) {
                val buf = c.getInputBuffer(idx) ?: return@synchronized
                buf.clear()
                if (buf.capacity() < au.size) {
                    // 너무 큰 AU 는 버린다 — 넣으면 예외가 아니라 디코더가 통째로 죽는다.
                    c.queueInputBuffer(idx, 0, 0, 0, 0)
                    onNeedKeyframe()
                    return@synchronized
                }
                buf.put(au)
                lastFeedUs = System.nanoTime() / 1000
                c.queueInputBuffer(idx, 0, au.size, lastFeedUs,
                    if (isKeyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
            }
            drain(c)
        } catch (e: Exception) {
            lastError = "디코딩 오류: ${e.message}"
            Log.e(TAG, lastError!!, e)
            release()
            onNeedKeyframe()
        }
    }

    /**
     * 테스트 전용 이음매 — `drain` 한복판에 «다른 스레드가 끼어드는 순간»을 만든다.
     *
     * 이 경합은 창이 좁아서(실기 17분에 2회) 확률에 기대는 테스트로는 못 잡는다.
     * 초록이 나와도 «안 터진 것»인지 «고쳐진 것»인지 구별이 안 되므로 게이트로 못 쓴다.
     * 그래서 끼어드는 시점을 테스트가 **강제**한다. 운영 경로에서는 null 이라 비용이 없다.
     */
    internal var onDrainEnter: (() -> Unit)? = null

    private fun drain(c: MediaCodec) {
        onDrainEnter?.invoke()
        while (true) {
            val o = c.dequeueOutputBuffer(info, 0)
            when {
                o >= 0 -> {
                    noteLatency(System.nanoTime() / 1000 - info.presentationTimeUs)
                    c.releaseOutputBuffer(o, true); framesRendered++
                }
                o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> Unit
                else -> return
            }
        }
    }

    /** Annex-B 바이트열에서 SPS(타입7)·PPS(타입8) 를 시작코드까지 포함해 꺼낸다. */
    private fun extractParameterSets(au: ByteArray): Pair<ByteArray, ByteArray>? {
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        forEachNal(au) { start, end ->
            val hdrLen = if (start >= 4 && au[start - 4] == 0.toByte()) 4 else 3
            when (au[start].toInt() and 0x1f) {
                7 -> if (sps == null) sps = au.copyOfRange(start - hdrLen, end)
                8 -> if (pps == null) pps = au.copyOfRange(start - hdrLen, end)
            }
        }
        val a = sps; val b = pps
        return if (a != null && b != null) a to b else null
    }

    /** 시작코드(3/4바이트)를 찾아 각 NAL 의 [페이로드 시작, 끝) 을 넘겨준다. */
    private inline fun forEachNal(d: ByteArray, body: (Int, Int) -> Unit) {
        var i = 0
        var prevStart = -1
        while (i + 3 <= d.size) {
            val is4 = i + 4 <= d.size && d[i] == 0.toByte() && d[i + 1] == 0.toByte() &&
                    d[i + 2] == 0.toByte() && d[i + 3] == 1.toByte()
            val is3 = !is4 && d[i] == 0.toByte() && d[i + 1] == 0.toByte() && d[i + 2] == 1.toByte()
            if (is4 || is3) {
                val payload = i + (if (is4) 4 else 3)
                if (prevStart >= 0) body(prevStart, i)
                prevStart = payload
                i = payload
            } else i++
        }
        if (prevStart in 0..d.size) body(prevStart, d.size)
    }

    fun release() = synchronized(lock) {
        try { codec?.stop() } catch (_: Exception) {}
        try { codec?.release() } catch (_: Exception) {}
        codec = null
        started = false
        // 출력 스레드도 같이 멈춘다 — 안 그러면 끊긴 뒤에도 2ms 마다 깨어나 배터리를 쓴다.
        // 다음 feed 가 디코더를 다시 만들 때 ensurePoller 가 새로 띄운다.
        poller?.interrupt(); poller = null
    }

    companion object { private const val TAG = "DeckDecoder" }
}
