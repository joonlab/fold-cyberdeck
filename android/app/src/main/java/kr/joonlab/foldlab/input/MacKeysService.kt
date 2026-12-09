package kr.joonlab.foldlab.input

import android.accessibilityservice.AccessibilityService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * 「맥 단축키」 — 폰 전체에서 맥 배열 키보드를 맥 습관대로 쓰게 하는 접근성 서비스.
 *
 * 전제(폰 설정, 2026-10-12): 하드웨어 키보드 → 키 직접 설정 → **Cmd = Ctrl**. 그래서 ⌘C·⌘V·⌘Z·⌘A·⌘W·⌘T
 * 같은 «앱 안 단축키»는 안드로이드가 Ctrl 조합으로 이미 처리한다. 이 서비스는 **Ctrl 로는 안 되는 것**만 맡는다.
 * ⌘ 는 스캔코드(125·126)로 알아본다 — 키코드는 CTRL 로 바뀌어 오므로 진짜 Control(29)과 가르려면 이것뿐이다.
 *
 * | 조합 | 동작 |
 * |---|---|
 * | ⌘ 쥔 채 ⇧ 톡 → S | 스크린샷. 이 키보드는 ⌘+⇧ 를 같이 쥐면 글자 신호를 안 보낸다(펌웨어) — 그래서 «톡» |
 * | ⌘Tab | 직전 앱. ⌘ 를 쥔 채 Tab 을 또 누르면 최근 앱 화면 |
 * | ⌘H | 홈 |
 * | ⌥← / ⌥→ | 단어 단위 이동 (⇧ 를 더하면 선택) |
 * | ⌘← / ⌘→ | 줄 처음 / 끝 (⇧ 를 더하면 선택) |
 * | ⌘↑ / ⌘↓ | 글 처음 / 끝 |
 * | ⌥⌫ / ⌘⌫ | 앞 단어 / 줄 처음까지 지우기 (선택이 있으면 선택만) |
 *
 * 사이버덱이 앞에 있으면 손대지 않는다 — 그때 키는 맥으로 가야 한다.
 */
class MacKeysService : AccessibilityService() {

    companion object {
        private const val TAG = "MacKeys"
        /** 사이버덱(MainActivity)이 앞에 있다 — onResume/onPause 가 켠다. */
        @Volatile var deckInFront = false
        private val CMD_SCANS = setOf(125, 126)
        private val ALT_SCANS = setOf(56, 100)
        private val SHIFT_SCANS = setOf(42, 54)
        /** adb 로 동작만 시험할 때(물리 키를 흘릴 수 없다). `am broadcast -a kr.joonlab.foldlab.MACKEYS --es act screenshot` */
        const val TEST_ACTION = "kr.joonlab.foldlab.MACKEYS"
    }

    private var cmd = false
    private var alt = false
    private var shift = false
    /** ⌘ 쥔 채 ⇧ 를 눌렀다 뗐다 → 다음 키 하나에 ⇧ */
    private var shiftTapCandidate = false
    private var oneShotShift = false
    /** 이번 ⌘ 쥠에서 Tab 을 몇 번 눌렀나 — 첫 번째 = 직전 앱, 그 다음 = 최근 앱 화면 */
    private var tabsThisHold = 0
    /** «누른 키를 먹었다»면 그 키의 떼기도 먹는다(앱이 떼기만 받으면 이상하게 군다). */
    private val swallowedUps = HashSet<Int>()
    private val main = Handler(Looper.getMainLooper())

    private val test = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) { run(i.getStringExtra("act") ?: return) }
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        registerReceiver(test, IntentFilter(TEST_ACTION), Context.RECEIVER_EXPORTED)
        Log.i(TAG, "연결됨")
    }

    override fun onDestroy() {
        runCatching { unregisterReceiver(test) }
        super.onDestroy()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) = Unit
    override fun onInterrupt() = Unit

    override fun onKeyEvent(e: KeyEvent): Boolean {
        val down = e.action == KeyEvent.ACTION_DOWN
        val sc = e.scanCode
        // 모디파이어 상태는 사이버덱이 앞이어도 따라간다 — 앱을 오가는 사이 쥔 채로 넘어올 수 있다.
        when (sc) {
            in CMD_SCANS -> {
                if (e.repeatCount == 0) { cmd = down; if (!down) { oneShotShift = false; tabsThisHold = 0 } }
                shiftTapCandidate = false
                return false
            }
            in SHIFT_SCANS -> {
                if (e.repeatCount == 0) {
                    if (down) shiftTapCandidate = cmd
                    else if (shiftTapCandidate && cmd) oneShotShift = true
                    shift = down
                }
                return false
            }
            in ALT_SCANS -> { if (e.repeatCount == 0) alt = down; shiftTapCandidate = false; return false }
        }
        if (deckInFront) return false
        if (!down) return swallowedUps.remove(e.keyCode)
        shiftTapCandidate = false

        val withShift = shift || oneShotShift
        val act: String? = when {
            cmd && e.keyCode == KeyEvent.KEYCODE_S && oneShotShift -> "screenshot"
            cmd && e.keyCode == KeyEvent.KEYCODE_TAB -> if (tabsThisHold++ == 0) "lastapp" else "recents"
            cmd && e.keyCode == KeyEvent.KEYCODE_H -> "home"
            cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_LEFT -> if (withShift) "linestart+" else "linestart"
            cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_RIGHT -> if (withShift) "lineend+" else "lineend"
            cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_UP -> if (withShift) "docstart+" else "docstart"
            cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_DOWN -> if (withShift) "docend+" else "docend"
            cmd && e.keyCode == KeyEvent.KEYCODE_DEL -> "delline"
            alt && !cmd && e.keyCode == KeyEvent.KEYCODE_DEL -> "delword"
            alt && !cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_LEFT -> if (withShift) "wordprev+" else "wordprev"
            alt && !cmd && e.keyCode == KeyEvent.KEYCODE_DPAD_RIGHT -> if (withShift) "wordnext+" else "wordnext"
            else -> null
        }
        oneShotShift = false
        if (act == null) return false
        // 커서 이동은 꾹 누르면 반복돼야 한다. 나머지(스크린샷·앱 전환)는 처음 한 번만.
        val movement = act.startsWith("line") || act.startsWith("word") || act.startsWith("doc") || act.startsWith("del")
        if (e.repeatCount == 0 || movement) run(act)
        swallowedUps.add(e.keyCode)
        return true
    }

    private fun run(act: String) {
        Log.i(TAG, "→ $act")
        when (act) {
            "screenshot" -> performGlobalAction(GLOBAL_ACTION_TAKE_SCREENSHOT)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            // 최근 앱 화면을 두 번 빨리 열면 직전 앱으로 넘어간다(안드로이드 표준 동작)
            "lastapp" -> {
                performGlobalAction(GLOBAL_ACTION_RECENTS)
                main.postDelayed({ performGlobalAction(GLOBAL_ACTION_RECENTS) }, 120)
            }
            "delword", "delline" -> sendEditKey(act)
            else -> if (!sendEditKey(act)) moveCursor(act)
        }
    }

    /**
     * ★ 1순위 — 편집칸의 입력 연결로 **안드로이드 편집 키를 직접 보낸다**(API 33+, flagInputMethodEditor).
     * 맥 조합을 안드로이드 편집기가 원래 아는 키로 옮긴다: ⌥← → Ctrl+←, ⌘← → Home, ⌘↑ → Ctrl+Home.
     *
     * 🚨 삼성 노트 편집칸은 접근성에 커서 위치를 -1 로만 내놓고 SET_SELECTION 을 «성공»이라 답한 뒤
     *    무시한다(2026-10-12 실측). 키를 넣는 길은 키보드 앱과 같아서 이런 편집기도 받는다.
     */
    private fun sendEditKey(act: String): Boolean {
        val ic = inputMethod?.currentInputConnection ?: run { Log.w(TAG, "  입력 연결 없음"); return false }
        val t0 = android.os.SystemClock.uptimeMillis()
        fun key(code: Int, meta: Int) {
            ic.sendKeyEvent(KeyEvent(t0, t0, KeyEvent.ACTION_DOWN, code, 0, meta))
            ic.sendKeyEvent(KeyEvent(t0, t0, KeyEvent.ACTION_UP, code, 0, meta))
        }
        // 지우기 = «그만큼 선택 → ⌫». 이미 선택이 있으면 맥처럼 그것만 지운다.
        // 줄 처음에서 ⌘⌫ 면 선택이 비어 ⌫ 가 앞 줄바꿈을 지운다 — 맥도 그렇다.
        if (act == "delword" || act == "delline") {
            val sel = ic.getSurroundingText(0, 0, 0)
            if (sel == null || sel.selectionStart == sel.selectionEnd) {
                val shift = KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
                if (act == "delword") key(KeyEvent.KEYCODE_DPAD_LEFT, shift or KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON)
                else key(KeyEvent.KEYCODE_MOVE_HOME, shift)
            }
            key(KeyEvent.KEYCODE_DEL, 0)
            return true
        }
        val extend = act.endsWith("+")
        val (code, ctrl) = when (act.removeSuffix("+")) {
            "wordprev" -> KeyEvent.KEYCODE_DPAD_LEFT to true
            "wordnext" -> KeyEvent.KEYCODE_DPAD_RIGHT to true
            "linestart" -> KeyEvent.KEYCODE_MOVE_HOME to false
            "lineend" -> KeyEvent.KEYCODE_MOVE_END to false
            "docstart" -> KeyEvent.KEYCODE_MOVE_HOME to true
            "docend" -> KeyEvent.KEYCODE_MOVE_END to true
            else -> return false
        }
        var meta = 0
        if (ctrl) meta = meta or KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON
        if (extend) meta = meta or KeyEvent.META_SHIFT_ON or KeyEvent.META_SHIFT_LEFT_ON
        val t = android.os.SystemClock.uptimeMillis()
        ic.sendKeyEvent(KeyEvent(t, t, KeyEvent.ACTION_DOWN, code, 0, meta))
        ic.sendKeyEvent(KeyEvent(t, t, KeyEvent.ACTION_UP, code, 0, meta))
        return true
    }

    /**
     * 입력칸 커서 이동. 앱에 키를 넣을 권한은 없어서, 포커스된 입력칸의 글자·선택을 읽고
     * **목표 위치를 직접 계산해** `ACTION_SET_SELECTION` 으로 옮긴다.
     *
     * 🚨 처음엔 `ACTION_NEXT_AT_MOVEMENT_GRANULARITY`(단어·줄 단위 이동)를 걸었는데 키는 잡히고
     *    **커서가 안 움직였다**(2026-10-12 실측 — 앱이 그 동작을 무시). 선택 지정은 거의 모든 입력칸이 받는다.
     * 줄은 «논리 줄»(줄바꿈 기준)이다 — 화면에서 접힌 줄 경계는 접근성으로 알 수 없다.
     */
    private fun moveCursor(act: String) {
        val focus = findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
        val node = focus?.let { editableIn(it) }
        if (node == null) { Log.w(TAG, "  입력칸 없음(focus=${focus?.className})"); return }
        val text = if (node.isShowingHintText) "" else node.text?.toString() ?: ""
        val len = text.length
        var s = node.textSelectionStart; var e = node.textSelectionEnd
        if (s < 0 || e < 0) { s = len; e = len }
        val extend = act.endsWith("+")
        val name = act.removeSuffix("+")
        val back = name == "wordprev" || name == "linestart" || name == "docstart"

        // 움직이는 쪽(커서)과 붙박이 쪽(앵커). 우리가 마지막에 만든 선택이면 그때의 앵커를 이어 쓴다.
        val anchor: Int; val cursor: Int
        if (extend && lastSel == (s to e) && lastAnchor in s..e) {
            anchor = lastAnchor; cursor = if (anchor == s) e else s
        } else if (extend) {
            anchor = if (back) e else s; cursor = if (back) s else e
        } else {
            anchor = -1; cursor = if (back) s else e      // 선택이 있으면 그 끝에서 출발(맥과 같다)
        }

        fun word(c: Char) = Character.isLetterOrDigit(c) || c == '_'
        val target = when (name) {
            "wordprev" -> { var i = cursor; while (i > 0 && !word(text[i - 1])) i--; while (i > 0 && word(text[i - 1])) i--; i }
            "wordnext" -> { var i = cursor; while (i < len && !word(text[i])) i++; while (i < len && word(text[i])) i++; i }
            "linestart" -> if (cursor == 0) 0 else text.lastIndexOf('\n', cursor - 1) + 1
            "lineend" -> text.indexOf('\n', cursor).let { if (it < 0) len else it }
            "docstart" -> 0
            else -> len
        }.coerceIn(0, len)

        val (a, b) = if (extend) minOf(anchor, target) to maxOf(anchor, target) else target to target
        val args = Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, a)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, b)
        }
        val ok = node.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, args)
        if (extend) { lastAnchor = anchor; lastSel = a to b } else lastSel = null
        if (!ok) Log.w(TAG, "  SET_SELECTION 거부 (${node.className} ${node.packageName})")
    }

    /**
     * 🚨 삼성 노트는 입력 포커스가 편집기 바깥 ScrollView 에 있고 글은 그 안의 EditText 에 있다
     *    (2026-10-12 실측). 포커스 노드가 편집 가능하지 않으면 안쪽에서 찾는다 — 포커스된 것 우선, 없으면 첫 번째.
     */
    private fun editableIn(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        if (root.isEditable) return root
        var first: AccessibilityNodeInfo? = null
        val q = ArrayDeque<AccessibilityNodeInfo>().apply { add(root) }
        var seen = 0
        while (q.isNotEmpty() && seen++ < 300) {
            val n = q.removeFirst()
            if (n.isEditable) { if (n.isFocused) return n; if (first == null) first = n }
            for (i in 0 until n.childCount) n.getChild(i)?.let(q::add)
        }
        return first
    }

    private var lastAnchor = -1
    private var lastSel: Pair<Int, Int>? = null
}
