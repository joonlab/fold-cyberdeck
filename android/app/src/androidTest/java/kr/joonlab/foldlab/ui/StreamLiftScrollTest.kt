package kr.joonlab.foldlab.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.IntOffset
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 맥 화면을 키보드 위로 밀어 올리는 상자(offset)가 **한 손가락 스크롤 양을 바꾸지 않는가.**
 *
 * 2026-12-29: 밀어 올리기를 넣은 빌드에서 「스크롤이 갑자기 민감해졌다」는 신고가 있었다.
 * 같은 손동작에 나가는 스크롤 합을 세 구조(상자 없음 · 상자 있고 안 밂 · 민 상태)로 잰다.
 */
@RunWith(AndroidJUnit4::class)
class StreamLiftScrollTest {

    @get:Rule val rule = createComposeRule()

    /** mode 0 = 전(상자 없음), 1 = 상자 있고 밀지 않음, 2 = 600px 밀어 올림 */
    private fun scrollSum(mode: Int): Pair<Int, Int> {
        var sum = 0
        var events = 0
        var lift by mutableIntStateOf(0)
        val sink = object : GestureSink {
            override fun scroll(dy: Int, dx: Int) { sum += dy; events++ }
        }
        rule.setContent {
            val g = Modifier.deckGestures(GestureProfile.stream(false, 1f, true), sink)
            if (mode == 0) Box(Modifier.fillMaxSize().testTag("s").then(g))
            else Box(Modifier.fillMaxSize()) {
                Box(Modifier.fillMaxSize().offset { IntOffset(0, -lift) }.testTag("s").then(g))
            }
        }
        if (mode == 2) { lift = 600; rule.waitForIdle() }
        rule.onNodeWithTag("s").performTouchInput {
            down(Offset(400f, 900f))
            repeat(20) { moveBy(Offset(0f, -20f), 16) }
            up()
        }
        rule.waitForIdle()
        return sum to events
    }

    @Test fun L04_배율을_절반으로_주면_스크롤도_절반이다() {
        var sum = 0
        val sink = object : GestureSink { override fun scroll(dy: Int, dx: Int) { sum += dy } }
        rule.setContent {
            Box(Modifier.fillMaxSize().testTag("s")
                .then(Modifier.deckGestures(GestureProfile.stream(false, 1f, true, scrollScale = 0.5f), sink)))
        }
        rule.onNodeWithTag("s").performTouchInput {
            down(Offset(400f, 900f)); repeat(20) { moveBy(Offset(0f, -20f), 16) }; up()
        }
        rule.waitForIdle()
        org.junit.Assert.assertTrue("합 $sum", sum in -200..-170)
    }

    @Test fun L01_상자_없음() { val r = scrollSum(0); println("LIFTSCROLL mode0 $r"); org.junit.Assert.assertTrue("합 ${r.first}", r.first in -400..-340) }
    @Test fun L02_상자_있고_안_밂() { val r = scrollSum(1); println("LIFTSCROLL mode1 $r"); org.junit.Assert.assertTrue("합 ${r.first}", r.first in -400..-340) }
    @Test fun L03_밀어_올린_상태() { val r = scrollSum(2); println("LIFTSCROLL mode2 $r"); org.junit.Assert.assertTrue("합 ${r.first}", r.first in -400..-340) }
}
