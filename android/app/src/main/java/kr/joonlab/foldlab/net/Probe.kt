package kr.joonlab.foldlab.net

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.SocketTimeoutException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * 맥 선택 목록의 «살아 있나» 표시용 — PING 한 번 보내고 PONG 왕복 ms. 응답이 없으면 null.
 *
 * 🚨 **지금 스트리밍 중인 맥에는 쓰지 않는다.** deckd 는 «마지막으로 패킷을 보낸 주소»에
 *    응답하므로(Transport.peer), 다른 소켓에서 PING 을 쏘면 영상이 그 소켓으로 새어 끊긴다.
 *    붙어 있는 맥은 [DeckStats.latencyMs] 를 쓴다.
 * 본문은 시각 8바이트만 — 버튼 바이트를 붙이면 deckd 가 그 값으로 버튼을 «대조해 풀어» 버린다.
 */
suspend fun probeDeck(host: String, port: Int, token: String, timeoutMs: Int = 900): Int? =
    withContext(Dispatchers.IO) {
        runCatching {
            DatagramSocket().use { s ->
                s.soTimeout = timeoutMs
                val tag = Proto.tokenTag(token)
                val t0 = System.currentTimeMillis()
                val body = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).putLong(t0).array()
                val out = Proto.frame(Proto.PING, tag, body)
                s.send(DatagramPacket(out, out.size, InetAddress.getByName(host), port))
                val buf = ByteArray(2048)
                val deadline = t0 + timeoutMs
                while (System.currentTimeMillis() < deadline) {
                    val p = DatagramPacket(buf, buf.size)
                    try { s.receive(p) } catch (_: SocketTimeoutException) { return@use null }
                    if (Proto.typeOf(buf, p.length, tag) == Proto.PONG) {
                        return@use (System.currentTimeMillis() - t0).toInt()
                    }
                }
                null
            }
        }.getOrNull()
    }
