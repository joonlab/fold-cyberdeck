#!/bin/zsh
# iOS 프로토콜이 deckd 와 바이트 단위로 같은지 본다(deckd run.sh golden 의 iOS 판).
# 1) Protocol.swift 가 deckd 원본과 같은가  2) DISPLAYS 골든  3) INPUT 골든(deckd --decode-input)  4) 오디오 골든 4종
# 모노레포 기준: ios/ 옆의 mac/. 다른 위치면 DECKD_DIR 로 덮어쓴다.
H=${0:A:h}
M=${DECKD_DIR:-$H/../mac}
D=$M/.build/release/deckd; [ -x $D ] || D=$M/.build/debug/deckd
P=$H/FoldLab/Net/ProtocolClient.swift
BAD=0
cmp -s $M/Sources/deckd/Protocol.swift $H/FoldLab/Net/Protocol.swift \
  && echo "✅ Protocol.swift = deckd 원본" || { echo "❌ Protocol.swift 가 deckd 와 다르다 — 다시 복사"; BAD=1; }
SW=$($D --print-protocol-golden); IV=$(grep -oE 'goldenHexAndroid = "[0-9a-f]+"' $P | sed -E 's/.*"([0-9a-f]+)"/\1/')
[ -n "$SW" ] && [ "$SW" = "$IV" ] && echo "✅ DISPLAYS 골든 일치 (${#SW}자)" || { echo "❌ DISPLAYS 골든 불일치"; BAD=1; }
IH=$(grep -E 'static let hex = ' $P | grep -oE '"[0-9a-f]+"' | tr -d '"\n'); ID=$(grep -oE 'static let decoded = "[^"]+"' $P | sed -E 's/.*"([^"]+)"/\1/')
IS=$($D --decode-input "$IH")
[ "$IS" = "$ID" ] && echo "✅ INPUT 골든 일치 — $IS" || { echo "❌ INPUT 골든 불일치: $IS"; BAD=1; }
# 4) 오디오 골든(deckd --print-audio-golden ↔ ProtocolClient.swift 의 AUDIO_GOLDEN_<이름>)
AG=$($D --print-audio-golden 2>/dev/null)
if [ -z "$AG" ]; then echo "❌ deckd 가 --print-audio-golden 을 모른다(오디오 전 빌드)"; BAD=1; else
  for line in ${(f)AG}; do
    k=${line%%=*}; v=${line#*=}
    CV=$(grep -oE "AUDIO_GOLDEN_${k} *= *\"[0-9a-f]*\"" $P | head -1 | sed -E 's/.*"([0-9a-f]*)"/\1/')
    if [ -z "$CV" ]; then echo "❌ 오디오 골든 $k — ProtocolClient.swift 에 없음"; BAD=1
    elif [ "$CV" = "$v" ]; then echo "✅ 오디오 골든 $k 일치 ($v)"
    else echo "❌ 오디오 골든 $k 불일치: deckd $v ≠ iOS $CV"; BAD=1; fi
  done
fi
echo "(인코더가 이 hex 를 실제로 만드는지는 FoldLabTests testI01·testA01~ 이 본다: xcodebuild … test)"
exit $BAD
