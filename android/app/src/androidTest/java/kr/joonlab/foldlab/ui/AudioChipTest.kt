package kr.joonlab.foldlab.ui

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import kr.joonlab.foldlab.audioChip
import kr.joonlab.foldlab.net.AudioCaps
import kr.joonlab.foldlab.net.AudioMode
import kr.joonlab.foldlab.net.AudioState
import kr.joonlab.foldlab.net.DeckStats
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 소리 칩 — 표시는 **서버가 적용한 값(AUDIO_STATE)** 기준, 옛 deckd 면 «맥» 고정·흐림, 탭/길게 누름이 갈린다.
 */
@RunWith(AndroidJUnit4::class)
class AudioChipTest {
    @get:Rule val rule = createComposeRule()

    private val caps = AudioCaps(AudioCaps.CAN_STREAM or AudioCaps.CAN_MUTE_MAC)

    @Test
    fun C01_옛_deckd_는_맥_고정_흐림() {
        val c = audioChip(DeckStats(connected = true, audioCaps = null), AudioMode.Both)
        assertEquals("소리:맥", c.label)
        assertFalse(c.on); assertFalse(c.enabled)
    }

    @Test
    fun C02_적용_전에는_말줄임_적용되면_서버_값() {
        assertEquals("소리:둘…", audioChip(DeckStats(connected = true, audioCaps = caps), AudioMode.Both).label)
        val st = AudioState(2, AudioState.STREAMING, 96)
        val c = audioChip(DeckStats(connected = true, audioCaps = caps, audioState = st), AudioMode.Both)
        assertEquals("소리:둘", c.label); assertTrue(c.on)
        // 고른 값(폰)과 서버 적용 값(둘)이 다르면 서버 값 + «…»
        assertEquals("소리:둘…", audioChip(DeckStats(connected = true, audioCaps = caps, audioState = st), AudioMode.Device).label)
    }

    @Test
    fun C03_서버가_못_들어준_경우() {
        val failed = AudioState(1, AudioState.STREAMING or AudioState.MUTE_FAILED, 96)
        assertEquals("소리:폰!", audioChip(DeckStats(connected = true, audioCaps = caps, audioState = failed), AudioMode.Device).label)
        val no = AudioState(0, AudioState.UNAVAILABLE, 96)
        assertEquals("소리:불가", audioChip(DeckStats(connected = true, audioCaps = caps, audioState = no), AudioMode.Both).label)
    }

    @Test
    fun C04_끊겨_있으면_고른_값() {
        val c = audioChip(DeckStats(connected = false), AudioMode.Device)
        assertEquals("소리:폰", c.label); assertTrue(c.enabled); assertFalse(c.on)
    }

    @Test
    fun C05_탭과_길게_누름이_갈린다() {
        val got = mutableStateListOf<String>()
        rule.setContent {
            TelemetryBar(
                stats = DeckStats(connected = true, audioCaps = caps),
                chips = listOf(audioChip(DeckStats(connected = true, audioCaps = caps), AudioMode.Mac), ChipSpec("end", "END")),
                onChip = { got += it },
                modifier = Modifier.fillMaxWidth().height(22.dp)
            )
        }
        rule.onNodeWithTag("chip:audio").performClick()
        rule.onNodeWithTag("chip:audio").performTouchInput { longClick() }
        rule.onNodeWithTag("chip:end").performClick()
        rule.waitForIdle()
        assertEquals(listOf("audio", "audio$CHIP_HOLD", "end"), got.toList())
    }
}
