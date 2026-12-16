#!/bin/bash
# deckd 끝단 시험 — 시험 모드(DECKD_TEST_MODE=1)로 127.0.0.1 에 띄우고 가짜 UDP 클라이언트를 붙인다.
#
# 확인하는 것
#   (a) 바인딩 주소: 기본이 127.0.0.1 이고, 시험 모드는 0.0.0.0 을 거절한다
#   (b) 대기열이 밀릴 때: 영상을 버리고 키프레임을 다시 요청한다(버린 프레임은 번호를 받지 않는다)
#   (c) BYE 정리: 영상·소리가 멈추고, 가짜 음소거가 되돌려지고, 다시 HELLO 하면 새 세션이 열린다
#
# 진짜 화면·소리·입력은 건드리지 않는다. 시험 모드의 deckd 는 화면을 캡처하지 않고(합성 프레임),
# 맥 출력 장치를 음소거하지 않고(가짜 음소거), 입력을 주입하지 않는다(풀어서 로그만 남긴다).
# HOME 은 임시 폴더로 바꿔 띄운다 — ~/.config/deckd 에 아무것도 쓰지 않는다.
#
#   mac/scripts/e2e.sh          또는   mac/run.sh e2e
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
S="$(cd "$(dirname "$0")" && pwd)"
D="$(cd "$S/.." && pwd)"
BIN="$D/.build/debug/deckd"
CLIENT="$S/fake_client.py"

echo "▶ 빌드 (debug)"
swift build --package-path "$D" >/dev/null 2>&1 || { swift build --package-path "$D"; echo "❌ 빌드 실패"; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/deckd-e2e.XXXXXX")"
FAKE_HOME="$WORK/home"; mkdir -p "$FAKE_HOME"
TOKEN="$(/usr/bin/openssl rand -hex 16)"   # 이 시험에서만 쓰는 토큰
PID=""
FAILS=0

ok()   { echo "  ok   $*"; }
fail() { echo "  FAIL $*"; FAILS=$((FAILS + 1)); }

free_port() {
  python3 -c 'import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'
}

# start <로그파일> <포트> [deckd 인자...]
start() {
  local log="$1" port="$2"; shift 2
  env HOME="$FAKE_HOME" DECKD_TEST_MODE=1 "$BIN" --port "$port" --token "$TOKEN" "$@" >"$log" 2>&1 &
  PID=$!
  for _ in $(seq 1 50); do
    grep -q "대기 중" "$log" 2>/dev/null && return 0
    kill -0 "$PID" 2>/dev/null || break
    sleep 0.1
  done
  echo "❌ deckd 가 뜨지 않았다:"; cat "$log"; return 1
}

stop() {
  [ -n "$PID" ] || return 0
  kill "$PID" 2>/dev/null
  for _ in $(seq 1 30); do kill -0 "$PID" 2>/dev/null || break; sleep 0.1; done
  kill -9 "$PID" 2>/dev/null
  wait "$PID" 2>/dev/null
  PID=""
}
trap stop EXIT

# ── (a) 바인딩 주소 ────────────────────────────────────────────────────────────
echo "▶ (a) 바인딩 주소"
P="$(free_port)"
LOG_A="$WORK/steady.log"
start "$LOG_A" "$P" || exit 1
if grep -q "대기 중 — 127.0.0.1:$P " "$LOG_A"; then ok "로그: 127.0.0.1:$P 에서 대기"; else fail "로그에 127.0.0.1:$P 가 없다"; fi
SOCKS="$(lsof -nP -a -p "$PID" -iUDP 2>/dev/null | tail -n +2 | awk '{print $NF}')"
if [ "$SOCKS" = "127.0.0.1:$P" ]; then ok "열린 UDP 소켓은 127.0.0.1:$P 하나"; else fail "열린 UDP 소켓: ${SOCKS:-(없음)}"; fi

env HOME="$FAKE_HOME" DECKD_TEST_MODE=1 "$BIN" --bind 0.0.0.0 --port "$(free_port)" --token "$TOKEN" >"$WORK/bind-any.log" 2>&1
RC=$?
if [ "$RC" -eq 2 ] && grep -q "거절" "$WORK/bind-any.log"; then ok "시험 모드는 --bind 0.0.0.0 을 거절한다(종료 코드 2)"; else fail "--bind 0.0.0.0 이 거절되지 않았다(rc=$RC)"; fi

# ── (c) 정상 흐름 + 입력 + 소리 모드 + BYE 정리 ─────────────────────────────────
echo "▶ (c) 정상 흐름 · BYE 정리"
python3 "$CLIENT" --port "$P" --token "$TOKEN" steady || FAILS=$((FAILS + 1))
sleep 0.3
grep -q "🧪 입력 2개 받음(주입 안 함)" "$LOG_A"     && ok "입력은 가짜 주입기로 갔다"          || fail "가짜 주입기 로그가 없다"
grep -q "🧪 맥 음소거(가짜)" "$LOG_A"               && ok "모드 1 에서 가짜 음소거"             || fail "가짜 음소거 로그가 없다"
grep -q "🧪 맥 음소거 되돌림(가짜) — 클라이언트 종료" "$LOG_A" && ok "BYE 에서 음소거를 되돌렸다" || fail "BYE 뒤 음소거 되돌림 로그가 없다"
grep -q "⏹  캡처 정지 — 클라이언트 종료" "$LOG_A"   && ok "BYE 에서 송출을 내렸다"              || fail "BYE 뒤 송출 정지 로그가 없다"
stop

# 진짜 장치를 건드리지 않았는지
grep -q "🖥  캡처 " "$LOG_A"   && fail "화면 캡처를 시작했다"            || ok "화면 캡처를 시작하지 않았다"
grep -q "손쉬운 사용" "$LOG_A" && fail "손쉬운 사용 권한을 확인했다"      || ok "손쉬운 사용 권한 요청 없음"
grep -q "🔈 " "$LOG_A"         && fail "실제 출력 장치 로그가 있다"        || ok "실제 출력 장치를 건드리지 않았다"
LEFT="$(find "$FAKE_HOME" -type f | wc -l | tr -d ' ')"
[ "$LEFT" = "0" ] && ok "임시 HOME 에 파일을 만들지 않았다(토큰·음소거 복원 파일 없음)" || fail "임시 HOME 에 파일 $LEFT 개"

# ── (b) 대기열이 밀릴 때 ───────────────────────────────────────────────────────
# 버스트 상한 4Mbps 에 키프레임 64KB(송신 약 130ms)·델타 10KB·30fps. 평소에는 상한 안에 든다.
# 1초 시점에 키프레임 두 배 크기 델타 6장(장면 전환 흉내)이 나와 대기열이 300ms 를 넘는다. 클라이언트는 키프레임을 요청하지 않는다.
echo "▶ (b) 대기열 밀림 → 버리기 · 키프레임 재요청"
P="$(free_port)"
LOG_B="$WORK/backlog.log"
start "$LOG_B" "$P" --synthetic 64 --synthetic-delta 10 --synthetic-spike 1 --burst-mbps 4 --fps 30 -v || exit 1
python3 "$CLIENT" --port "$P" --token "$TOKEN" backlog || FAILS=$((FAILS + 1))
sleep 0.3
stop
grep -q "⏬ 송신 대기" "$LOG_B" && ok "서버가 기준을 넘어 버리기 시작했다" || fail "버리기 로그(⏬)가 없다"
grep -Eq "버림 영상 [1-9]" "$LOG_B" && ok "초당 통계에 버린 영상 수가 찍혔다" || fail "통계에 버린 영상이 없다"
NREQ="$(grep -c "🧪 대기열 판단으로 키프레임 재요청" "$LOG_B")"
[ "$NREQ" -ge 1 ] && ok "대기열이 풀린 뒤 서버가 스스로 키프레임을 $NREQ 번 다시 요청했다" || fail "서버의 키프레임 재요청이 없다"

echo
echo "로그: $WORK"
if [ "$FAILS" -eq 0 ]; then echo "✅ e2e 통과"; exit 0; fi
echo "❌ e2e 실패 $FAILS 건"; exit 1
