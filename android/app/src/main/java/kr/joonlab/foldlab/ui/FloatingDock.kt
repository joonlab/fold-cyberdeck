package kr.joonlab.foldlab.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.systemGestureExclusion
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.boundsInWindow
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * 가로(펼침)용 플로팅 입력 독.
 *
 * 가로로 돌리는 행위 자체가 «화면을 크게 보겠다»는 뜻이므로 **기본값은 안 가리는 것**이다.
 * 평소엔 모서리에 손잡이만 있고, 필요할 때만 펼친다. 전체 키보드는 거기서 한 번 더.
 */
enum class DockState { Collapsed, Panel, FullKeyboard }

/**
 * 독을 밀어서 숨긴 쪽. 숨긴 동안에는 그 변에 작은 탭만 남고, 탭을 누르거나 안쪽으로 밀면
 * **숨기기 전 모습 그대로**(패널이면 패널, FULL 이면 FULL) 돌아온다.
 * `Collapsed`(「입력」 버튼)와 다른 점이 그것이다 — 잠깐 치워 화면을 보고 바로 다시 꺼내는 용도.
 */
enum class DockEdge { Left, Top, Right, Bottom }

/** 민 방향(가로·세로 중 큰 쪽)을 변으로 옮긴다. [minPx] 보다 짧으면 민 것이 아니다. */
internal fun swipeEdge(v: Offset, minPx: Float): DockEdge? {
    val ax = abs(v.x); val ay = abs(v.y)
    if (maxOf(ax, ay) < minPx) return null
    return if (ax > ay) (if (v.x < 0) DockEdge.Left else DockEdge.Right)
    else (if (v.y < 0) DockEdge.Top else DockEdge.Bottom)
}

@Composable
fun BoxScope.FloatingDock(
    state: DockState,
    onState: (DockState) -> Unit,
    korean: Boolean,
    activeMods: Int,
    sensitivity: Float,
    onKey: (KeyDef) -> Unit,
    onMove: (Int, Int) -> Unit,
    onScroll: (Int, Int) -> Unit,
    onClick: () -> Unit,
    onButton: (Int, Boolean) -> Unit,
    onZoom: (Float, Float, Float) -> Unit,
    onMacGesture: (Int) -> Unit,
    zoomLevel: Float = 1f,
    onMic: (() -> Unit)? = null,
    micOn: Boolean = false,
    micNote: String = "",
    /** 길게 눌러 고른 ⌘ 쪽. true = 오른쪽. 아래 줄 ⌘ 키 라벨에 쓴다. */
    cmdRight: Boolean = false,
    /** ⌘R 을 쥔 동안의 접촉(손가락 수·첫 손가락 위치·패드 가로세로 비)을 맥에 알린다. null 이면 보내지 않는다.
     *  펼친 화면의 이 조작판에도 넘겨야 맥의 조작판 앱이 구획을 안다. 전에는 세로 배치 트랙패드에만 연결돼 있었다. */
    onTouches: ((Int, Float, Float, Float) -> Unit)? = null,
    /**
     * 세로 텔레메트리 줄과 **같은 토글 목록**. 가로에는 그 줄이 없어서 토글이 통째로 빠져 있었다 —
     * `TAP` 이 꺼지면 가로에서는 되돌릴 방법이 아예 없었다(2026-09-23 실제로 겪었다).
     * 능력은 세 자세가 같고 **담는 그릇만** 다르다는 것이 이 앱의 배치 원칙이다.
     */
    chips: List<ChipSpec> = emptyList(),
    onChip: (String) -> Unit = {},
    serverName: String? = null,
    connected: Boolean = false,
    serverMenu: ServerMenu = { _, _ -> },
    /** 보고 있는 맥 화면의 짧은 이름. 화면이 하나뿐이면 null. */
    displayName: String? = null,
    onDisplayTap: () -> Unit = {},
    /** 「입력」 버튼을 눌렀을 때 열 모습 — 마지막에 쓰던 것. */
    reopenAs: DockState = DockState.Panel,
    /** 밀어서 숨긴 변. null 이면 보이는 상태. */
    hiddenEdge: DockEdge? = null,
    /**
     * 손잡이를 밀어 숨기거나(변), 탭을 눌러 다시 꺼낼 때(null) 부른다.
     * null 을 넘기면 밀어서 숨기기가 꺼진다 — 그때 손잡이 끌기는 전처럼 «옮기기»만 한다.
     */
    onHide: ((DockEdge?) -> Unit)? = null,
    /** 방금 친 글자(조합 중인 글자 포함). 손잡이 줄에 보인다 — FULL 키보드가 맥 입력 줄을 가려도 읽힌다. */
    echo: String = "",
    /** FULL 일 때 맥 화면을 키보드 위로 밀어 올리는 토글. null 이면 버튼을 안 그린다. */
    lift: Boolean? = null,
    onLift: () -> Unit = {},
    /** FULL 패널의 높이(px). 화면을 얼마나 밀어 올릴지 정하는 데 쓴다. */
    onFullHeight: (Int) -> Unit = {}
) {
    // 독 위치는 사용자가 옮길 수 있다 — 가리는 자리가 사람마다 다르다.
    var offsetX by remember { mutableFloatStateOf(0f) }
    var offsetY by remember { mutableFloatStateOf(0f) }

    // 🚨 끌어서 화면 밖으로 내보내면 되돌릴 방법이 없다(손잡이가 안 보이니 잡을 수가 없다).
    //    창 기준 «실제로 그려진 자리»를 재서 거기서 역산해 가둔다 — 앵커가 BottomEnd 든
    //    BottomCenter 든, safe area 가 얼마든, 세로/가로가 바뀌든 같은 식이 그대로 맞는다.
    // 🚨 접힘 커버 가로는 **475dp 밖에 안 높다**. 펼침 가로(704dp) 기준으로 짜 둔 비율을 그대로 쓰면
    //    FULL 키보드가 행당 23dp 로 짓눌려 글자가 잘린다(2026-09-22 실측).
    //    자세 플래그가 아니라 «지금 높이»로 판단한다 — 독은 자기가 접혔는지 알 필요가 없다.
    val shortScreen = LocalConfiguration.current.screenHeightDp < 560

    val win = LocalWindowInfo.current.containerSize
    var dockSize by remember { mutableStateOf(IntSize.Zero) }
    var dockPos by remember { mutableStateOf(Offset.Zero) }

    /** 적어도 이만큼은 화면 안에 남긴다(px). */
    val keepIn = 4f

    fun clampBy(dx: Float, dy: Float) {
        if (dockSize == IntSize.Zero || win.width == 0 || win.height == 0) {
            offsetX += dx; offsetY += dy; return
        }
        // 오프셋 0 일 때의 자리 = 지금 자리 − 지금 오프셋
        val baseX = dockPos.x - offsetX
        val baseY = dockPos.y - offsetY
        val loX = keepIn - baseX
        val hiX = win.width - dockSize.width - keepIn - baseX
        val loY = keepIn - baseY
        val hiY = win.height - dockSize.height - keepIn - baseY
        // 독이 창보다 크면 lo > hi 가 된다 — 그때는 앵커 자리(0)에 둔다.
        offsetX = if (loX <= hiX) (offsetX + dx).coerceIn(loX, hiX) else 0f
        offsetY = if (loY <= hiY) (offsetY + dy).coerceIn(loY, hiY) else 0f
    }

    /** 회전·자세 전환으로 창이 바뀌면 나가 있던 독을 도로 끌어들인다. */
    LaunchedEffect(win, dockSize) { clampBy(0f, 0f) }

    val measure = Modifier.onGloballyPositioned {
        dockSize = it.size
        dockPos = it.boundsInWindow().topLeft
    }

    val hideCb = rememberUpdatedState(onHide)
    val reopen = rememberUpdatedState(reopenAs)

    // 다시 꺼낼 때 숨겼던 변에서 미끄러져 들어온다 — 어디로 갔다가 어디서 나오는지 눈에 보이게.
    val slide = remember { Animatable(0f) }
    var cameFrom by remember { mutableStateOf<DockEdge?>(null) }
    LaunchedEffect(hiddenEdge) {
        if (hiddenEdge != null) cameFrom = hiddenEdge
        else if (cameFrom != null) { slide.snapTo(1f); slide.animateTo(0f, tween(170)) }
    }

    if (hiddenEdge != null && state != DockState.Collapsed) {
        EdgeTab(hiddenEdge) { hideCb.value?.invoke(null) }
        return
    }

    when (state) {
        DockState.Collapsed -> {
            Box(
                Modifier
                    .align(Alignment.BottomEnd)
                    .padding(14.dp)
                    .offset { IntOffset(offsetX.roundToInt(), offsetY.roundToInt()) }
                    .then(measure)
                    .testTag("dock:collapsed")
                    .clip(RoundedCornerShape(22.dp))
                    .background(Color(0xE60D1117))
                    .border(1.dp, DeckColors.trackballRim, RoundedCornerShape(22.dp))
                    .pointerInput(Unit) { detectTapGestures { onState(reopen.value) } }
                    // 누르는 대신 밀어도 열린다 — 숨김 탭과 같은 손동작.
                    .pointerInput(Unit) {
                        var t = Offset.Zero
                        detectDragGestures(
                            onDragStart = { t = Offset.Zero },
                            onDragEnd = { if (t.getDistance() > 10.dp.toPx()) onState(reopen.value) }
                        ) { _, d -> t += d }
                    }
                    .padding(horizontal = 16.dp, vertical = 10.dp)
            ) {
                Text("⌨ 입력", color = DeckColors.accent, fontSize = 13.sp,
                     fontFamily = FontFamily.Monospace, fontWeight = FontWeight.Bold)
            }
        }

        DockState.Panel, DockState.FullKeyboard -> {
            val full = state == DockState.FullKeyboard
            Column(
                Modifier
                    .align(if (full) Alignment.BottomCenter else Alignment.BottomEnd)
                    .padding(10.dp)
                    .offset { if (full) IntOffset.Zero else IntOffset(offsetX.roundToInt(), offsetY.roundToInt()) }
                    // FULL 은 오프셋을 안 쓴다 — 재 두면 사용자가 옮겨 둔 자리가 지워진다.
                    .then(if (full) Modifier.onGloballyPositioned { onFullHeight(it.size.height) } else measure)
                    .graphicsLayer {
                        val k = slide.value
                        if (k > 0f) {
                            alpha = 1f - 0.7f * k
                            when (cameFrom) {
                                DockEdge.Left -> translationX = -size.width * 0.5f * k
                                DockEdge.Right -> translationX = size.width * 0.5f * k
                                DockEdge.Top -> translationY = -size.height * 0.5f * k
                                DockEdge.Bottom -> translationY = size.height * 0.5f * k
                                null -> Unit
                            }
                        }
                    }
                    .testTag("dock:panel")
                    .fillMaxWidth(if (full) 1f else 0.42f)
                    .fillMaxHeight(
                        when {
                            full && shortScreen -> 0.80f   // 커버 가로: 키보드에 줄 높이가 이만큼은 필요하다
                            full -> 0.62f
                            else -> 0.60f
                        }
                    )
                    .clip(RoundedCornerShape(14.dp))
                    .background(Color(0xF00D1117))
                    .border(1.dp, DeckColors.trackballRim, RoundedCornerShape(14.dp))
                    .padding(8.dp),
                verticalArrangement = Arrangement.spacedBy(5.dp)
            ) {
                // 손잡이 — 탭하면 접히고, 끌면 독이 움직이고(패널), **밀면 그 변으로 숨는다.**
                //   FULL 은 옮길 수 없으니 36dp 넘게 끌면 민 것으로 본다.
                //   패널은 끌기가 «옮기기»라서, 빠르게 튕겼을 때만 숨긴다(자리는 끌기 전으로 되돌린다).
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Box(
                        Modifier
                            .weight(1f).height(if (shortScreen) 22.dp else 28.dp)
                            .testTag("dock:handle")
                            .pointerInput(full) {
                                detectTapGestures { onState(DockState.Collapsed) }
                            }
                            .pointerInput(full) {
                                val tracker = VelocityTracker()
                                var total = Offset.Zero
                                var startX = 0f
                                var startY = 0f
                                detectDragGestures(
                                    onDragStart = {
                                        tracker.resetTracking(); total = Offset.Zero
                                        startX = offsetX; startY = offsetY
                                    },
                                    onDragEnd = {
                                        val hide = hideCb.value
                                        if (hide != null) {
                                            val edge = if (full) swipeEdge(total, 36.dp.toPx()) else {
                                                val v = tracker.calculateVelocity()
                                                if (hypot(v.x, v.y) > 1100.dp.toPx() && total.getDistance() > 40.dp.toPx())
                                                    swipeEdge(Offset(v.x, v.y), 1f) else null
                                            }
                                            if (edge != null) {
                                                if (!full) { offsetX = startX; offsetY = startY }
                                                hide(edge)
                                            }
                                        }
                                    }
                                ) { change, d ->
                                    total += d
                                    // 독이 손가락을 따라 움직이므로 손잡이 안 좌표로는 속도가 0 이 된다 — 누적 이동으로 잰다.
                                    tracker.addPosition(change.uptimeMillis, total)
                                    if (!full) clampBy(d.x, d.y)
                                }
                            }
                    ) {
                        Box(Modifier.align(Alignment.TopCenter).padding(top = 2.dp)
                            .width(46.dp).height(4.dp)
                            .clip(RoundedCornerShape(2.dp)).background(DeckColors.trackballRim))
                        // 방금 친 글자. 길면 **앞을** 줄인다 — 보고 싶은 것은 끝(지금 치는 자리)이다.
                        if (echo.isNotEmpty()) {
                            Text(echo.takeLast(120) + "▏",
                                 Modifier.align(Alignment.BottomStart).fillMaxWidth()
                                     .padding(start = 4.dp).testTag("dock:echo"),
                                 color = DeckColors.accent,
                                 fontSize = if (shortScreen) 12.sp else 14.sp,
                                 fontWeight = FontWeight.Bold,
                                 maxLines = 1, softWrap = false,
                                 overflow = TextOverflow.StartEllipsis)
                        }
                    }
                    if (full && lift != null) {
                        DockChip("화면↑", lift, Modifier.testTag("dock:lift")) { onLift() }
                    }
                    DockChip(if (full) "작게" else "FULL", full) {
                        onState(if (full) DockState.Panel else DockState.FullKeyboard)
                    }
                }

                // 맥 제스처 단축 + 서버 + 토글을 **한 줄**에 담고 가로로 굴린다.
                // 🚨 줄을 새로 만들지 않는다 — 커버 가로는 높이가 475dp 뿐이라 22dp 를 더 먹으면
                //    FULL 키보드가 다시 짓눌린다(3차에 행당 23dp 로 떨어져 글자가 잘렸다).
                val chipScroll = rememberScrollState()
                Box(Modifier.fillMaxWidth()) {
                Row(
                    Modifier.fillMaxWidth().horizontalScroll(chipScroll).testTag("dock:actions"),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    // 🚨 목록을 여기서 **따로 만들지 않는다.** 전에는 독이 제스처 칩
                    //    (SP< SP> MC 앱창)을 스스로 그렸는데, 세로와 같은 칩 목록을 받게 되자
                    //    **같은 칩이 두 번** 나왔다(2026-09-23 스크린샷으로 발견).
                    //    이 랩에서 이미 데인 형태다 — 같은 판단이 두 곳에 있으면 반드시 어긋난다.
                    //    그러니 그릴 것은 전부 `chips` 가 정하고, 독은 **그리기만** 한다.
                    if (serverName != null) ServerTag(serverName, connected, serverMenu)
                    if (displayName != null) DisplayTag(displayName, onDisplayTap)
                    if (serverName != null || displayName != null) {
                        Box(Modifier.width(1.dp).height(16.dp).background(DeckColors.trackballRim))
                    }
                    chips.forEach { c ->
                        DockChip(c.label, c.on,
                                 Modifier.widthIn(min = 44.dp).testTag("chip:" + c.id),
                                 enabled = c.enabled,
                                 onLongClick = if (c.hold) ({ onChip(c.id + CHIP_HOLD) }) else null) { onChip(c.id) }
                    }
                }
                // 오른쪽에 칩이 더 있으면 끝을 흐리고 › 를 둔다 — 전에는 잘린 칩만 보여 넘길 수 있는지 알 수 없었다.
                if (chipScroll.canScrollForward) {
                    Box(Modifier.align(Alignment.CenterEnd).width(30.dp).height(26.dp)
                        .background(Brush.horizontalGradient(listOf(Color.Transparent, Color(0xFF0D1117)))),
                        contentAlignment = Alignment.CenterEnd) {
                        Text("›", color = DeckColors.accent, fontSize = 16.sp, fontWeight = FontWeight.Bold)
                    }
                }
                }

                if (full) {
                    CyberdeckKeyboard(korean, activeMods, onKey, Modifier.fillMaxWidth().weight(1f))
                    // 커버 가로에서는 트랙패드 86dp 를 키보드에 준다 — 둘 다 넣으면 둘 다 못 쓴다.
                    // (FULL 이 아닌 Panel 로 돌아가면 트랙패드가 전면에 나온다.)
                    if (!shortScreen) {
                        TrackpadStrip(sensitivity, onMove, onScroll, onClick, onButton,
                            Modifier.fillMaxWidth().height(86.dp), compact = true, zoomLevel = zoomLevel,
                            onZoom = onZoom, onMacGesture = onMacGesture,
                            onTouches = onTouches)
                    }
                } else {
                    TrackpadStrip(sensitivity, onMove, onScroll, onClick, onButton,
                        Modifier.fillMaxWidth().weight(1f), zoomLevel = zoomLevel,
                        onZoom = onZoom, onMacGesture = onMacGesture,
                        onMic = onMic, micOn = micOn, micNote = micNote,
                        onTouches = onTouches)
                    // 위 칩(⌘ / ⌘R)과 같은 상태를 아래 ⌘ 키에도 보인다. 아래 줄만 봐도 왼쪽·오른쪽을 알게.
                    val keys = remember(cmdRight) {
                        KeyRows.essential.map { if (it.label == "⌘") it.copy(label = if (cmdRight) "⌘R" else "⌘L") else it }
                    }
                    DeckKeyRow(keys, korean, activeMods, onKey,
                        Modifier.fillMaxWidth().height(40.dp))
                }
            }
        }
    }
}

/** 숨긴 독이 남기는 탭. 누르거나 밀면 돌아온다. */
@Composable
private fun BoxScope.EdgeTab(edge: DockEdge, onOpen: () -> Unit) {
    val open = rememberUpdatedState(onOpen)
    val flat = edge == DockEdge.Top || edge == DockEdge.Bottom
    Box(
        Modifier
            .align(when (edge) {
                DockEdge.Left -> Alignment.CenterStart
                DockEdge.Right -> Alignment.CenterEnd
                DockEdge.Top -> Alignment.TopCenter
                DockEdge.Bottom -> Alignment.BottomCenter
            })
            .padding(3.dp)
            .testTag("dock:edge")
            // 좌우 변에서 안쪽으로 미는 동작은 안드로이드 «뒤로»와 겹친다 — 이 탭 위에서는 시스템 제스처를 뺀다.
            .systemGestureExclusion()
            .size(if (flat) 104.dp else 30.dp, if (flat) 30.dp else 104.dp)
            .clip(RoundedCornerShape(15.dp))
            .background(Color(0xE60D1117))
            .border(1.dp, DeckColors.accent.copy(alpha = 0.7f), RoundedCornerShape(15.dp))
            .pointerInput(Unit) { detectTapGestures { open.value() } }
            .pointerInput(Unit) {
                var t = Offset.Zero
                detectDragGestures(
                    onDragStart = { t = Offset.Zero },
                    onDragEnd = { if (t.getDistance() > 10.dp.toPx()) open.value() }
                ) { _, d -> t += d }
            },
        contentAlignment = Alignment.Center
    ) {
        Text("⌨", color = DeckColors.accent, fontSize = 14.sp, fontWeight = FontWeight.Bold)
    }
}

@Composable
private fun DockChip(
    label: String,
    on: Boolean,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onClick: () -> Unit
) {
    val long = rememberUpdatedState(onLongClick)
    Box(
        modifier
            .clip(RoundedCornerShape(5.dp))
            .background(if (on) DeckColors.accent else DeckColors.keycap)
            .pointerInput(label, onLongClick != null) {
                if (onLongClick != null) detectTapGestures(onLongPress = { long.value?.invoke() }) { onClick() }
                else detectTapGestures { onClick() }
            }
            .padding(horizontal = 9.dp, vertical = 6.dp),
        contentAlignment = Alignment.Center
    ) {
        Text(label, color = when { on -> DeckColors.bg; enabled -> DeckColors.text; else -> DeckColors.textDim },
             fontSize = 11.sp, fontFamily = FontFamily.Monospace,
             fontWeight = FontWeight.Bold, maxLines = 1)
    }
}
