package kr.joonlab.foldlab.ui

import androidx.compose.ui.platform.testTag
import androidx.compose.material3.Text
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.DropdownMenu
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import kr.joonlab.foldlab.InputZone
import kr.joonlab.foldlab.net.DeckStats
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * 🚨 회귀 방지 — **라벨이 바뀌는 칩을 연속으로 누를 수 있어야 한다.**
 *
 * 사용자 신고(2026-09-22): 접힘 세로에서 `KB+PAD → PAD → 화면만` 칩이 **한 번만 먹고**,
 * 가로로 돌렸다 세로로 돌아와야 다시 한 번 먹었다.
 */
@RunWith(AndroidJUnit4::class)
class TelemetryBarTest {

    @get:Rule val rule = createComposeRule()

    @Test
    fun B01_zone_칩을_연속으로_눌러도_계속_전환된다() {
        val zone = mutableStateOf(InputZone.Full)
        rule.setContent {
            val z = zone.value
            TelemetryBar(
                stats = DeckStats(),
                chips = listOf(ChipSpec("zone", z.label, z != InputZone.Off)),
                onChip = { id -> if (id == "zone") zone.value = zone.value.next() },
                modifier = Modifier.fillMaxWidth().height(22.dp)
            )
        }

        rule.onNodeWithTag("chip:zone").performClick()
        rule.waitForIdle()
        assertEquals("1번째 전환이 안 됐다", InputZone.PadOnly, zone.value)

        rule.onNodeWithTag("chip:zone").performClick()
        rule.waitForIdle()
        assertEquals("2번째 전환이 안 됐다 — 칩이 옛 이름을 붙들고 있다", InputZone.Off, zone.value)

        rule.onNodeWithTag("chip:zone").performClick()
        rule.waitForIdle()
        assertEquals("3번째 전환이 안 됐다", InputZone.Full, zone.value)
    }

    /**
     * 서버 표시는 **칩이 아니라 상태**다 — 연결 정보 옆에 둔다(2026-09-23 사용자 지적).
     * 맥이 넷이 된 뒤(2026-10-13)로는 탭하면 **목록이 펼쳐지고** 거기서 고른다.
     */
    @Test
    fun B02_서버_표시를_누르면_목록이_펼쳐지고_고를_수_있다() {
        val names = listOf("노트북", "홈맥", "에어", "맥미니")
        val idx = mutableStateOf(0)
        rule.setContent {
            TelemetryBar(
                stats = DeckStats(connected = true),
                chips = emptyList(),
                onChip = {},
                modifier = Modifier.fillMaxWidth().height(22.dp),
                serverName = names[idx.value],
                serverMenu = { expanded, close ->
                    DropdownMenu(expanded, onDismissRequest = close) {
                        names.forEachIndexed { i, n ->
                            DropdownMenuItem(text = { Text(n) }, onClick = { close(); idx.value = i },
                                             modifier = Modifier.testTag("pick:$n"))
                        }
                    }
                }
            )
        }

        rule.onNodeWithText("노트북", substring = true).assertExists()

        rule.onNodeWithTag("server").performClick()
        rule.onNodeWithTag("pick:맥미니").performClick()
        rule.waitForIdle()
        assertEquals("목록에서 고른 맥으로 안 바뀌었다", 3, idx.value)
        rule.onNodeWithTag("pick:맥미니").assertDoesNotExist()   // 고르면 닫힌다

        // ★ 이름이 바뀐 뒤에도 같은 칩이 다시 열려야 한다.
        rule.onNodeWithTag("server").performClick()
        rule.onNodeWithTag("pick:홈맥").performClick()
        rule.waitForIdle()
        assertEquals("두 번째 선택이 안 됐다", 1, idx.value)
    }

    /** 칩 줄에는 더 이상 서버 항목이 없어야 한다 — 두 군데에 있으면 반드시 어긋난다. */
    @Test
    fun B03_서버는_칩_줄에_없다() {
        rule.setContent {
            TelemetryBar(
                stats = DeckStats(connected = true),
                chips = listOf(ChipSpec("sync", "SYNC"), ChipSpec("end", "END")),
                onChip = {},
                modifier = Modifier.fillMaxWidth().height(22.dp),
                serverName = "노트북"
            )
        }
        rule.onNodeWithTag("chip:server").assertDoesNotExist()
        rule.onNodeWithTag("server").assertExists()
        rule.onNodeWithTag("chip:end").assertExists()
    }
}
