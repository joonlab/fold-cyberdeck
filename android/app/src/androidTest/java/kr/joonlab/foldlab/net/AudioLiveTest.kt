package kr.joonlab.foldlab.net

import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

/**
 * **실제 deckd 에 붙어 소리를 받는다** — 에뮬레이터에서 홈맥 임시 인스턴스로 돌린다(README «소리» 절).
 *
 * 인자가 없으면 건너뛴다(평소 `./dev.sh test` 에는 영향 없음):
 * ```
 * adb shell am instrument -w -e class kr.joonlab.foldlab.net.AudioLiveTest \
 *     -e deckHost <맥 주소> -e deckPort 8796 -e deckToken "$TOK" -e seconds 20 …
 * ```
 * - L01: 모드 «둘 다» — AUDIO_STATE 가 2 로 오고, 재생 스레드가 실제 PCM 을 AudioTrack 에 써서 RMS 가 잡히는가.
 * - L02: 오디오를 모르는 옛 deckd(`-e expectOld 1`) — WELCOME 11바이트 → caps 없음, 소리를 안 보내고 안 튼다.
 * 입력 패킷(키·마우스)은 보내지 않는다. 끝나면 BYE 로 끊는다(서버가 소리를 끈다).
 */
@RunWith(AndroidJUnit4::class)
class AudioLiveTest {
    private val args = InstrumentationRegistry.getArguments()
    private val host = args.getString("deckHost")
    private val port = args.getString("deckPort")?.toIntOrNull() ?: 8796
    private val token = args.getString("deckToken")
    private val seconds = args.getString("seconds")?.toIntOrNull() ?: 15
    private val expectOld = args.getString("expectOld") == "1"

    private fun run(mode: AudioMode, onSecond: (Int, DeckStats, DeckClient) -> Unit): List<DeckStats> {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        val seen = ArrayList<DeckStats>()
        val last = java.util.concurrent.atomic.AtomicReference(DeckStats())
        val c = DeckClient(scope, onStats = { last.set(it) }, onLog = { Log.i(TAG, "log: $it") })
        c.setAudioMode(mode)
        c.connect(host!!, port, token!!, 640, 400)
        try {
            for (i in 1..seconds) {
                Thread.sleep(1000)
                val s = last.get()
                seen += s
                val a = s.audio
                Log.i(TAG, "t=${i}s connected=${s.connected} caps=${s.audioCaps} state=${s.audioState} " +
                    (a?.let { "rx=${it.rxPps}p/s playing=${it.playing} level=${it.levelMs}ms target=${it.targetMs}ms " +
                        "rms=%.1fdBFS late=${it.late} concealed=${it.concealed} dropped=${it.dropped} gaps=${it.gaps}".format(it.rmsDb) } ?: "audio=null"))
                onSecond(i, s, c)
            }
        } finally {
            c.disconnect()
            Thread.sleep(300)
            scope.cancel()
        }
        return seen
    }

    @Test
    fun L01_둘_다_모드로_소리가_재생된다() {
        assumeTrue("deckHost/deckToken 인자 없음 — 건너뜀", host != null && token != null && !expectOld)
        val seen = run(AudioMode.Both) { _, _, _ -> }
        val tail = seen.drop(4)                                  // 접속·3초 유예·프리필을 지난 뒤
        assertTrue("접속 안 됨", tail.all { it.connected })
        assertTrue("WELCOME 오디오 꼬리 없음", tail.all { it.audioCaps?.playable == true })
        assertTrue("서버가 모드 2 를 적용하지 않음: ${tail.last().audioState}",
                   tail.any { it.audioState?.mode == AudioMode.Both.wire && it.audioState.streaming })
        val a = tail.mapNotNull { it.audio }
        assertTrue("재생 통계 없음", a.size >= tail.size - 1)
        assertTrue("재생이 시작되지 않음", a.takeLast(5).all { it.playing })
        assertTrue("받은 패킷이 적다: ${a.map { it.rxPps }}", a.takeLast(5).all { it.rxPps in 40..60 })
        // 합성 모드의 시험음은 −20 dBFS 사인(RMS −23 dBFS). 디코드·재생한 PCM 에서 그 레벨이 잡혀야 «실제로 틀었다».
        assertTrue("재생 레벨이 무음이다: ${a.map { it.rmsDb }}", a.takeLast(5).all { it.rmsDb > -40f })
        assertTrue("지터 버퍼 깊이가 이상하다: ${a.map { it.levelMs }}", a.takeLast(5).all { it.levelMs in 20..400 })
    }

    @Test
    fun L02_옛_deckd_에는_소리를_보내지_않는다() {
        assumeTrue("expectOld=1 이 아님 — 건너뜀", host != null && token != null && expectOld)
        val seen = run(AudioMode.Both) { _, _, _ -> }
        val tail = seen.drop(3)
        assertTrue("접속 안 됨", tail.all { it.connected })
        tail.forEach {
            assertNull("옛 deckd 인데 오디오 꼬리가 있다", it.audioCaps)
            assertNull("옛 deckd 인데 AUDIO_STATE 가 왔다", it.audioState)
            assertNull("옛 deckd 인데 재생 스레드가 떴다", it.audio)
        }
    }

    /**
     * 같은 세션에서 둘 다 → 맥에서 → 둘 다. «맥에서»로 바꾸면 재생 스레드가 바로 서고 서버가 모드 0 을 알리고,
     * 다시 켜면 소리가 돌아온다(서버는 timestamp 를 0 부터 다시, seq 는 이어서 센다 — 큰 구멍은 건너뛴다).
     * ⚠️ «이 기기로»(모드 1)는 보내지 않는다 — 맥 음소거를 실제로 건드리는 시험은 이 작업 범위 밖이다.
     */
    @Test
    fun L03_같은_세션에서_껐다_켠다() {
        assumeTrue("deckHost/deckToken 인자 없음 — 건너뜀", host != null && token != null && !expectOld)
        val phase = HashMap<Int, DeckStats>()
        run(AudioMode.Both) { i, s, c ->
            phase[i] = s
            if (i == 8) c.setAudioMode(AudioMode.Mac)
            if (i == 14) c.setAudioMode(AudioMode.Both)
        }
        val on1 = phase[7]!!; val off = phase[13]!!; val on2 = phase[seconds]!!
        assertTrue("처음 켬: 재생 안 됨 ${on1.audio}", on1.audio?.playing == true && on1.audio.rmsDb > -40f)
        assertNull("껐는데 재생 스레드가 남음", off.audio)
        assertTrue("껐는데 서버가 모드 0 을 안 알림 ${off.audioState}", off.audioState?.mode == 0 && !off.audioState.streaming)
        assertTrue("다시 켬: 재생 안 됨 ${on2.audio}", on2.audio?.playing == true && on2.audio.rmsDb > -40f)
        assertTrue("다시 켬: 서버 모드 ${on2.audioState}", on2.audioState?.mode == 2)
    }

    companion object { private const val TAG = "AudioLiveTest" }
}
