package kr.joonlab.foldlab.input

import android.view.InputDevice
import android.view.KeyEvent
import kr.joonlab.foldlab.net.MacFlags

/**
 * 폰에 블루투스로 붙인 **물리 키보드**(맥 배열) → 맥 키.
 *
 * 화면 키보드와 **다른** 규칙이다 — 진짜 맥 키보드처럼 굴린다:
 * - 글자도 키코드로 보낸다. 한글·일본어 조합은 **맥 입력기**가 한다(화면 키보드는 폰이 조합해 유니코드로 보냄)
 * - ^Space = 맥 입력 소스 순환(ABC → 2벌식 → 히라가나). deckd 가 TIS 로 직접 바꾼다
 *   (합성 ^Space 는 맥이 입력 소스 단축키로 받지 않는다)
 * - Caps Lock = 대소문자만(2026-10-12 결정 — 한/영은 ^Space 하나로)
 *
 * 화면 키보드와 다른 점: 모디파이어를 **쥐고 뗀다**. 칩처럼 토글하지 않는다 —
 * ⌘ 를 쥔 채 Tab 을 여러 번 눌러 앱을 고르는 것(⌘Tab 전환기)이 이걸로 된다.
 *
 * 글자는 안드로이드 키보드 레이아웃(`getUnicodeChar`)에 기대지 않고 **키 자리**로 정한다.
 * 삼성은 물리 키보드에 한국어 배열을 걸 수 있고 Caps Lock 상태도 섞여 들어와, 그걸 믿으면
 * 같은 키가 상황마다 다른 글자를 낸다.
 */
object HwKeys {

    /** [mac] = 맥 가상키코드, [ch] = 그 자리의 기본 문자(글자가 아닌 키는 null) */
    data class K(val mac: Int, val ch: Char?)

    data class Mod(val mac: Int, val flag: Int)

    val keys: Map<Int, K> = buildMap {
        for (c in 'a'..'z') put(KeyEvent.KEYCODE_A + (c - 'a'), K(MacKey.forChar(c)!!.first, c))
        for (c in '0'..'9') put(KeyEvent.KEYCODE_0 + (c - '0'), K(MacKey.forChar(c)!!.first, c))
        mapOf(
            KeyEvent.KEYCODE_MINUS to '-', KeyEvent.KEYCODE_EQUALS to '=',
            KeyEvent.KEYCODE_LEFT_BRACKET to '[', KeyEvent.KEYCODE_RIGHT_BRACKET to ']',
            KeyEvent.KEYCODE_BACKSLASH to '\\', KeyEvent.KEYCODE_SEMICOLON to ';',
            KeyEvent.KEYCODE_APOSTROPHE to '\'', KeyEvent.KEYCODE_COMMA to ',',
            KeyEvent.KEYCODE_PERIOD to '.', KeyEvent.KEYCODE_SLASH to '/',
            KeyEvent.KEYCODE_GRAVE to '`', KeyEvent.KEYCODE_SPACE to ' '
        ).forEach { (k, c) -> put(k, K(MacKey.forChar(c)!!.first, c)) }

        put(KeyEvent.KEYCODE_ENTER, K(MacKey.RETURN, null))
        put(KeyEvent.KEYCODE_NUMPAD_ENTER, K(MacKey.RETURN, null))
        put(KeyEvent.KEYCODE_TAB, K(MacKey.TAB, null))
        put(KeyEvent.KEYCODE_DEL, K(MacKey.DELETE, null))              // ⌫
        put(KeyEvent.KEYCODE_FORWARD_DEL, K(MacKey.FORWARD_DELETE, null))
        put(KeyEvent.KEYCODE_ESCAPE, K(MacKey.ESCAPE, null))
        put(KeyEvent.KEYCODE_DPAD_LEFT, K(MacKey.LEFT, null))
        put(KeyEvent.KEYCODE_DPAD_RIGHT, K(MacKey.RIGHT, null))
        put(KeyEvent.KEYCODE_DPAD_UP, K(MacKey.UP, null))
        put(KeyEvent.KEYCODE_DPAD_DOWN, K(MacKey.DOWN, null))
        put(KeyEvent.KEYCODE_MOVE_HOME, K(MacKey.HOME, null))
        put(KeyEvent.KEYCODE_MOVE_END, K(MacKey.END, null))
        put(KeyEvent.KEYCODE_PAGE_UP, K(MacKey.PAGE_UP, null))
        put(KeyEvent.KEYCODE_PAGE_DOWN, K(MacKey.PAGE_DOWN, null))
        val f = intArrayOf(MacKey.F1, MacKey.F2, MacKey.F3, MacKey.F4, MacKey.F5, MacKey.F6,
                           MacKey.F7, MacKey.F8, MacKey.F9, MacKey.F10, MacKey.F11, MacKey.F12)
        f.forEachIndexed { i, m -> put(KeyEvent.KEYCODE_F1 + i, K(m, null)) }
    }

    /** 키보드의 `Command` = ⌘, `Alt` = ⌥(Option), `Control` = ^. 왼/오 를 맥에서도 갈라 보낸다. */
    val mods: Map<Int, Mod> = mapOf(
        KeyEvent.KEYCODE_META_LEFT to Mod(0x37, MacFlags.COMMAND),
        KeyEvent.KEYCODE_META_RIGHT to Mod(0x36, MacFlags.COMMAND),
        KeyEvent.KEYCODE_SHIFT_LEFT to Mod(0x38, MacFlags.SHIFT),
        KeyEvent.KEYCODE_SHIFT_RIGHT to Mod(0x3C, MacFlags.SHIFT),
        KeyEvent.KEYCODE_ALT_LEFT to Mod(0x3A, MacFlags.OPTION),
        KeyEvent.KEYCODE_ALT_RIGHT to Mod(0x3D, MacFlags.OPTION),
        KeyEvent.KEYCODE_CTRL_LEFT to Mod(0x3B, MacFlags.CONTROL),
        KeyEvent.KEYCODE_CTRL_RIGHT to Mod(0x3E, MacFlags.CONTROL),
        KeyEvent.KEYCODE_FUNCTION to Mod(0x3F, MacFlags.FN)
    )

    /**
     * 🚨 One UI 「하드웨어 키보드 → 키 직접 설정 → Cmd = Ctrl」 을 켜 두면 ⌘ 가 CTRL 키코드로 들어온다
     * (폰의 다른 앱에서 ⌘C·⌘V 를 쓰려고 켰다). 그래서 사이버덱은 **스캔코드**(키보드가 보낸 물리 자리)로
     * 알아본다 — 설정을 켜든 끄든 맥에는 ⌘ 가 ⌘ 로 간다.
     */
    private val modsByScan: Map<Int, Mod> = mapOf(
        125 to Mod(0x37, MacFlags.COMMAND), 126 to Mod(0x36, MacFlags.COMMAND),
        29 to Mod(0x3B, MacFlags.CONTROL), 97 to Mod(0x3E, MacFlags.CONTROL),
        42 to Mod(0x38, MacFlags.SHIFT), 54 to Mod(0x3C, MacFlags.SHIFT),
        56 to Mod(0x3A, MacFlags.OPTION), 100 to Mod(0x3D, MacFlags.OPTION)
    )

    fun modOf(e: KeyEvent): Mod? = modsByScan[e.scanCode] ?: mods[e.keyCode]

    /**
     * 우리가 쥐고 있다고 믿는 모디파이어를 안드로이드 metaState 로 대조한다(떼기 이벤트를 놓쳤을 때).
     * ⌘ 와 ^ 는 Cmd=Ctrl 설정에서 둘 다 CTRL 로 보이므로 «CTRL·META 가 다 꺼졌을 때만» 함께 놓는다.
     */
    fun reconcile(held: Int, meta: Int): Int {
        var h = held
        if (meta and (KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON) == 0) h = h and (MacFlags.COMMAND or MacFlags.CONTROL).inv()
        if (meta and KeyEvent.META_SHIFT_ON == 0) h = h and MacFlags.SHIFT.inv()
        if (meta and KeyEvent.META_ALT_ON == 0) h = h and MacFlags.OPTION.inv()
        if (meta and KeyEvent.META_FUNCTION_ON == 0) h = h and MacFlags.FN.inv()
        return h
    }


    /** CGEventFlags.maskNumericPad — 맥 방향키 이벤트에 늘 붙는다 */
    private const val NUMPAD = 0x00200000
    private val arrows = setOf(MacKey.LEFT, MacKey.RIGHT, MacKey.UP, MacKey.DOWN)
    private val fnKeys = setOf(MacKey.HOME, MacKey.END, MacKey.PAGE_UP, MacKey.PAGE_DOWN, MacKey.FORWARD_DELETE,
        MacKey.F1, MacKey.F2, MacKey.F3, MacKey.F4, MacKey.F5, MacKey.F6,
        MacKey.F7, MacKey.F8, MacKey.F9, MacKey.F10, MacKey.F11, MacKey.F12)

    /** 진짜 맥 키보드가 그 키에 달아 보내는 플래그 — 시스템 단축키 판정이 이걸 본다. */
    fun extraFlags(mac: Int): Int = when (mac) {
        in arrows -> MacFlags.FN or NUMPAD
        in fnKeys -> MacFlags.FN
        else -> 0
    }

    /**
     * 실제 키보드에서 온 이벤트인가. 폰 옆 버튼(볼륨·전원)도 SOURCE_KEYBOARD 라
     * **알파벳 키보드만** 받는다 — 안 그러면 볼륨 키를 가로채 버린다.
     */
    fun isPhysical(e: KeyEvent): Boolean {
        val d = e.device ?: return false
        if (d.isVirtual) return false
        if (e.source and InputDevice.SOURCE_KEYBOARD != InputDevice.SOURCE_KEYBOARD) return false
        return d.keyboardType == InputDevice.KEYBOARD_TYPE_ALPHABETIC
    }
}
