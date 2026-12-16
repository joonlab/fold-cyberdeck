#!/usr/bin/env python3
"""deckd 시험 모드(DECKD_TEST_MODE=1)에 붙는 가짜 UDP 클라이언트.

폰 앱 대신 HELLO·PING·INPUT·AUDIO_MODE·BYE 를 보내고, 받은 WELCOME·VIDEO·AUDIO·AUDIO_STATE 를 세어
판정한다. 바이트 형식은 mac/Sources/deckd/Protocol.swift 와 같다(정수는 빅엔디안).

  python3 fake_client.py --port N --token T steady    # 정상 흐름 + 입력 + 소리 모드 + BYE 정리
  python3 fake_client.py --port N --token T backlog   # 대기열이 밀릴 때 버리기·키프레임 재요청

통과하면 «PASS ...» 줄을 찍고 0, 실패하면 «FAIL ...» 줄을 찍고 1 로 끝난다.
표준 라이브러리만 쓴다.
"""
import argparse
import hashlib
import socket
import struct
import sys
import time

HELLO, WELCOME, BYE, VIDEO, INPUT, PING, PONG, STATS = 0x01, 0x02, 0x03, 0x10, 0x20, 0x30, 0x31, 0x40
KEYREQ, AUDIO_MODE, AUDIO, AUDIO_STATE = 0x50, 0x70, 0x71, 0x72

failures = []


def check(ok, what):
    print(("  ok   " if ok else "  FAIL ") + what, flush=True)
    if not ok:
        failures.append(what)


class Client:
    def __init__(self, host, port, token):
        self.addr = (host, port)
        self.tag = hashlib.sha256(token.encode()).digest()[:8]
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 4 << 20)
        self.sock.bind(("127.0.0.1", 0))
        self.sock.settimeout(0.05)
        self.reset_counts()
        self.last_ping = 0.0

    def reset_counts(self):
        self.welcome = None
        self.frames = {}          # fid -> {"total": n, "got": set(), "key": bool, "first": t}
        self.fid_order = []       # 처음 본 순서
        self.audio_packets = 0
        self.audio_states = []
        self.video_packets = 0

    def send(self, ptype, body=b""):
        hdr = b"DECK" + bytes([1, ptype, 0, 0]) + self.tag
        self.sock.sendto(hdr + body, self.addr)

    def hello(self, w=1080, h=1080):
        self.send(HELLO, struct.pack(">HHH", w, h, 420))

    def ping(self):
        self.send(PING, struct.pack(">QB", int(time.time() * 1000), 0))

    def pump(self, seconds):
        """seconds 동안 받으며 1초마다 PING 을 보낸다(폰과 같다)."""
        end = time.time() + seconds
        while time.time() < end:
            now = time.time()
            if now - self.last_ping > 1.0:
                self.ping()
                self.last_ping = now
            try:
                data, _ = self.sock.recvfrom(65535)
            except socket.timeout:
                continue
            if len(data) < 16 or data[:4] != b"DECK" or data[8:16] != self.tag:
                continue
            t, body = data[5], data[16:]
            if t == WELCOME:
                sid, w, h, codec, fps = struct.unpack(">IHHBH", body[:11])
                caps = body[11] if len(body) >= 19 else 0
                self.welcome = {"sid": sid, "w": w, "h": h, "fps": fps, "caps": caps}
            elif t == VIDEO:
                self.video_packets += 1
                fid, idx, total, flags, _, n = struct.unpack(">IHHBBH", body[:12])
                f = self.frames.get(fid)
                if f is None:
                    f = {"total": total, "got": set(), "key": bool(flags & 1), "first": time.time()}
                    self.frames[fid] = f
                    self.fid_order.append(fid)
                f["got"].add(idx)
            elif t == AUDIO:
                self.audio_packets += 1
            elif t == AUDIO_STATE:
                mode, flags, kbps = struct.unpack(">BBH", body[:4])
                self.audio_states.append((mode, flags))

    def complete(self):
        return [fid for fid in self.fid_order if len(self.frames[fid]["got"]) == self.frames[fid]["total"]]

    def keyframes(self):
        return [fid for fid in self.fid_order if self.frames[fid]["key"]]


def contiguous(fids):
    s = sorted(fids)
    return all(b - a == 1 for a, b in zip(s, s[1:]))


def scenario_steady(c):
    print("[steady] HELLO → 정상 송출", flush=True)
    c.hello()
    c.pump(2.0)
    check(c.welcome is not None, "WELCOME 을 받았다")
    n = len(c.fid_order)
    check(n >= 30, f"2초 동안 영상 프레임 {n}개(30개 이상)")
    check(contiguous(c.fid_order), "frameId 가 빈 번호 없이 이어진다")
    done = len(c.complete())
    # 마지막 프레임은 받는 도중에 끊었을 수 있다 — 그 하나는 빼고 본다.
    check(done >= n - 1, f"모든 프레임의 조각이 다 왔다({done}/{n}, 마지막 프레임 제외)")
    check(len(c.keyframes()) == 1, f"키프레임은 첫 프레임 하나뿐({len(c.keyframes())}개) — 밀리지 않았으니 재요청도 없다")

    print("[steady] INPUT 배치(가짜 주입기)", flush=True)
    # count=2: moveRel(5,-3), keyDown(0x00, 0)
    c.send(INPUT, bytes([2]) + bytes([3]) + struct.pack(">hh", 5, -3) + bytes([1]) + struct.pack(">HI", 0, 0))

    print("[steady] AUDIO_MODE 1(이 기기로, 맥 음소거)", flush=True)
    caps = (c.welcome or {}).get("caps", 0)
    check(caps & 1 == 1, "WELCOME 의 audioCaps 에 송출 가능 비트")
    c.audio_states.clear()
    c.send(AUDIO_MODE, bytes([1]))
    c.pump(1.0)
    st = c.audio_states[-1] if c.audio_states else (None, 0)
    check(st[0] == 1 and st[1] & 0b10, f"AUDIO_STATE 가 모드 1·맥 음소거로 왔다({st})")
    check(c.audio_packets >= 20, f"소리 패킷 {c.audio_packets}개(1초에 20개 이상)")

    print("[steady] BYE → 정리", flush=True)
    c.send(BYE)
    c.pump(0.5)                     # 이미 날아오던 패킷은 흘려보낸다
    before_v, before_a = c.video_packets, c.audio_packets
    c.pump(1.5)
    check(c.video_packets == before_v, f"BYE 뒤 영상이 멈췄다(+{c.video_packets - before_v})")
    check(c.audio_packets == before_a, f"BYE 뒤 소리가 멈췄다(+{c.audio_packets - before_a})")

    print("[steady] 다시 HELLO → 새 세션", flush=True)
    old_sid = (c.welcome or {}).get("sid")
    c.reset_counts()
    c.hello()
    c.pump(1.0)
    check(c.welcome is not None and c.welcome["sid"] != old_sid, "새 세션 번호로 WELCOME 을 받았다")
    check(len(c.fid_order) > 0, "다시 영상이 온다")
    c.send(BYE)
    c.pump(0.3)


def frames_between(c, t0, t1):
    return [fid for fid in c.fid_order if t0 <= c.frames[fid]["first"] < t1]


def scenario_backlog(c):
    """서버가 1초 시점에 키프레임 두 배 크기 델타 6장을 낸다(deckd --synthetic-spike 1).

    버스트 상한으로 다 못 보내 대기열이 기준을 넘는다. 서버는 영상을 버리고, 키프레임이 들어갈 자리가
    나면 스스로 키프레임을 한 번 요청한 뒤 델타를 이어 보내야 한다. 이 클라이언트는 키프레임을 요청하지 않는다.
    """
    print("[backlog] HELLO → 1초에 장면 전환, 3.5초 받기", flush=True)
    t0 = time.time()
    c.hello()
    c.pump(3.5)
    t_end = time.time()
    check(c.welcome is not None, "WELCOME 을 받았다")
    fps = int((c.welcome or {}).get("fps", 30))
    spike = frames_between(c, t0 + 1.0, t0 + 2.0)
    check(len(spike) <= fps * 0.8, f"장면 전환 뒤 1초(1~2초)에 받은 프레임 {len(spike)}개 — {int(fps * 0.8)}개 이하(버렸다)")
    check(contiguous(c.fid_order), "frameId 가 빈 번호 없이 이어진다(버린 프레임은 번호를 받지 않는다)")
    keys = c.keyframes()
    check(len(keys) == 2, f"키프레임 {len(keys)}개 — 첫 프레임과 서버의 재요청 한 번(2개)")
    incomplete = [fid for fid in keys if len(c.frames[fid]["got"]) != c.frames[fid]["total"]]
    check(not incomplete, "키프레임은 조각이 다 왔다")
    if len(keys) == 2:
        check(c.frames[keys[1]]["first"] - t0 > 1.0, "두 번째 키프레임은 장면 전환(1초) 뒤에 나왔다")
    last = frames_between(c, t_end - 1.0, t_end)
    last_keys = [f for f in last if c.frames[f]["key"]]
    last_deltas = [f for f in last if not c.frames[f]["key"]]
    check(len(last_keys) == 0, f"마지막 1초 키프레임 {len(last_keys)}개(0개) — 키프레임만 나가는 순환이 없다")
    check(len(last_deltas) >= fps * 0.8, f"마지막 1초 델타 {len(last_deltas)}개({int(fps * 0.8)}개 이상)")
    c.send(BYE)
    c.pump(0.3)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--token", required=True)
    ap.add_argument("scenario", choices=["steady", "backlog"])
    a = ap.parse_args()
    c = Client(a.host, a.port, a.token)
    {"steady": scenario_steady, "backlog": scenario_backlog}[a.scenario](c)
    if failures:
        print(f"FAIL {a.scenario}: {len(failures)}건", flush=True)
        sys.exit(1)
    print(f"PASS {a.scenario}", flush=True)


if __name__ == "__main__":
    main()
