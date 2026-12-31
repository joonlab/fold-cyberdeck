package kr.joonlab.foldlab.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import kr.joonlab.foldlab.input.Hangul
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 독을 **밀어서 숨기고 다시 꺼내기** + 손잡이 줄의 «방금 친 글자» + 한글 앞 음절 다시 열기.
 *
 * 2026-12-29 화면 녹화에서 나온 것들이다 — FULL 키보드가 맥 입력 줄을 가려 안 보이는 채로 쳤고,
 * 확인하려고 키보드를 접었다 폈다 했다.
 */
@RunWith(AndroidJUnit4::class)
class DockHideTest {

    @get:Rule val rule = createComposeRule()

    private var state by mutableStateOf(DockState.Panel)
    private var hidden by mutableStateOf<DockEdge?>(null)

    private fun show(start: DockState, reopenAs: DockState = DockState.Panel, echo: String = "") {
        state = start; hidden = null
        rule.setContent {
            Box(Modifier.fillMaxSize()) {
                FloatingDock(
                    state = state, onState = { state = it },
                    korean = false, activeMods = 0, sensitivity = 2f,
                    onKey = {}, onMove = { _, _ -> }, onScroll = { _, _ -> },
                    onClick = {}, onButton = { _, _ -> },
                    onZoom = { _, _, _ -> }, onMacGesture = {},
                    reopenAs = reopenAs,
                    hiddenEdge = hidden, onHide = { hidden = it },
                    echo = echo
                )
            }
        }
    }

    /** [stepMs] 가 길면 천천히 끄는 것, 짧으면 튕기는 것. */
    private fun dragHandle(d: Offset, stepMs: Long) {
        rule.onNodeWithTag("dock:handle").performTouchInput {
            down(center)
            repeat(10) { moveBy(Offset(d.x / 10f, d.y / 10f), stepMs) }
            up()
        }
        rule.waitForIdle()
    }

    @Test
    fun H01_FULL_손잡이를_아래로_밀면_숨고_탭을_누르면_FULL_그대로_돌아온다() {
        show(DockState.FullKeyboard)
        dragHandle(Offset(0f, 300f), 16)
        assertEquals(DockEdge.Bottom, hidden)
        rule.onNodeWithTag("dock:panel").assertDoesNotExist()
        rule.onNodeWithTag("dock:edge").assertExists().performClick()
        rule.waitForIdle()
        assertEquals(null, hidden)
        assertEquals("숨겼다 꺼내면 모습이 바뀌면 안 된다", DockState.FullKeyboard, state)
        rule.onNodeWithTag("key:Q").assertExists()
    }

    @Test
    fun H02_FULL_은_네_방향_모두_그_변으로_숨는다() {
        show(DockState.FullKeyboard)
        listOf(Offset(-300f, 0f) to DockEdge.Left, Offset(300f, 0f) to DockEdge.Right,
               Offset(0f, -300f) to DockEdge.Top).forEach { (d, edge) ->
            dragHandle(d, 16)
            assertEquals(edge, hidden)
            // 탭을 밀어서도 꺼낸다
            rule.onNodeWithTag("dock:edge").performTouchInput {
                down(center); repeat(5) { moveBy(Offset(-d.x / 20f, -d.y / 20f), 16) }; up()
            }
            rule.waitForIdle()
            assertEquals(null, hidden)
        }
    }

    @Test
    fun H03_패널은_빠르게_튕길_때만_숨는다() {
        show(DockState.Panel)
        dragHandle(Offset(-600f, 0f), 8)
        assertEquals(DockEdge.Left, hidden)
        rule.onNodeWithTag("dock:edge").assertExists()
    }

    @Test
    fun H04_패널을_천천히_끌면_숨지_않고_옮겨진다() {
        show(DockState.Panel)
        val before = rule.onNodeWithTag("dock:panel").fetchSemanticsNode().boundsInWindow
        dragHandle(Offset(-200f, -100f), 120)
        assertEquals("천천히 끈 것은 옮기기다", null, hidden)
        val after = rule.onNodeWithTag("dock:panel").fetchSemanticsNode().boundsInWindow
        assertTrue("독이 안 따라왔다: ${before.left} → ${after.left}", after.left < before.left - 60f)
    }

    @Test
    fun H05_입력_버튼은_마지막에_쓰던_모습으로_연다() {
        show(DockState.Collapsed, reopenAs = DockState.FullKeyboard)
        rule.onNodeWithTag("dock:collapsed").performClick()
        rule.waitForIdle()
        assertEquals(DockState.FullKeyboard, state)
    }

    @Test
    fun H06_방금_친_글자가_손잡이_줄에_보인다() {
        show(DockState.FullKeyboard, echo = "행사 일정은 첨부에서 빼자")
        rule.onNodeWithTag("dock:echo").assertTextContains("빼자", substring = true)
    }

    private fun Hangul.type(s: String): String = buildString { s.forEach { append(input(it)) } }

    @Test
    fun H07_뒤_자모를_지우면_앞_음절이_다시_열린다() {
        val h = Hangul()
        val out = h.type("ㅎㅐㅏ")              // 해 + (오타) ㅏ
        assertEquals("해", out)
        assertEquals("ㅏ", h.composing)
        assertTrue(h.backspace())
        assertTrue("앞 음절이 다시 열려야 한다", h.reopened)
        assertEquals("해", h.composing)
        assertEquals("", h.input('ㅇ'))
        assertEquals("행", h.composing)
        assertEquals("행", h.input('ㅅ'))
        h.input('ㅏ')
        assertEquals("사", h.composing)
    }

    @Test
    fun H08_조합_안에서_지우는_것은_전과_같다() {
        val h = Hangul()
        h.type("ㅎㅐㅇ")
        assertTrue(h.backspace())
        assertTrue(!h.reopened)
        assertEquals("해", h.composing)
        // 확정(스페이스·엔터)하면 앞 음절은 더 열리지 않는다
        h.finish()
        h.input('ㄱ')
        assertTrue(h.backspace())
        assertTrue(!h.reopened)
        assertEquals("", h.composing)
    }
}
