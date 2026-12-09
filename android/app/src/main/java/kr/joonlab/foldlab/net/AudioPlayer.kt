package kr.joonlab.foldlab.net

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaFormat
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.TreeMap
import kotlin.math.log10
import kotlin.math.sqrt

/** 소리 재생 상태 — 텔레메트리·로그용. 값은 지난 1초 기준. */
data class AudioPlayStats(
    /** 지금 스피커로 내보내는 중(프리필이 끝났다) */
    val playing: Boolean = false,
    /** 지난 1초 동안 받은 AUDIO 패킷 수 */
    val rxPps: Int = 0,
    /** 지터 버퍼에 쌓인 양 = 아직 안 튼 프레임 + AudioTrack 안에 남은 소리 */
    val levelMs: Int = 0,
    /** 지금 목표 지연(적응형, 60 → 최대 200) */
    val targetMs: Int = AudioPlayer.START_TARGET_MS,
    /** 재생한 소리의 RMS(dBFS). 소리가 없으면 -99 */
    val rmsDb: Float = -99f,
    /** 누적: 재생 시각을 넘겨 도착해 버린 프레임 */
    val late: Long = 0,
    /** 누적: 끝내 안 와서 무음으로 메운 프레임 */
    val concealed: Long = 0,
    /** 누적: 버퍼가 넘쳐 버린 프레임(클럭 차 보정) */
    val dropped: Long = 0,
    /** 누적: 받을 때 seq 가 건너뛴 수(망 유실 — 순서가 뒤바뀌어 거꾸로 온 것은 규칙대로 버려지므로 여기 든다) */
    val gaps: Long = 0
)

/**
 * deckd 가 보낸 Opus(20ms·48kHz·스테레오)를 받아 스피커로 낸다.
 *
 * 설계 — README «소리» 절.
 * - 수신 스레드는 [offer] 로 프레임을 넣기만 한다. 디코딩·재생은 전용 스레드 하나가 한다.
 * - 재생 스레드는 AudioTrack 의 **blocking write** 에 끌려간다 — 트랙 버퍼(40ms)가 차면 기다리므로 속도는 기기 클럭이 정한다.
 * - 지터 버퍼는 적응형: 시작 60ms. 도착 시각을 재서 «가장 일찍 온 프레임 대비 얼마나 늦게 오나»(지터)의
 *   최근 5~10초 최댓값 + 20ms 를 목표로 삼는다(최대 200ms). 늦은 프레임이 나올 때마다 20ms 씩 늘리면
 *   노트북↔홈맥처럼 p99 가 110ms 인 경로에서 접속 직후 무음이 여러 번 끼었다(2026-11-08 실측) —
 *   이제는 모자란 만큼을 무음 한 번으로 늘린다. 프리필 중이면 무음 없이 목표만 올린다.
 *   늦게 온 프레임이 나오면 지터 추정과 별도로 최소 20ms 는 늘린다.
 *   목표보다 60ms 이상 차 있는 상태가 2초 이어지면(서버 클럭이 빠르다) 프레임을 하나 버려 줄인다.
 *   추정치가 목표보다 20ms 이상 낮은 상태가 20초 이어지면 목표를 20ms 내린다.
 * - 빠진 seq 는 재생 직전까지 기다리다(트랙에 남은 소리가 10ms 아래로 내려갈 때까지) 20ms 무음으로 메운다.
 *   MediaCodec Opus 는 «패킷 없음» PLC 입력을 공식으로 받지 않아 무음을 쓴다.
 * - 1초 동안 아무것도 안 오면 멈추고(트랙 flush) 다음 패킷에서 프리필부터 다시 한다 — 끝없이 무음을 쓰지 않는다.
 */
class AudioPlayer(private val onLog: (String) -> Unit = {}) {

    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private val lock = java.lang.Object()
    /** 확장 seq(64비트, 랩 풀린 값) → Opus 패킷 */
    private val queue = TreeMap<Long, ByteArray>()
    private var lastRaw = 0
    private var hiExt = -1L
    private var lastRxAt = 0L
    @Volatile private var running = false
    private var thread: Thread? = null

    // 재생 스레드 쪽 상태 — 카운터는 stats() 가 읽으니 @Volatile
    @Volatile private var playing = false
    @Volatile private var targetMs = START_TARGET_MS
    @Volatile private var levelMs = 0
    @Volatile private var rmsDb = -99f
    @Volatile private var late = 0L
    @Volatile private var concealed = 0L
    @Volatile private var dropped = 0L
    @Volatile private var gaps = 0L
    @Volatile private var rxPps = 0
    private var rxCount = 0
    @Volatile private var muted = false
    // 지터 추정(lock 안) — rel = 도착 ms − seq×20. 기준(base)은 최근 두 칸(5초씩)의 최솟값.
    private var jCurMin = Long.MAX_VALUE
    private var jPrevMin = Long.MAX_VALUE
    private var jCurPeak = 0L
    private var jPrevPeak = 0L
    private var jBucketAt = 0L
    /** 지터 추정으로 본 목표(ms, 20 단위) */
    @Volatile private var wantMs = START_TARGET_MS
    private var track: AudioTrack? = null

    /** 받아쓰기 중에는 소리를 0 으로 — 폰 스피커 소리가 마이크로 들어가 맥 소리를 받아쓰게 된다. 디코딩은 계속한다. */
    fun setMuted(m: Boolean) {
        muted = m
        try { track?.setVolume(if (m) 0f else 1f) } catch (_: Exception) {}
    }

    fun isRunning() = running

    /** 재생 스레드 세대. stop() 은 기다리지 않는다(UI 스레드에서 불린다) — 옛 스레드는 세대가 바뀐 걸 보고 스스로 끝낸다. */
    @Volatile private var gen = 0

    fun start() {
        if (running) return
        running = true
        val my = ++gen
        synchronized(lock) { queue.clear(); hiExt = -1; lastRxAt = 0; playingNow = false; playSeq = Long.MIN_VALUE; growPending = false; resetJitter() }
        late = 0; concealed = 0; dropped = 0; gaps = 0; targetMs = START_TARGET_MS
        val t = Thread({ runLoop(my) }, "deck-audio")
        t.isDaemon = true
        t.priority = Thread.MAX_PRIORITY
        thread = t
        t.start()
    }

    fun stop() {
        if (!running) return
        running = false
        gen++
        synchronized(lock) { queue.clear(); lock.notifyAll() }
        thread = null
        playing = false
        levelMs = 0
    }

    fun stats() = AudioPlayStats(playing, rxPps, levelMs, targetMs, rmsDb, late, concealed, dropped, gaps)

    /**
     * 수신 스레드에서 부른다. [p] 는 sessionId·codec 검사를 마친 패킷.
     * 거꾸로 온 seq(`seq − 마지막 ≤ 0`)는 버린다(README 규칙). count ≥ 2 면 [i] = seq−i 프레임 — 아직 없는 것만 넣는다.
     */
    fun offer(p: AudioPacket) {
        if (!running || p.frames.isEmpty()) return
        synchronized(lock) {
            val ext: Long
            if (hiExt < 0) {
                ext = p.seq.toLong() and 0xffffffffL
            } else {
                val d = p.seq - lastRaw          // Int 뺄셈 = 32비트 랩 비교
                if (d <= 0) return
                ext = hiExt + d
            }
            if (hiExt >= 0 && ext - hiExt > 1) gaps += ext - hiExt - 1   // 수신 단계에서 빈 번호(망 유실 또는 순서 뒤바뀜)
            lastRaw = p.seq; hiExt = ext
            lastRxAt = System.nanoTime()
            rxCount++
            noteArrival(ext, lastRxAt / 1_000_000L)
            for ((i, f) in p.frames.withIndex()) {
                val e = ext - i
                if (e < playSeq) {
                    // 이미 재생 시각이 지났다(무음으로 메운 자리) — 늦은 프레임. 목표 지연을 늘린다.
                    if (i == 0 && playingNow) { late++; growPending = true }
                    continue
                }
                if (!queue.containsKey(e)) queue[e] = f
            }
            lock.notifyAll()
        }
    }

    /** lock 안에서 부른다 */
    private fun resetJitter() {
        jCurMin = Long.MAX_VALUE; jPrevMin = Long.MAX_VALUE; jCurPeak = 0; jPrevPeak = 0; jBucketAt = 0
        wantMs = START_TARGET_MS
    }

    /** lock 안에서 부른다. 같은 프레임이 count≥2 로 다시 와도 seq(=ext) 는 늘 앞으로만 간다. */
    private fun noteArrival(ext: Long, nowMs: Long) {
        val rel = nowMs - ext * FRAME_MS
        if (jBucketAt == 0L) jBucketAt = nowMs
        val base = minOf(jCurMin, jPrevMin, rel)
        val j = rel - base
        if (j > DISCONTINUITY_MS) {
            // 서버가 멈췄다 다시 보냄(seq 는 그대로인데 시간만 흐름) — 지터가 아니다. 기준을 다시 잡는다.
            resetJitter(); jBucketAt = nowMs; jCurMin = rel
            return
        }
        if (rel < jCurMin) jCurMin = rel
        if (j > jCurPeak) jCurPeak = j
        if (nowMs - jBucketAt >= JITTER_BUCKET_MS) {
            jPrevMin = jCurMin; jPrevPeak = jCurPeak
            jCurMin = Long.MAX_VALUE; jCurPeak = 0; jBucketAt = nowMs
        }
        val peak = maxOf(jCurPeak, jPrevPeak) + FRAME_MS
        val rounded = ((peak + FRAME_MS - 1) / FRAME_MS * FRAME_MS).toInt()
        wantMs = rounded.coerceIn(START_TARGET_MS, MAX_TARGET_MS)
    }

    // ── 재생 스레드

    /** 다음에 틀 확장 seq. lock 안에서 읽고 쓴다. */
    private var playSeq = Long.MIN_VALUE
    private var playingNow = false
    private var growPending = false

    /** [written] = 이 재생 스레드가 트랙에 쓴 프레임 수 — 스레드마다 따로 센다(빠른 껐다 켜기 때 옛 스레드와 섞이지 않게) */
    private fun trackBufferedMs(t: AudioTrack, written: Long): Int {
        val head = t.playbackHeadPosition.toLong() and 0xffffffffL
        return (((written - head).coerceAtLeast(0)) * 1000 / SAMPLE_RATE).toInt()
    }

    private fun runLoop(my: Int) {
        fun alive() = running && gen == my
        var codec: MediaCodec? = null
        var t: AudioTrack? = null
        try {
            codec = makeDecoder()
            t = makeTrack()
            track = t
            t.setVolume(if (muted) 0f else 1f)
            Log.i(TAG, "재생 준비 — AudioTrack buf ${t.bufferSizeInFrames}fr · ${codec.name}")
            onLog("소리 재생 준비")
            loop(codec, t, ::alive)
        } catch (e: Exception) {
            Log.w(TAG, "재생 실패: ${e.javaClass.simpleName}: ${e.message}")
            onLog("소리 재생 실패: ${e.javaClass.simpleName}")
        } finally {
            if (track === t) track = null
            try { t?.pause(); t?.flush(); t?.release() } catch (_: Exception) {}
            try { codec?.stop(); codec?.release() } catch (_: Exception) {}
            if (gen == my) {
                synchronized(lock) { playingNow = false; playSeq = Long.MIN_VALUE }
                playing = false
            }
            Log.i(TAG, "재생 스레드 끝")
        }
    }

    private fun loop(codec: MediaCodec, t: AudioTrack, alive: () -> Boolean) {
        val info = MediaCodec.BufferInfo()
        val silence = ByteArray(FRAME_BYTES)
        var sumSq = 0.0; var nSamples = 0L
        var lastReport = System.nanoTime()
        var winStart = System.nanoTime()
        var winMinQueueMs = Int.MAX_VALUE
        var lastLate = 0L
        var pcm = ByteArray(FRAME_BYTES * 2)
        var framesWritten = 0L
        var growFrames = 0
        var lowSince = 0L     // 추정치가 목표보다 낮아진 시각(0 = 아님)

        fun write(b: ByteArray, len: Int) {
            var o = 0
            while (o < len && alive()) {
                val n = t.write(b, o, len - o, AudioTrack.WRITE_BLOCKING)
                if (n <= 0) { Log.w(TAG, "AudioTrack.write $n"); return }
                o += n
            }
            framesWritten += len / 4
        }

        fun drain(firstTimeoutUs: Long) {
            var timeout = firstTimeoutUs
            while (alive()) {
                val oi = codec.dequeueOutputBuffer(info, timeout)
                timeout = 0
                when {
                    oi >= 0 -> {
                        val out = codec.getOutputBuffer(oi)
                        if (out != null && info.size > 0) {
                            if (pcm.size < info.size) pcm = ByteArray(info.size)
                            out.position(info.offset); out.get(pcm, 0, info.size)
                            // RMS 는 실제로 내보내는 PCM 에서 잰다 — «받았다»가 아니라 «틀었다»를 확인하려고
                            val sb = ByteBuffer.wrap(pcm, 0, info.size).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                            while (sb.hasRemaining()) { val v = sb.get() / 32768.0; sumSq += v * v; nSamples++ }
                            write(pcm, info.size)
                        }
                        codec.releaseOutputBuffer(oi, false)
                    }
                    oi == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> Log.i(TAG, "디코더 출력 형식: ${codec.outputFormat}")
                    else -> return
                }
            }
        }

        while (alive()) {
            val now = System.nanoTime()
            // 1초마다 로그 — 「재생 장치로 실제로 나갔나」를 버퍼 레벨·RMS 로 남긴다
            if (now - lastReport >= 1_000_000_000L) {
                rxPps = synchronized(lock) { val c = rxCount; rxCount = 0; c }
                rmsDb = if (nSamples > 0) (20 * log10(sqrt(sumSq / nSamples).coerceAtLeast(1e-5))).toFloat() else -99f
                sumSq = 0.0; nSamples = 0
                Log.i(TAG, "rx ${rxPps}p/s · 재생 ${if (playing) "중" else "대기"} · 버퍼 ${levelMs}ms/목표 ${targetMs}ms · " +
                           "RMS %.1fdBFS · 늦음 $late · 메움 $concealed · 버림 $dropped · 빈번호 $gaps · 트랙 ${t.playState}".format(rmsDb))
                lastReport = now
            }

            var frame: ByteArray? = null
            var action = 0   // 0 기다림 · 1 틀기 · 2 무음 메움 · 3 늘리기(무음 끼움) · 4 멈춤
            synchronized(lock) {
                if (!alive()) return
                val idleNs = if (lastRxAt == 0L) Long.MAX_VALUE else now - lastRxAt
                if (!playingNow) {
                    // 프리필: 목표만큼 쌓이면 시작
                    val span = if (queue.isEmpty()) 0 else ((hiExt - queue.firstKey() + 1) * FRAME_MS).toInt()
                    levelMs = span
                    if (wantMs > targetMs) targetMs = wantMs     // 아직 안 틀었다 — 무음 없이 목표만 올린다
                    if (span >= targetMs) {
                        playSeq = queue.firstKey(); playingNow = true; action = 1
                    }
                } else {
                    val buffered = trackBufferedMs(t, framesWritten)
                    levelMs = ((hiExt - playSeq + 1).coerceAtLeast(0) * FRAME_MS).toInt() + buffered
                    if (idleNs > IDLE_STOP_NS) {
                        action = 4
                    } else {
                        var goal = wantMs
                        if (growPending) { growPending = false; goal = maxOf(goal, targetMs + FRAME_MS) }
                        goal = goal.coerceAtMost(MAX_TARGET_MS)
                        if (goal > targetMs) {
                            growFrames = (goal - targetMs) / FRAME_MS
                            targetMs = goal; action = 3
                        }
                    }
                    // 큰 구멍(소리를 껐다 켬·긴 끊김) — 200ms 넘게 비었으면 하나씩 메우지 않고 건너뛴다
                    if (action == 0 && queue.isNotEmpty() && queue.firstKey() - playSeq > RESYNC_FRAMES) {
                        concealed += queue.firstKey() - playSeq
                        playSeq = queue.firstKey()
                    }
                    if (action == 0) {
                        val f = queue.remove(playSeq)
                        if (f != null) { frame = f; playSeq++; action = 1 }
                        else if (queue.isNotEmpty() && queue.firstKey() > playSeq && buffered < GUARD_MS) {
                            // 뒤 번호는 와 있는데 이 번호는 아직 — 더 기다리면 끊긴다. 무음으로 메우고 넘어간다.
                            playSeq++; action = 2
                        } else if (queue.isEmpty() && buffered < GUARD_MS) {
                            // 앞으로 올 것도 없다(몰림 직전) — 무음으로 버틴다. 1초 넘게 비면 위에서 멈춘다.
                            playSeq++; action = 2
                        }
                    }
                    // 클럭 차 보정: 2초 창 동안 «대기열의 최솟값»이 목표+40ms 를 넘으면(늘 남아돈다) 하나 버린다.
                    // 순간값이 아니라 최솟값을 본다 — 몰려 온 직후의 순간 깊이로 버리면 곧바로 모자라 메움이 된다.
                    // 트랙 안의 소리(기기마다 4~90ms)는 뺀다 — 그건 줄일 수 없는 고정 지연이다.
                    val queueMs = ((hiExt - playSeq + 1).coerceAtLeast(0) * FRAME_MS).toInt()
                    if (queueMs < winMinQueueMs) winMinQueueMs = queueMs
                    if (now - winStart > 2_000_000_000L) {
                        if (winMinQueueMs > targetMs + SHRINK_SLACK_MS && queue.size > 1) {
                            val k = queue.firstKey()
                            queue.remove(k)
                            if (k == playSeq) playSeq = queue.firstKey()
                            dropped++
                        }
                        winStart = now; winMinQueueMs = Int.MAX_VALUE
                    }
                }
                if (action == 0) lock.wait(2)
            }

            when (action) {
                1 -> {
                    if (!playing) { playing = true; t.play(); Log.i(TAG, "재생 시작 — 목표 ${targetMs}ms") }
                    frame?.let { f ->
                        val ii = codec.dequeueInputBuffer(10_000)
                        if (ii >= 0) {
                            val inb = codec.getInputBuffer(ii)!!
                            inb.clear(); inb.put(f)
                            codec.queueInputBuffer(ii, 0, f.size, 0, 0)
                        }
                        drain(8_000)
                    }
                }
                2 -> { concealed++; write(silence, silence.size) }
                3 -> {
                    // 모자란 만큼을 한 번에 — 20ms 씩 여러 번 끊기지 않게
                    repeat(growFrames) { write(silence, silence.size) }
                    Log.i(TAG, "지터 ${growFrames * FRAME_MS}ms 더 → 목표 ${targetMs}ms")
                }
                4 -> {
                    Log.i(TAG, "1초 넘게 소리가 안 온다 — 멈추고 프리필부터 다시")
                    try { t.pause(); t.flush() } catch (_: Exception) {}
                    framesWritten = 0
                    synchronized(lock) {
                        if (!alive()) return      // 그 사이 stop()/start() — 새 스레드의 상태를 건드리지 않는다
                        playingNow = false; queue.clear(); resetJitter()
                    }
                    playing = false
                }
            }

            // 추정치가 목표보다 한 칸 넘게 낮은 상태가 20초 이어지면 한 칸 내린다(늦은 프레임이 나오면 처음부터)
            if (late != lastLate) { lastLate = late; lowSince = 0 }
            if (targetMs > START_TARGET_MS && wantMs <= targetMs - FRAME_MS) {
                if (lowSince == 0L) lowSince = now
                else if (now - lowSince > 20_000_000_000L) {
                    targetMs -= FRAME_MS; lowSince = now
                    Log.i(TAG, "20초 동안 지터 낮음 → 목표 ${targetMs}ms")
                }
            } else lowSince = 0
        }
    }

    private fun TreeMap<Long, ByteArray>.firstKeyOrNull(): Long? = if (isEmpty()) null else firstKey()

    private fun makeDecoder(): MediaCodec {
        val fmt = MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_OPUS, SAMPLE_RATE, CHANNELS)
        fmt.setByteBuffer("csd-0", ByteBuffer.wrap(opusHead()))
        fmt.setByteBuffer("csd-1", ByteBuffer.wrap(ByteArray(8)))   // codec delay ns (u64 LE) = 0
        fmt.setByteBuffer("csd-2", ByteBuffer.wrap(ByteArray(8)))   // seek pre-roll ns = 0
        val c = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_OPUS)
        c.configure(fmt, null, null, 0)
        c.start()
        return c
    }

    private fun makeTrack(): AudioTrack {
        val min = AudioTrack.getMinBufferSize(SAMPLE_RATE, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_16BIT)
        val want = maxOf(min, TRACK_MS * SAMPLE_RATE / 1000 * 4)
        return AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(SAMPLE_RATE)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                    .build()
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
            .setBufferSizeInBytes(want)
            .build()
    }

    companion object {
        private const val TAG = "DeckAudio"
        const val SAMPLE_RATE = 48_000
        const val CHANNELS = 2
        const val FRAME_MS = 20
        const val FRAME_BYTES = SAMPLE_RATE / 1000 * FRAME_MS * CHANNELS * 2
        const val START_TARGET_MS = 60
        const val MAX_TARGET_MS = 200
        private const val SHRINK_SLACK_MS = 40
        /** 트랙에 남은 소리가 이 아래로 내려가면 빠진 프레임을 더 기다리지 않는다 */
        private const val GUARD_MS = 10
        private const val TRACK_MS = 40
        private const val RESYNC_FRAMES = 10
        private const val IDLE_STOP_NS = 1_000_000_000L
        /** 지터 최댓값을 보는 칸 길이 — 최근 두 칸(5~10초)을 본다 */
        private const val JITTER_BUCKET_MS = 5_000L
        /** 이보다 크게 늦으면 지터가 아니라 송신 중단 뒤 재개로 본다 */
        private const val DISCONTINUITY_MS = 500L

        /** RFC 7845 OpusHead 19바이트 — 2ch · pre-skip 0 · 48000 · gain 0 · mapping 0 (deckd README) */
        fun opusHead(): ByteArray {
            val b = ByteBuffer.allocate(19).order(ByteOrder.LITTLE_ENDIAN)
            b.put("OpusHead".toByteArray(Charsets.US_ASCII))
            b.put(1); b.put(CHANNELS.toByte()); b.putShort(0); b.putInt(SAMPLE_RATE); b.putShort(0); b.put(0)
            return b.array()
        }
    }
}
