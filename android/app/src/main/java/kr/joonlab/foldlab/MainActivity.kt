package kr.joonlab.foldlab

import android.Manifest
import android.content.Context
import android.os.Bundle
import android.content.res.Configuration
import android.util.Log
import android.view.KeyEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.animation.core.animateIntAsState
import androidx.compose.animation.core.tween
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kr.joonlab.foldlab.input.Dictation
import kr.joonlab.foldlab.input.DictationEngine
import kr.joonlab.foldlab.input.Hangul
import kr.joonlab.foldlab.input.HwKeys
import kr.joonlab.foldlab.input.MacKeysService
import kr.joonlab.foldlab.input.MacKey
import kr.joonlab.foldlab.net.*
import kr.joonlab.foldlab.ui.*

data class DeckServer(val name: String, val host: String, val port: Int)

/**
 * `이름@호스트:포트,이름@호스트:포트` 형식을 읽는다. 포트를 생략하면 8790.
 * 비어 있거나 전부 잘못됐으면 자리표시자 하나를 돌려준다(앱은 뜨고, 접속만 실패한다).
 */
fun parseDeckServers(spec: String): List<DeckServer> {
    val list = spec.split(',').mapNotNull { raw ->
        val item = raw.trim()
        if (item.isEmpty()) return@mapNotNull null
        val at = item.indexOf('@')
        val name = if (at > 0) item.substring(0, at).trim() else "Mac"
        val addr = if (at >= 0) item.substring(at + 1).trim() else item
        val colon = addr.lastIndexOf(':')
        val host = if (colon > 0) addr.substring(0, colon) else addr
        val port = if (colon > 0) addr.substring(colon + 1).toIntOrNull() ?: 8790 else 8790
        if (host.isBlank()) null else DeckServer(name, host, port)
    }
    return list.ifEmpty { listOf(DeckServer("Mac", "my-mac.local", 8790)) }
}

/** 세로에서 아래쪽을 얼마나 쓸지. 칩 하나로 순환한다 — 상황마다 원하는 게 다르다. */
enum class InputZone { Full, PadOnly, Off;
    fun next() = when (this) { Full -> PadOnly; PadOnly -> Off; Off -> Full }
    val label get() = when (this) { Full -> "KB+PAD"; PadOnly -> "PAD"; Off -> "화면만" }
}

class MainActivity : ComponentActivity() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private lateinit var client: DeckClient
    /** 배경으로 가면 마이크를 놓는다 — 화면 밖에서는 보낼 수도 없는데 듣고만 있게 된다. */
    private var dictation: Dictation? = null
    /** 물리 키보드 처리기 — 화면(Compose)이 달아 준다. 키 이벤트는 액티비티가 제일 먼저 받는다. */
    private var hwKeys: HwKeyHandler? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // 🚨 삼성 키보드(HoneyBoard)가 입력칸이 없어도 물리 키를 먼저 받아 ⌥⇧ 에 «언어 전환»을 걸고
        // 토스트를 띄운다(2026-10-12 실측: toggleLanguage). 이 창은 IME 와 상관없다고 선언해 떼어 낸다.
        // 토큰 입력창은 다이얼로그(별도 창)라 영향이 없다.
        window.addFlags(WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM)
        // 맥 소리를 이 기기로 받을 때 볼륨 키가 «미디어» 음량을 움직이게 한다(벨소리 음량이 아니라).
        volumeControlStream = android.media.AudioManager.STREAM_MUSIC
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                Surface(Modifier.fillMaxSize(), color = DeckColors.bg) {
                    CyberdeckScreen(scope, onClient = { client = it }, onDictation = { dictation = it },
                                    onHwKeys = { hwKeys = it })
                }
            }
        }
    }

    /**
     * 물리 키보드를 Compose 포커스보다 앞에서 받는다 — 포커스가 어디 있든(칩·다이얼로그 제외) 맥으로 간다.
     * 토큰 입력창이 떠 있으면 거기 쳐야 하므로 넘긴다.
     */
    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val h = hwKeys
        if (h != null && HwKeys.isPhysical(event)) {
            if (h.onKey(event)) return true
        }
        return super.dispatchKeyEvent(event)
    }

    /** 창이 포커스를 잃으면(알림창·앱 전환) 쥔 모디파이어를 맥에서도 놓는다 — 떼는 이벤트가 우리에게 안 온다. */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) hwKeys?.releaseAll()
    }

    /**
     * 🚨 삼성 One UI 는 ⌘(Meta) 키를 앱보다 먼저 가로채 «홈»으로 쓴다(2026-10-12 실측: META 이벤트가
     * 앱에 한 건도 안 오고 런처가 앞에 떴다). 표준 우회 권한(OVERRIDE_SYSTEM_KEY_BEHAVIOR_IN_FOCUSED_WINDOW)은
     * signature|privileged 라 못 받는다. 삼성이 DeX 원격 데스크톱 앱용으로 열어 둔
     * `SemWindowManager.requestMetaKeyEvent` 로 «이 창이 앞에 있는 동안 Meta 를 달라»고 요청한다.
     * 숨은 API 라 리플렉션 — 없는 기기에선 조용히 넘어가고 로그만 남긴다.
     */
    private fun requestMetaKeys(on: Boolean) {
        try {
            val c = Class.forName("com.samsung.android.view.SemWindowManager")
            val wm = c.getMethod("getInstance").invoke(null)
            val cn = componentName
            c.getMethod("requestMetaKeyEvent", android.content.ComponentName::class.java, Boolean::class.javaPrimitiveType)
                .invoke(wm, cn, on)
            Log.i("HwKey", "requestMetaKeyEvent($on) 호출됨")
        } catch (e: Throwable) {
            Log.w("HwKey", "requestMetaKeyEvent($on) 실패: ${e.javaClass.simpleName} ${e.cause ?: e.message}")
        }
    }

    // 앞에 있는 동안은 「맥 단축키」 서비스가 손을 뗀다 — 키는 맥으로 가야 한다.
    override fun onResume() { super.onResume(); MacKeysService.deckInFront = true; requestMetaKeys(true) }
    override fun onPause() { MacKeysService.deckInFront = false; requestMetaKeys(false); super.onPause() }

    override fun onStop() { super.onStop(); hwKeys?.releaseAll(); dictation?.destroy(); if (::client.isInitialized) client.pause() }
    override fun onStart() { super.onStart(); if (::client.isInitialized) client.resume() }
    override fun onDestroy() {
        super.onDestroy()
        dictation?.destroy()
        if (::client.isInitialized) client.disconnect()
        scope.cancel()
    }
}

private const val PREFS = "deck"

/** 물리 키보드 → 맥. 액티비티가 키를 받아 화면 쪽 상태(한/영·조합기·모디파이어)로 넘긴다. */
interface HwKeyHandler {
    /** true = 맥으로 보냈다(시스템에 넘기지 않는다) */
    fun onKey(e: KeyEvent): Boolean
    /** 쥔 모디파이어를 맥에서도 놓는다 */
    fun releaseAll()
}

@Composable
fun CyberdeckScreen(
    scope: CoroutineScope,
    onClient: (DeckClient) -> Unit,
    onDictation: (Dictation) -> Unit = {},
    onHwKeys: (HwKeyHandler) -> Unit = {}
) {
    val ctx = LocalContext.current
    val prefs = remember { ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE) }

    // 서버 목록은 소스에 박지 않는다 — 빌드 때 `local.properties` 의 `deck.servers`
    // (또는 환경변수 DECK_SERVERS)에서 BuildConfig.DECK_SERVERS 로 주입된다. config.example 참고.
    val servers = remember { parseDeckServers(BuildConfig.DECK_SERVERS) }
    var serverIdx by remember { mutableIntStateOf(prefs.getInt("server", 0).coerceIn(0, servers.lastIndex)) }
    var token by remember { mutableStateOf(prefs.getString("token", "") ?: "") }
    var showSetup by remember { mutableStateOf(token.isBlank()) }

    var stats by remember { mutableStateOf(DeckStats()) }
    /** END 로 사용자가 끊었다 — 「접속」·서버 전환·토큰 저장 전까지 자동 재접속하지 않는다. */
    var endedByUser by remember { mutableStateOf(false) }
    var log by remember { mutableStateOf("") }
    val client = remember { DeckClient(scope, onStats = { stats = it }, onLog = { log = it }) }
    LaunchedEffect(client) { onClient(client) }

    // ── 소리 — 어디서 낼지(맥에서·이 기기로·둘 다). **맥(서버)별로** 마지막 선택을 기억한다.
    //    접속 전에 client 에 넣어 둔다 — WELCOME 을 받자마자 AUDIO_MODE 를 보내야 서버의 3초 유예 안에 든다.
    fun audioKey(sv: DeckServer) = "audio:${sv.host}:${sv.port}"
    fun savedAudio(sv: DeckServer) = AudioMode.of(prefs.getInt(audioKey(sv), AudioMode.Mac.wire))
    var audioWanted by remember {
        mutableStateOf(savedAudio(servers[serverIdx]).also { client.setAudioMode(it) })
    }
    var showAudio by remember { mutableStateOf(false) }
    /** 소리 쪽 알림 한 줄(3초) — 아래 알림 띠에 빨강으로 */
    var audioNote by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(audioNote) { if (audioNote != null) { kotlinx.coroutines.delay(3500); audioNote = null } }
    fun pickAudio(m: AudioMode) {
        audioWanted = m
        prefs.edit().putInt(audioKey(servers[serverIdx]), m.wire).apply()
        client.setAudioMode(m)
        if (m == AudioMode.Device && stats.audioCaps?.canMuteMac == false)
            audioNote = "이 맥은 음소거를 못 한다 — 맥에서도 소리가 난다"
    }

    // ── 자세
    val conf = LocalConfiguration.current
    val wDp = conf.screenWidthDp
    val hDp = conf.screenHeightDp
    val landscape = wDp > hDp
    val folded = minOf(wDp, hDp) < 600
    /** 물리 키보드가 붙어 있다 — 화면 키보드를 접고 그 자리를 화면·트랙패드에 준다. */
    val hwKeyboard = conf.keyboard == Configuration.KEYBOARD_QWERTY &&
        conf.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO

    // ── 입력 상태
    var korean by remember { mutableStateOf(false) }
    var mods by remember { mutableIntStateOf(0) }
    /** 물리 키보드로 지금 «쥐고 있는» 모디파이어. 칩의 [mods] 와 달리 손을 떼면 풀린다. */
    var hwMods by remember { mutableIntStateOf(0) }
    /**
     * 🚨 이 키보드(OA-KB100)는 ⌘+⇧ 를 같이 쥐면 글자 키 신호를 **아예 보내지 않는다**(펌웨어 —
     * 블루투스 보고 0건, 2026-10-12 실측). 그래서 «⌘ 쥔 채 ⇧ 를 톡» 치면 다음 키 하나에 ⇧ 를 얹는다.
     */
    var oneShotShift by remember { mutableStateOf(false) }
    var shiftTapCandidate by remember { mutableStateOf(false) }
    val hangul = remember { Hangul() }
    var composing by remember { mutableStateOf("") }
    var streamPx by remember { mutableStateOf(0 to 0) }

    // 접힘 커버에서는 **패드 우선**이 기본이다 — 475dp 에 키보드를 상시로 두면
    // 스트림이 200dp 로 줄어 «보면서 친다»가 성립하지 않는다. 칩으로 펴서 쓴다.
    // 물리 키보드가 붙으면 같은 이유로 패드만 — 손은 이미 진짜 키보드 위에 있다.
    var zone by remember(folded, hwKeyboard) {
        mutableStateOf(if (folded || hwKeyboard) InputZone.PadOnly else InputZone.Full)
    }
    /** 커버 압축 키보드의 숫자·기호 레이어. */
    var numLayer by remember { mutableStateOf(false) }
    var dock by remember { mutableStateOf(DockState.Collapsed) }
    /** 「입력」 버튼이 열 모습 — 마지막에 쓰던 것을 기억한다. 전에는 늘 패널이 먼저 나와 FULL 을 한 번 더 눌러야 했다. */
    var dockLast by remember {
        mutableStateOf(if (prefs.getString("dockLast", "") == "full") DockState.FullKeyboard else DockState.Panel)
    }
    fun setDock(d: DockState) {
        dock = d
        if (d != DockState.Collapsed && d != dockLast) {
            dockLast = d
            prefs.edit().putString("dockLast", if (d == DockState.FullKeyboard) "full" else "panel").apply()
        }
    }
    /** 독을 밀어 숨긴 변. null 이면 보인다. */
    var dockHidden by remember { mutableStateOf<DockEdge?>(null) }
    /** FULL 키보드가 열려 있는 동안 맥 화면을 키보드 높이만큼 위로 민다 — 맨 아래 입력 줄이 가려지지 않게. */
    var liftOn by remember { mutableStateOf(prefs.getBoolean("lift", true)) }
    var fullDockPx by remember { mutableIntStateOf(0) }
    /**
     * 방금 친 글자의 사본(확정된 부분). 독 손잡이 줄에 [composing] 과 이어 보인다.
     * 맥 화면을 읽어 오는 것이 아니라 **보낸 것을 적어 둔 것**이라, 커서가 옮겨 가는 동작
     * (클릭·방향키·Enter·단축키)에서는 비운다.
     */
    var echoBase by remember { mutableStateOf("") }
    fun echoAdd(t: String) { if (t.isNotEmpty()) echoBase = (echoBase + t).takeLast(240) }
    var absMode by remember { mutableStateOf(false) }
    var tapClick by remember { mutableStateOf(true) }
    var invertScroll by remember { mutableStateOf(false) }
    /**
     * 화면 위 한 손가락 스크롤 배율. 칩으로 1 → 0.7 → 0.5 → 0.35 → 1 순환, **맥별로** 기억한다.
     * 같은 손동작이 맥마다 다르게 느껴진다(2026-12-29: 한 맥은 알맞고 다른 맥은 빠르다는 신고.
     * 빠르다는 맥에 도착한 값은 폰이 보낸 그대로였다 — 1x 는 손가락 1px 에 맥 1pt 라, 화면에서는 손가락보다 약 1.7배 간다).
     */
    fun scrollKey(sv: DeckServer) = "scroll:${sv.host}:${sv.port}"
    var scrollScale by remember { mutableFloatStateOf(prefs.getFloat(scrollKey(servers[serverIdx]), 1f)) }
    val sens = 2.0f

    var zoom by remember { mutableFloatStateOf(1f) }
    var cx by remember { mutableFloatStateOf(0.5f) }
    var cy by remember { mutableFloatStateOf(0.5f) }

    LaunchedEffect(token, serverIdx, streamPx, stats.connected, endedByUser) {
        if (!autoConnectAllowed(token, streamPx.first, stats.connected, endedByUser)) return@LaunchedEffect
        kotlinx.coroutines.delay(400)
        client.connect(servers[serverIdx].host, servers[serverIdx].port, token, streamPx.first, streamPx.second)
    }
    LaunchedEffect(zoom, cx, cy, stats.connected) {
        if (!stats.connected) return@LaunchedEffect
        val v = 1f / zoom
        client.sendView(cx - v / 2f, cy - v / 2f, v, v)
    }

    // 붙어 있는 동안 대상을 바꾼다. 전에는 전환 UI 가 ConnectOverlay 안에만 있었고
    // 그 오버레이는 «끊겼을 때만» 떠서, 붙어 있으면 바꿀 방법이 아예 없었다.
    //
    // 새 대상으로 **직접** 건다. `connect` 가 안에서 먼저 끊어 준다(keepLast — 오버레이가 깜빡이지 않는다).
    fun pickServer(i: Int) {
        if (i == serverIdx && stats.connected) return
        endedByUser = false
        serverIdx = i
        prefs.edit().putInt("server", serverIdx).apply()
        // 그 맥에서 마지막으로 고른 소리 — 접속 «전에» 넣어 둔다
        audioWanted = savedAudio(servers[i])
        scrollScale = prefs.getFloat(scrollKey(servers[i]), 1f)
        client.setAudioMode(audioWanted)
        if (token.isNotBlank() && streamPx.first > 0) {
            client.connect(servers[serverIdx].host, servers[serverIdx].port,
                           token, streamPx.first, streamPx.second)
        }
    }

    // 맥 선택 목록 — 세 그릇(세로 바·가로 독·연결 오버레이)이 같은 목록을 펼친다.
    val serverMenu: ServerMenu = { expanded, close ->
        ServerDropdown(expanded, close, servers, serverIdx, stats, token, ::pickServer)
    }

    fun toStream(off: Offset): Pair<Int, Int>? {
        val (sw, sh) = client.streamSize
        if (sw == 0 || sh == 0 || streamPx.first == 0) return null
        val scale = minOf(streamPx.first.toFloat() / sw, streamPx.second.toFloat() / sh)
        val ox = (streamPx.first - sw * scale) / 2f
        val oy = (streamPx.second - sh * scale) / 2f
        val x = ((off.x - ox) / scale).toInt()
        val y = ((off.y - oy) / scale).toInt()
        return if (x in 0 until sw && y in 0 until sh) x to y else null
    }

    fun send(block: InputBatch.() -> Unit) { client.sendInput(InputBatch().apply(block)) }

    // ── 띠의 ⌘ 칩이 «왼쪽 ⌘»인지 «오른쪽 ⌘»인지. 칩을 길게 누르면 바뀐다.
    //    왼쪽(기본)은 전과 같다 — 다음 키·클릭에 ⌘ 플래그만 싣는다.
    //    오른쪽은 맥에 «오른쪽 ⌘ 키를 누르고 있다»를 실제 키 이벤트(0x36)로 알린다.
    //    오른쪽 ⌘ 를 쥐고 있을 때만 켜지는 맥 앱(트랙패드 조작판 등)이 이 칩으로 켜지게 하려는 것이다.
    var cmdRight by remember { mutableStateOf(prefs.getBoolean("cmdRight", false)) }
    var cmdRightDown by remember { mutableStateOf(false) }
    LaunchedEffect(mods, cmdRight, stats.connected) {
        if (!stats.connected) { cmdRightDown = false; return@LaunchedEffect }   // 끊기면 맥이 스스로 놓는다
        val want = cmdRight && (mods and MacFlags.COMMAND) != 0
        if (want != cmdRightDown) {
            cmdRightDown = want
            // 뗄 때는 칩의 ⌘ 를 빼고 보낸다(물리 키보드로 쥔 것은 그대로 둔다).
            val held = if (want) mods or hwMods else (mods and MacFlags.COMMAND.inv()) or hwMods
            send { key(want, 0x36, held) }
        }
    }

    /**
     * 🚨 조합 중인 글자도 **맥에 바로 넣는다** — 바뀌면(안→않) ⌫ 로 지우고 다시 넣는다.
     *    전에는 완성될 때까지 폰 띠에만 두었다가 다음 글자·스페이스 때 보내서, 마지막 글자가
     *    스페이스를 쳐야 들어가고 그대로 Enter 면 빠졌다(2026-10-12 사용 중 발견). 맥에는 늘 확정 글자만 간다.
     */
    var shownComposing by remember { mutableIntStateOf(0) }
    fun showComposing(out: String) {
        val now = hangul.composing
        val back = shownComposing
        val put = out + now
        echoAdd(out)
        send {
            repeat(back) { key(true, MacKey.DELETE, 0); key(false, MacKey.DELETE, 0) }
            if (put.isNotEmpty()) text(put)
        }
        shownComposing = now.length
        composing = now
    }
    /** 조합을 끝낸다 — 글자는 이미 맥에 들어가 있으니 보낼 것은 없다. */
    fun commitComposing() { echoAdd(hangul.finish()); composing = ""; shownComposing = 0 }
    /** 조합을 끝내고 «방금 친 글자»도 비운다 — 커서가 다른 데로 가는 동작에서. */
    fun endTyping() { commitComposing(); echoBase = "" }

    // ── 클릭 — 켜 둔 모디파이어(⌘·opt·^·⇧)를 그 클릭에 싣는다(⌘-클릭 · ⇧-클릭 선택 확장).
    //    ⇧ 는 키보드에서처럼 한 번 쓰면 풀리고, ⌘·opt 는 칩을 끌 때까지 남는다.
    fun clickFlags() = (mods or hwMods) and (MacFlags.SHIFT or MacFlags.CONTROL or MacFlags.OPTION or MacFlags.COMMAND)
    fun consumeShift() { if ((mods and MacFlags.SHIFT) != 0) mods = mods and MacFlags.SHIFT.inv() }
    fun click() {
        endTyping()            // 클릭하면 커서가 옮겨 간다 — 이어 조합하면 엉뚱한 글자를 지운다
        val f = clickFlags()
        send { mouse(true, 0, f); mouse(false, 0, f) }
        consumeShift()
    }
    fun button(b: Int, down: Boolean) {
        send { mouse(down, b, clickFlags()) }
        if (!down) consumeShift()
    }


    /**
     * 받아쓰기 — 폰 음성 인식으로 친 글자를 맥으로 보낸다. 설계·실측은 input/Dictation.kt.
     * ⚠️ 람다 파라미터를 `text` 로 두면 안 된다 — `send { }` 안에서 `InputBatch.text` 와 겹쳐
     *    **경고 없이 멤버 쪽이 불린다**(이 프로젝트에서 이미 한 번 데인 함정).
     */
    val dictation = remember {
        Dictation(ctx) { said ->
            commitComposing()          // 한글 조합 중이면 먼저 확정 — 섞이면 글자가 깨진다
            echoAdd("$said ")
            send { text("$said ") }    // 마디 사이를 띄운다
        }
    }
    LaunchedEffect(dictation) { onDictation(dictation) }
    // 듣는 도중 한/영을 바꾸면 인식 언어도 따라간다.
    LaunchedEffect(korean) { dictation.retarget(if (korean) "ko-KR" else "en-US") }
    // 받아쓰는 동안 폰 스피커의 맥 소리를 0 으로 — 마이크가 그 소리를 받아쓰지 않게(디코딩은 계속)
    LaunchedEffect(dictation.listening) { client.setAudioDucked(dictation.listening) }
    DisposableEffect(dictation) { onDispose { dictation.destroy() } }
    val askMic = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) dictation.start(if (korean) "ko-KR" else "en-US")
    }
    fun toggleMic() {
        if (!dictation.hasPermission()) askMic.launch(Manifest.permission.RECORD_AUDIO)
        else dictation.toggle(if (korean) "ko-KR" else "en-US")
    }
    /** 듣는 중일 때 마이크 버튼 아래에 적을 한 마디 — 어느 엔진인지 감추지 않는다. */
    val micNote = when {
        !dictation.listening -> ""
        dictation.engine == DictationEngine.OnDevice -> "기기"
        else -> "망"
    }

    /**
     * 보는 영역 확대/이동. 스트림 위 핀치와 트랙패드 핀치가 **같은 함수**를 쓴다 —
     * 두 군데에 같은 계산을 두면 반드시 어긋난다(이번 세션에서 그 부류로 두 번 데였다).
     * @param fx,fy 제스처가 일어난 면 대비 이동 «비율» — 스트림이든 트랙패드든 크기가 달라도 같게 먹는다.
     */
    fun applyZoom(zoomChange: Float, fx: Float, fy: Float) {
        val nz = (zoom * zoomChange).coerceIn(1f, 6f)
        val v = 1f / nz
        zoom = nz
        cx = (cx - fx * v).coerceIn(v / 2f, 1f - v / 2f)
        cy = (cy - fy * v).coerceIn(v / 2f, 1f - v / 2f)
    }

    fun resetZoom() { zoom = 1f; cx = 0.5f; cy = 0.5f }

    // ── 디스플레이(맥 화면) 전환
    // 서버가 보내 준 목록에서 «지금 보여 주는 것»을 읽는다. 폰은 목록을 들고만 있고 판단은 서버가 한다.
    val curDisplay = stats.displays.firstOrNull { it.isCurrent }
    /** 화면이 하나뿐이면 태그를 숨긴다(null) — 눌러도 아무 일이 없는 컨트롤은 두지 않는다. */
    val displayName = if (stats.displays.size >= 2) curDisplay?.shortLabel ?: "?" else null
    fun nextDisplay() {
        val list = stats.displays
        if (list.size < 2) return
        val i = list.indexOfFirst { it.isCurrent }
        client.selectDisplay(list[(i + 1).mod(list.size)].id)
    }
    // 화면이 바뀌면 줌을 전체로 — 서버도 크롭을 전체로 되돌린다. 옛 화면 기준 좌표로 확대돼 있으면
    // 새 화면의 엉뚱한 곳을 잘라 달라고 하게 된다.
    LaunchedEffect(curDisplay?.id) { resetZoom() }

    /** 맥 제스처 단축키 — 방향키는 Control 만으로 안 먹고 Fn 이 필요하다(실측). */
    fun macGesture(code: Int) {
        val f = MacFlags.CONTROL or MacFlags.FN
        send { key(true, code, f); key(false, code, f) }
    }

    fun onKey(k: KeyDef) {
        when (val a = k.action) {
            is KeyAction.Mod -> { mods = mods xor a.flag; return }
            is KeyAction.HanYeong -> { commitComposing(); korean = !korean; return }
            is KeyAction.NumLayer -> { numLayer = !numLayer; return }
            is KeyAction.Ch -> {
                val shift = (mods and MacFlags.SHIFT) != 0
                val cmdish = (mods and (MacFlags.COMMAND or MacFlags.CONTROL or MacFlags.OPTION)) != 0
                if (korean && !cmdish) {
                    val raw = if (shift) a.ch.uppercaseChar() else a.ch
                    val jamo = Hangul.jamoFor(raw)
                    if (jamo != null) {
                        showComposing(hangul.input(jamo))
                        if (shift) mods = mods and MacFlags.SHIFT.inv()
                        return
                    }
                    commitComposing()
                }
                if (cmdish) {
                    endTyping()        // ⌘A·⌘V … — 무엇이 바뀌었는지 폰은 모른다
                    MacKey.forChar(a.ch)?.let { vk ->
                        val flags = mods or (if (shift) MacFlags.SHIFT else 0)
                        send { key(true, vk.first, flags); key(false, vk.first, flags) }
                    }
                } else {
                    // 글자는 항상 유니코드 — 키코드는 맥 IME 가 재해석한다
                    val t = (if (shift) MacKey.shiftChar(a.ch) else a.ch).toString()
                    commitComposing()
                    echoAdd(t)
                    send { text(t) }
                }
                if (shift) mods = mods and MacFlags.SHIFT.inv()
            }
            is KeyAction.Vk -> {
                if (a.code == MacKey.DELETE && hangul.hasComposing()) {
                    hangul.backspace()
                    if (hangul.reopened) {
                        // 뒤 자모를 다 지워 **앞 음절이 다시 열렸다.** 그 글자는 이미 맥에 있다 —
                        // 지운 조각만 맥에서 지우고, 앞 음절은 «조합 중»으로 표시만 되돌린다(다시 보내면 두 번 들어간다).
                        val back = shownComposing
                        send { repeat(back) { key(true, MacKey.DELETE, 0); key(false, MacKey.DELETE, 0) } }
                        shownComposing = hangul.composing.length
                        composing = hangul.composing
                        echoBase = echoBase.dropLast(1)
                    } else showComposing("")
                    return
                }
                val plainDelete = a.code == MacKey.DELETE &&
                    (mods and (MacFlags.COMMAND or MacFlags.CONTROL or MacFlags.OPTION)) == 0
                if (plainDelete) { commitComposing(); echoBase = echoBase.dropLast(1) }
                else endTyping()       // 방향키·Tab·Enter… — 커서가 옮겨 가니 조합은 여기서 끝
                send { key(true, a.code, mods); key(false, a.code, mods) }
                if ((mods and MacFlags.SHIFT) != 0) mods = mods and MacFlags.SHIFT.inv()
            }
            is KeyAction.Mouse -> Unit
        }
    }

    // ── 물리 키보드 (input/HwKeys.kt) — 화면 키보드의 onKey 와 같은 규칙, 모디파이어만 «쥐고 뗀다».
    fun onHwKey(e: KeyEvent): Boolean {
        if (showSetup) return false                 // 토큰 입력창에는 그대로 친다
        val down = e.action == KeyEvent.ACTION_DOWN
        val code = e.keyCode
        // Caps Lock 은 대소문자만. 잠금 상태는 안드로이드가 들고 있다(metaState) — 맥에는 안 보내고
        // (합성 Caps Lock 은 맥의 잠금 상태를 못 바꾼다) 글자 키에 ⇧ 로 얹는다.
        if (code == KeyEvent.KEYCODE_CAPS_LOCK) return true
        HwKeys.modOf(e)?.let { m ->
            if (e.repeatCount > 0) return true
            val cmdHeld = (hwMods and MacFlags.COMMAND) != 0
            if (m.flag == MacFlags.SHIFT) {
                if (down) shiftTapCandidate = cmdHeld
                else if (shiftTapCandidate && cmdHeld) oneShotShift = true
            } else shiftTapCandidate = false
            if (m.flag == MacFlags.COMMAND && !down) oneShotShift = false
            hwMods = if (down) hwMods or m.flag else hwMods and m.flag.inv()
            // ⌘·^·⌥ 를 쥐면 조합 중인 한글부터 확정 — 반쪽 글자가 단축키와 섞이지 않게
            if (down && (m.flag and (MacFlags.COMMAND or MacFlags.CONTROL or MacFlags.OPTION)) != 0) commitComposing()
            val held = hwMods
            send { key(down, m.mac, held) }
            return true
        }
        val k = HwKeys.keys[code] ?: return false
        // 누를 때 down+up 을 한 번에 보낸다. 꾹 누르면 안드로이드가 반복 down 을 주므로 맥도 반복된다
        // (합성 키는 맥이 스스로 반복해 주지 않는다). 떼기 패킷을 잃어도 키가 눌린 채 남지 않는다.
        if (!down) return true
        hwMods = HwKeys.reconcile(hwMods, e.metaState)   // 떼기 이벤트를 놓쳤어도 여기서 맞춘다
        shiftTapCandidate = false
        var f = hwMods or mods or (if (oneShotShift) MacFlags.SHIFT else 0)
        oneShotShift = false
        val capsOn = (e.metaState and KeyEvent.META_CAPS_LOCK_ON) != 0
        val letter = code in KeyEvent.KEYCODE_A..KeyEvent.KEYCODE_Z
        if (capsOn && letter && (f and (MacFlags.COMMAND or MacFlags.CONTROL or MacFlags.OPTION)) == 0) f = f or MacFlags.SHIFT
        // 🚨 물리 키보드는 화면 키보드와 달리 글자도 **키코드**로 보낸다 — 조합은 맥 입력기가 한다.
        //    그래야 ^Space 로 고른 한국어·일본어(히라가나 변환 후보창 포함)가 진짜 맥 키보드처럼 먹는다
        //    (2026-10-12: 유니코드로 보내면 맥 입력 소스를 바꿔도 아무 효과가 없었다).
        //    화면 키보드 쪽 조합 중인 글자가 있으면 먼저 확정한다.
        endTyping()
        // 맥의 진짜 방향키·내비 키는 Fn(+숫자패드) 플래그를 달고 온다. 없으면 ^← (스페이스 전환)·
        // ^↑ (미션 컨트롤) 같은 시스템 단축키가 안 먹는다(2026-10-12 실측 — 화면 칩의 macGesture 와 같은 함정).
        val g = f or HwKeys.extraFlags(k.mac)
        send { key(true, k.mac, g); key(false, k.mac, g) }
        consumeShift()
        return true
    }
    val hwHandler = object : HwKeyHandler {
        override fun onKey(e: KeyEvent) = onHwKey(e)
        override fun releaseAll() {
            if (hwMods == 0) return
            hwMods = 0
            send { key(false, 0x37, 0) }            // 모디파이어 하나를 flags=0 으로 떼면 맥이 전부 놓는다
        }
    }
    SideEffect { onHwKeys(hwHandler) }

    fun quick(name: String) = when (name) {
        "SP<" -> macGesture(MacKey.LEFT)
        "SP>" -> macGesture(MacKey.RIGHT)
        "MC" -> macGesture(MacKey.UP)
        "앱창" -> macGesture(MacKey.DOWN)
        else -> Unit
    }

    // 지역 함수를 그대로 sink 에서 부르면 이름이 겹쳐 자기를 다시 부른다(macGesture).
    val sendMacGesture: (Int) -> Unit = ::macGesture

    /**
     * 스트림 위 제스처. 판정은 [kr.joonlab.foldlab.ui.deckGestures] 한 곳에 있고,
     * 트랙패드와 다른 점만 [GestureProfile.stream] 으로 선언한다.
     */
    val streamSink = object : GestureSink {
        override fun placeCursor(at: Offset) {
            toStream(at)?.let { (x, y) -> send { moveAbs(x, y) } }
        }
        override fun scroll(dy: Int, dx: Int) { send { scroll(dy, dx) } }
        override fun zoom(change: Float, fx: Float, fy: Float) { applyZoom(change, fx, fy) }
        override fun macGesture(macKeyCode: Int) { sendMacGesture(macKeyCode) }
        override fun tap(at: Offset) {
            val pt = toStream(at) ?: return
            if (!tapClick) { send { moveAbs(pt.first, pt.second) }; return }
            endTyping()
            val f = clickFlags()
            send { moveAbs(pt.first, pt.second); mouse(true, 0, f); mouse(false, 0, f) }
            consumeShift()
        }
    }
    val streamGestures: Modifier = Modifier.deckGestures(
        GestureProfile.stream(
            invertScroll = invertScroll,
            zoomLevel = zoom,
            tapEnabled = absMode || tapClick,
            scrollScale = scrollScale
        ),
        streamSink
    )

    /** 독이 열려 있어 손잡이 줄이 «방금 친 글자»를 보여 주는 중 — 아래 조합 말풍선은 겹치니 끈다. */
    val echoInDock = landscape && dock != DockState.Collapsed && dockHidden == null
    val liftTarget = if (landscape && dock == DockState.FullKeyboard && dockHidden == null && liftOn && fullDockPx > 0)
        fullDockPx + with(LocalDensity.current) { 10.dp.roundToPx() } else 0
    val liftPx by animateIntAsState(liftTarget, tween(160), label = "lift")

    @Composable
    fun StreamBox(modifier: Modifier) {
        Box(
            modifier
                .background(Color.Black)
                .onSizeChanged { streamPx = it.width to it.height; client.updateViewport(it.width, it.height) }
        ) {
            // 화면과 그 위 제스처만 민다(같이 밀어야 누른 자리가 맞는다). 배지·알림은 제자리에 둔다.
            Box(Modifier.fillMaxSize().offset { IntOffset(0, -liftPx) }.then(streamGestures)) {
                StreamSurface(client, Modifier.fillMaxSize())
            }
            ModeBadge(korean, mods or hwMods or (if (oneShotShift) MacFlags.SHIFT else 0), macIme = hwKeyboard, modifier = Modifier.align(Alignment.TopEnd).padding(6.dp))
            if (landscape) {
                TelemetryPill(stats, servers[serverIdx].name,
                              Modifier.align(Alignment.TopStart).padding(6.dp))
            }
            // 아래쪽 알림 띠 — 색으로 무엇인지 가른다.
            //   초록 = 받아쓰는 중(아직 안 보낸 말) · 머스타드 = 한글 조합 중 · 빨강 = 알림
            val hint: Pair<String, Color>? = when {
                dictation.partial.isNotEmpty() -> dictation.partial to DeckColors.ok
                composing.isNotEmpty() && !echoInDock -> composing to DeckColors.accent
                dictation.message != null -> dictation.message!! to DeckColors.bad
                audioNote != null -> audioNote!! to DeckColors.bad
                else -> null
            }
            if (hint != null) {
                Box(
                    Modifier.align(Alignment.BottomCenter).padding(10.dp)
                        .clip(RoundedCornerShape(4.dp)).background(hint.second)
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                ) {
                    Text(hint.first, color = DeckColors.bg, fontSize = 15.sp,
                         fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold,
                         maxLines = 2)
                }
            }
            if (!stats.connected) {
                ConnectOverlay(servers[serverIdx], log, serverMenu,
                    onConnect = {
                        endedByUser = false
                        if (token.isBlank()) showSetup = true
                        else client.connect(servers[serverIdx].host, servers[serverIdx].port,
                                            token, streamPx.first, streamPx.second)
                    },
                    onSetup = { showSetup = true },
                    onAudio = { showAudio = true })
            }
        }
    }

    // 칩 목록. **id 는 고정, label 만 상태를 따라 바뀐다** — 둘을 겸하면 라벨이 바뀌는 칩이
    // 자기 식별자를 잃는다(zone 칩이 한 번만 먹던 버그, 2026-09-22).
    val chips = listOf(
        ChipSpec("SP<", "SP<"), ChipSpec("SP>", "SP>"), ChipSpec("MC", "MC"), ChipSpec("앱창", "앱창"),
        ChipSpec("zone", zone.label, zone != InputZone.Off),
        ChipSpec("abs", "ABS", absMode),
        ChipSpec("han", "한/영", korean),
        ChipSpec("tap", "TAP", tapClick),
        ChipSpec("cmd", if (cmdRight) "⌘R" else "⌘", (mods and MacFlags.COMMAND) != 0, hold = true),
        ChipSpec("opt", "opt", (mods and MacFlags.OPTION) != 0),
        ChipSpec("zoom", if (zoom > 1.02f) "⤢%.1fx".format(zoom) else "⤢1x", zoom > 1.02f),
        ChipSpec("invert", "↕반전", invertScroll),
        ChipSpec("scr", "스크롤 %sx".format(if (scrollScale == 1f) "1" else scrollScale.toString()), scrollScale != 1f),
        audioChip(stats, audioWanted),
        ChipSpec("sync", "SYNC"),
        ChipSpec("end", "END")
    )
    val onChip: (String) -> Unit = { id ->
        when (id) {
            "SP<", "SP>", "MC", "앱창" -> quick(id)
            "zone" -> zone = zone.next()
            "abs" -> absMode = !absMode
            "han" -> { commitComposing(); korean = !korean }
            "tap" -> tapClick = !tapClick
            "cmd" -> mods = mods xor MacFlags.COMMAND
            // 길게 = 왼쪽 ⌘ ↔ 오른쪽 ⌘. 켜 둔 채 바꾸면 헷갈리므로 먼저 끈다.
            "cmd$CHIP_HOLD" -> {
                mods = mods and MacFlags.COMMAND.inv()
                cmdRight = !cmdRight
                prefs.edit().putBoolean("cmdRight", cmdRight).apply()
            }
            "opt" -> mods = mods xor MacFlags.OPTION
            "invert" -> invertScroll = !invertScroll
            "scr" -> {
                scrollScale = when { scrollScale > 0.9f -> 0.7f; scrollScale > 0.6f -> 0.5f; scrollScale > 0.4f -> 0.35f; else -> 1f }
                prefs.edit().putFloat(scrollKey(servers[serverIdx]), scrollScale).apply()
            }
            "sync" -> client.requestKeyframe()
            // 탭 = 맥 → 폰 → 둘 순환 · 길게 = 소리 설정
            "audio" -> {
                if (stats.connected && stats.audioCaps?.playable != true)
                    audioNote = "이 맥의 deckd 는 소리를 못 보낸다(옛 버전·--no-audio) — 길게 눌러 설정"
                else pickAudio(audioWanted.next())
            }
            "audio$CHIP_HOLD" -> showAudio = true
            "end" -> { endedByUser = true; client.disconnect() }
            // 더블탭을 «맥 더블클릭»에 내줬으므로, 전체 보기로 돌아오는 길은 이 칩 하나다.
            "zoom" -> when {
                zoom < 1.3f -> zoom = 1.5f
                zoom < 1.8f -> zoom = 2f
                zoom < 2.5f -> zoom = 3f
                else -> resetZoom()
            }
            else -> Unit
        }
    }

    // ── 배치
    if (landscape) {
        // 가로로 돌리는 건 «크게 보겠다»는 뜻 — 기본은 안 가린다
        Box(Modifier.fillMaxSize().background(DeckColors.bg).safeDrawingPadding()) {
            StreamBox(Modifier.fillMaxSize())
            FloatingDock(
                state = dock, onState = { setDock(it) },
                reopenAs = dockLast,
                hiddenEdge = dockHidden, onHide = { dockHidden = it },
                echo = if (hwKeyboard) "" else echoBase + composing,
                lift = liftOn,
                onLift = { liftOn = !liftOn; prefs.edit().putBoolean("lift", liftOn).apply() },
                onFullHeight = { fullDockPx = it },
                korean = korean, activeMods = mods, sensitivity = sens,
                onKey = ::onKey,
                onMove = { dx, dy -> send { moveRel(dx, dy) } },
                onScroll = { dy, dx -> send { scroll(dy, dx) } },
                onClick = ::click,
                onButton = ::button,
                onZoom = ::applyZoom,
                onMacGesture = ::macGesture,
                zoomLevel = zoom,
                onMic = ::toggleMic,
                micOn = dictation.listening,
                micNote = micNote,
                cmdRight = cmdRight,
                onTouches = if (cmdRightDown) ({ n, x, y, a -> send { touch(n, x, y, a) } }) else null,
                // ⚠️ zone 은 뺀다 — 세로 배치(스트림/키보드/패드 비율)를 고르는 토글이라
                //    가로에서는 아무 효과가 없다. 죽은 컨트롤을 보여 주면 «눌렀는데 안 된다»가 된다.
                // 제스처 칩(SP< SP> MC 앱창)도 이 목록이 나른다 — onChip 이 이미 quick() 으로 보낸다.
                chips = chips.filterNot { it.id == "zone" },
                onChip = onChip,
                serverName = servers[serverIdx].name,
                connected = stats.connected,
                serverMenu = serverMenu,
                displayName = displayName,
                onDisplayTap = ::nextDisplay
            )
        }
    } else {
        Column(Modifier.fillMaxSize().background(DeckColors.bg).safeDrawingPadding()) {
            StreamBox(Modifier.fillMaxWidth().weight(1f))
            TelemetryBar(stats, chips, onChip, Modifier.fillMaxWidth().height(22.dp),
                         serverName = servers[serverIdx].name, serverMenu = serverMenu,
                         displayName = displayName, onDisplayTap = ::nextDisplay)
            if (zone == InputZone.Full) {
                // 간격·글자를 줄여 키보드가 차지하던 높이를 트랙패드로 넘겼다.
                if (folded) {
                    CyberdeckKeyboardCompact(korean, mods, numLayer, ::onKey,
                        Modifier.fillMaxWidth().weight(0.80f))
                } else {
                    CyberdeckKeyboard(korean, mods, ::onKey, Modifier.fillMaxWidth().weight(0.62f))
                }
            }
            if (zone != InputZone.Off) {
                TrackpadStrip(
                    sensitivity = sens,
                    onMove = { dx, dy -> send { moveRel(dx, dy) } },
                    onScroll = { dy, dx -> send { scroll(dy, dx) } },
                    onClick = ::click,
                    onButton = ::button,
                    onZoom = ::applyZoom,
                    onMacGesture = ::macGesture,
                    zoomLevel = zoom,
                    onMic = ::toggleMic,
                    micOn = dictation.listening,
                    micNote = micNote,
                    // ⌘R 을 쥐고 있는 동안만 접촉을 맥에 알린다(맥의 조작판 앱이 구획으로 쓴다).
                    // 따로 떼어 낸 배치로 보낸다 — 옛 deckd 는 모르는 종류가 든 배치를 통째로 버린다.
                    onTouches = if (cmdRightDown) ({ n, x, y, a -> send { touch(n, x, y, a) } }) else null,
                    modifier = Modifier.fillMaxWidth()
                        .weight(
                            when {
                                zone == InputZone.PadOnly -> 0.60f
                                folded -> 0.45f   // 커버는 압축 키보드가 5행이라 패드를 조금 더 준다
                                else -> 0.36f
                            }
                        )
                        .padding(horizontal = 2.dp, vertical = 1.dp),
                    compact = folded
                )
            }
        }
    }

    // 서버가 못 들어준 경우를 알린다(AUDIO_STATE bit2·bit3)
    val aState = stats.audioState
    LaunchedEffect(aState?.flags, aState?.mode, audioWanted) {
        if (aState == null) return@LaunchedEffect
        if (audioWanted == AudioMode.Device && aState.mode == AudioMode.Device.wire && aState.muteFailed)
            audioNote = "맥 음소거를 못 했다 — 맥에서도 소리가 난다"
        else if (audioWanted != AudioMode.Mac && aState.unavailable)
            audioNote = "이 맥은 지금 소리를 못 보낸다"
    }

    if (showAudio) {
        AudioDialog(servers[serverIdx], audioWanted, stats, onPick = { pickAudio(it) },
                    onDismiss = { showAudio = false })
    }

    if (showSetup) {
        TokenDialog(token, servers[serverIdx], onDismiss = { showSetup = false }) { t ->
            token = t.trim(); prefs.edit().putString("token", token).apply(); showSetup = false
            endedByUser = false
            if (token.isNotBlank())
                client.connect(servers[serverIdx].host, servers[serverIdx].port,
                               token, streamPx.first, streamPx.second)
        }
    }
}

/**
 * 스트림 우상단 상태 배지.
 *
 * 맥 화면을 보는 동안에는 키캡을 안 보게 되므로 «지금 무슨 상태인가»를 시선이 가 있는 자리에 둔다.
 * 한/영 + **지금 눌려 있는 모디파이어**. PAD·화면만 모드에서는 키보드가 아예 없어 여기가 유일한 표시다.
 */
@Composable
private fun ModeBadge(korean: Boolean, mods: Int, macIme: Boolean = false, modifier: Modifier) {
    // `opt` 는 글자라 글리프끼리 붙여 놓으면 읽히지 않는다 — 사이를 띄운다.
    val active = buildList {
        if (mods and MacFlags.SHIFT != 0) add("⇧")
        if (mods and MacFlags.CONTROL != 0) add("^")
        if (mods and MacFlags.OPTION != 0) add("opt")
        if (mods and MacFlags.COMMAND != 0) add("⌘")
    }.joinToString(" ")
    Row(modifier, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        // 물리 키보드는 맥 입력기로 친다 — 폰의 한/EN 이 아니라 맥 메뉴바의 입력 소스가 기준이다.
        if (macIme) BadgePill("⌨ 맥 입력기", false, "badge:mode")
        else BadgePill(if (korean) "한" else "EN", korean, "badge:mode")
        if (active.isNotEmpty()) BadgePill(active, true, "badge:mods")
    }
}

@Composable
private fun BadgePill(text: String, on: Boolean, tag: String) {
    Box(
        Modifier.testTag(tag)
            .clip(RoundedCornerShape(4.dp))
            .background(if (on) DeckColors.accent else Color(0x99202631))
            .padding(horizontal = 7.dp, vertical = 2.dp)
    ) {
        Text(text,
             color = if (on) DeckColors.bg else DeckColors.textDim,
             fontSize = 12.sp, fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold)
    }
}

/**
 * 스트림 위에 얹는 상태 알약. 서버 이름도 여기 넣는다 — 가로(전체화면)에는 텔레메트리 줄이 없어서
 * 「어느 맥에 붙었나」를 볼 데가 없었다.
 *
 * ⚠️ **여기에 탭을 달지 않는다.** 스트림 위 오버레이라 빗나간 탭이 그대로 맥으로 가 클릭이 된다
 *    (2026-09-22 실제로 한 번 냈다). 전환은 세로 텔레메트리 줄의 서버 표시에서 한다.
 */
@Composable
private fun TelemetryPill(stats: DeckStats, serverName: String, modifier: Modifier) {
    Box(
        modifier.clip(RoundedCornerShape(10.dp)).background(Color(0xB30D1117))
            .padding(horizontal = 9.dp, vertical = 4.dp)
    ) {
        Text(
            if (stats.connected)
                // 맥 메뉴바 왼쪽(앱 메뉴)을 덮는 자리라 짧게 쓴다. 비트레이트는 세로 텔레메트리 줄에 있다.
                "%s · %dms · %dfps".format(serverName, stats.latencyMs, stats.fps)
            else "$serverName · 연결 안 됨",
            color = if (stats.connected) DeckColors.textDim else DeckColors.bad,
            fontSize = 10.sp, fontFamily = FontFamily.Monospace, maxLines = 1
        )
    }
}

@Composable
private fun StreamSurface(client: DeckClient, modifier: Modifier) {
    AndroidView(modifier = modifier, factory = { ctx ->
        SurfaceView(ctx).apply {
            holder.addCallback(object : SurfaceHolder.Callback {
                override fun surfaceCreated(h: SurfaceHolder) { client.attachSurface(h.surface) }
                override fun surfaceChanged(h: SurfaceHolder, f: Int, w: Int, ht: Int) { client.attachSurface(h.surface) }
                override fun surfaceDestroyed(h: SurfaceHolder) { client.attachSurface(null) }
            })
        }
    })
}

/**
 * 맥 선택 드롭다운. 열려 있는 동안 2초마다 각 맥에 PING 을 쏴 «응답 ms / 응답 없음»을 붙인다.
 * 붙어 있는 맥은 쏘지 않고 스트림의 net ms 를 쓴다 — [probeDeck] 주석 참고.
 */
@Composable
private fun ServerDropdown(
    expanded: Boolean, close: () -> Unit,
    servers: List<DeckServer>, current: Int, stats: DeckStats, token: String,
    onPick: (Int) -> Unit
) {
    var rtt by remember { mutableStateOf<Map<Int, Int?>>(emptyMap()) }
    LaunchedEffect(expanded, current, stats.connected, token) {
        if (!expanded || token.isBlank()) return@LaunchedEffect
        while (true) {
            rtt = kotlinx.coroutines.coroutineScope {
                servers.indices.filterNot { it == current && stats.connected }
                    .map { i -> i to async { probeDeck(servers[i].host, servers[i].port, token) } }
                    .associate { (i, d) -> i to d.await() }
            }
            kotlinx.coroutines.delay(2000)
        }
    }
    DropdownMenu(expanded = expanded, onDismissRequest = close,
                 modifier = Modifier.background(DeckColors.bg)) {
        servers.forEachIndexed { i, sv ->
            val live = i == current && stats.connected
            val ms = if (live) stats.latencyMs else rtt[i]
            val (mark, color) = when {
                live || ms != null -> "● ${ms}ms" to DeckColors.ok
                i !in rtt -> "…" to DeckColors.textDim
                else -> "○ 응답 없음" to DeckColors.textDim
            }
            DropdownMenuItem(
                modifier = Modifier.testTag("server:${sv.name}"),
                onClick = { close(); onPick(i) },
                text = {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(if (i == current) "✓" else " ", color = DeckColors.accent,
                             fontFamily = FontFamily.Monospace, fontSize = 13.sp,
                             modifier = Modifier.width(18.dp))
                        Column(Modifier.width(96.dp)) {
                            Text(sv.name, color = DeckColors.text, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                            Text(sv.host, color = DeckColors.textDim, fontSize = 9.sp, fontFamily = FontFamily.Monospace)
                        }
                        Text(mark, color = color, fontSize = 11.sp, fontFamily = FontFamily.Monospace)
                    }
                }
            )
        }
    }
}

/**
 * 소리 칩. 표시는 **서버가 알려 준 적용 값(AUDIO_STATE)** 기준이다 — 고른 값과 다르면 «…»(맞추는 중).
 *   소리:맥 · 소리:폰 · 소리:둘 · 소리:폰! (맥 음소거 실패) · 소리:불가 (서버가 못 보냄)
 * 오디오를 모르는 옛 deckd 에 붙어 있으면 «소리:맥» 으로 고정하고 흐리게 둔다.
 * 끊겨 있으면 그 맥에 고른 값을 보여 준다(다음 접속 때 보낼 값).
 */
internal fun audioChip(stats: DeckStats, wanted: AudioMode): ChipSpec {
    val caps = stats.audioCaps
    val usable = stats.connected && caps?.playable == true
    val st = stats.audioState
    val label = when {
        !stats.connected -> "소리:" + wanted.short
        !usable -> "소리:" + AudioMode.Mac.short
        wanted != AudioMode.Mac && st?.unavailable == true -> "소리:불가"
        st == null -> "소리:" + wanted.short + if (wanted != AudioMode.Mac) "…" else ""
        st.applied != wanted -> "소리:" + st.applied.short + "…"
        st.applied == AudioMode.Device && st.muteFailed -> "소리:폰!"
        else -> "소리:" + st.applied.short
    }
    val on = usable && st != null && st.applied != AudioMode.Mac
    return ChipSpec("audio", label, on = on, enabled = !stats.connected || usable, hold = true)
}

/**
 * 소리 설정 — 칩을 길게 누르거나 연결 화면의 «소리 설정». 고른 값은 **이 맥에만** 적용·기억된다.
 */
@Composable
private fun AudioDialog(
    server: DeckServer, wanted: AudioMode, stats: DeckStats,
    onPick: (AudioMode) -> Unit, onDismiss: () -> Unit
) {
    val caps = stats.audioCaps
    val oldServer = stats.connected && caps?.playable != true
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("소리 — ${server.name}") },
        text = {
            Column(Modifier.testTag("audio:dialog")) {
                if (oldServer) {
                    Text("이 맥의 deckd 는 소리를 못 보낸다(옛 버전이거나 --no-audio). 맥에서만 난다.",
                         fontSize = 12.sp, color = DeckColors.bad)
                    Spacer(Modifier.height(8.dp))
                }
                listOf(
                    AudioMode.Mac to "지금까지처럼 맥 스피커로. 소리를 안 보낸다",
                    AudioMode.Device to "맥 소리를 이 폰으로 받고 맥은 음소거(끊기면 원래대로)",
                    AudioMode.Both to "이 폰으로 받고 맥에서도 그대로 난다"
                ).forEach { (m, desc) ->
                    val enabled = !oldServer || m == AudioMode.Mac
                    Row(
                        Modifier.fillMaxWidth().testTag("audio:${m.name}")
                            .clip(RoundedCornerShape(4.dp))
                            .then(if (enabled) Modifier.clickable { onPick(m) } else Modifier)
                            .padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(selected = m == wanted, onClick = if (enabled) ({ onPick(m) }) else null, enabled = enabled)
                        Column {
                            Text(m.label, fontSize = 14.sp, fontWeight = FontWeight.Bold,
                                 color = if (enabled) DeckColors.text else DeckColors.textDim)
                            Text(desc, fontSize = 11.sp, color = DeckColors.textDim)
                        }
                    }
                }
                if (stats.connected && caps?.playable == true && !caps.canMuteMac) {
                    Text("이 맥의 출력 장치는 음소거를 못 한다 — «이 기기로»여도 맥에서 소리가 난다",
                         fontSize = 11.sp, color = DeckColors.warn)
                }
                Spacer(Modifier.height(6.dp))
                val st = stats.audioState
                val a = stats.audio
                Text(
                    buildString {
                        append(if (!stats.connected) "연결 안 됨 — 다음 접속 때 적용" else
                            "맥 적용: " + (st?.applied?.label ?: "확인 전") +
                            (if (st?.macMuted == true) " · 맥 조용함" else "") +
                            (if (st?.unavailable == true) " · 소리 못 보냄" else ""))
                        if (a != null) append("\n버퍼 ${a.levelMs}ms/목표 ${a.targetMs}ms · 늦음 ${a.late} · 메움 ${a.concealed}")
                    },
                    fontSize = 10.sp, fontFamily = FontFamily.Monospace, color = DeckColors.textDim,
                    modifier = Modifier.testTag("audio:status")
                )
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("닫기") } }
    )
}

@Composable
private fun ConnectOverlay(
    server: DeckServer, log: String, serverMenu: ServerMenu,
    onConnect: () -> Unit, onSetup: () -> Unit, onAudio: () -> Unit = {}
) {
    var open by remember { mutableStateOf(false) }
    Column(
        Modifier.fillMaxSize().background(Color(0xCC0D1117)),
        verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Text("사이버덱", color = DeckColors.accent, fontSize = 26.sp,
             fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(4.dp))
        Text("연결 안 됨", color = DeckColors.textDim, fontSize = 12.sp, fontFamily = FontFamily.Monospace)
        Spacer(Modifier.height(18.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box {
                OutlinedButton(onClick = { open = true }) {
                    Text("${server.name}  ${server.host}  ▾", fontFamily = FontFamily.Monospace, fontSize = 12.sp)
                }
                serverMenu(open) { open = false }
            }
            Button(onClick = onConnect) { Text("접속") }
        }
        Spacer(Modifier.height(8.dp))
        Row {
            TextButton(onClick = onSetup) { Text("토큰 설정", fontSize = 12.sp) }
            TextButton(onClick = onAudio, modifier = Modifier.testTag("overlay:audio")) { Text("소리 설정", fontSize = 12.sp) }
        }
        if (log.isNotEmpty()) {
            Spacer(Modifier.height(10.dp))
            Text(log, color = DeckColors.textDim, fontSize = 10.sp, fontFamily = FontFamily.Monospace)
        }
    }
}

@Composable
private fun TokenDialog(
    initial: String, server: DeckServer,
    onDismiss: () -> Unit, onSave: (String) -> Unit
) {
    var t by remember { mutableStateOf(initial) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("deckd 토큰") },
        text = {
            Column {
                Text("맥에서:  cat ~/.config/deckd/token",
                     fontSize = 11.sp, fontFamily = FontFamily.Monospace, color = DeckColors.textDim)
                Spacer(Modifier.height(8.dp))
                OutlinedTextField(value = t, onValueChange = { t = it }, singleLine = true,
                    textStyle = androidx.compose.ui.text.TextStyle(
                        fontFamily = FontFamily.Monospace, fontSize = 12.sp))
                Spacer(Modifier.height(6.dp))
                Text("대상: ${server.name} ${server.host}:${server.port}",
                     fontSize = 10.sp, fontFamily = FontFamily.Monospace, color = DeckColors.textDim)
            }
        },
        confirmButton = { TextButton(onClick = { onSave(t) }) { Text("저장하고 접속") } },
        dismissButton = { TextButton(onClick = onDismiss) { Text("취소") } }
    )
}
