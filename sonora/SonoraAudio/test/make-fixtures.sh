#!/bin/sh
# Make the gapless test fixtures: one continuous test tone (441 Hz left, 882 Hz right,
# half scale, 16-bit 44.1 kHz, 180000 frames) cut into three files at odd sample
# positions, then encoded in every format Sonora decodes. gaplesstest decodes the
# three files back to back and checks the result against the tone, sample by sample.
#
# Runs on a modern Mac (needs python3, flac, lame, ffmpeg from MacPorts, and Apple's
# afconvert for the iTunes-style AAC and ALAC files). The output is committed, so the
# quad never has to run this.
#
#   ./make-fixtures.sh [outdir]          # default: fixtures/
#   ./make-fixtures.sh --bench [outdir]  # also 30 s benchmark files (24/96 FLAC, 16/44.1 FLAC,
#                                       320k MP3) for CPU tests (not committed)
set -e
BENCH=0
[ "$1" = "--bench" ] && { BENCH=1; shift; }
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/fixtures}
PATH=/opt/local/bin:$PATH
mkdir -p "$OUT"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

python3 -I - "$TMP" <<'EOF'
import math, struct, sys, wave
out = sys.argv[1]
N, RATE = 180000, 44100
cuts = [0, 60001, 123457, N]
def frame(n):
    l = int(round(16383.5 * math.sin(2 * math.pi * 441 * n / RATE)))
    r = int(round(16383.5 * math.sin(2 * math.pi * 882 * n / RATE)))
    return struct.pack('<hh', l, r)
for k in range(3):
    w = wave.open('%s/part%d.wav' % (out, k + 1), 'wb')
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(RATE)
    w.writeframes(b''.join(frame(n) for n in range(cuts[k], cuts[k + 1])))
    w.close()
EOF

for k in 1 2 3; do
  p=$TMP/part$k.wav
  cp "$p" "$OUT/wav-$k.wav"
  ffmpeg -loglevel error -y -i "$p" -c:a pcm_s16be "$OUT/aiff-$k.aif"
  flac -s -f -8 -o "$OUT/flac-$k.flac" "$p"
  ffmpeg -loglevel error -y -i "$p" -c:a wavpack "$OUT/wavpack-$k.wv"
  afconvert -f m4af -d alac "$p" "$OUT/alac-$k.m4a"
  lame --quiet -b 320 --noreplaygain "$p" "$OUT/mp3-$k.mp3"
  afconvert -f m4af -d aac -b 256000 "$p" "$OUT/aac-itunes-$k.m4a"
  ffmpeg -loglevel error -y -i "$p" -c:a aac -b:a 256k "$OUT/aac-ffmpeg-$k.m4a"
done

if [ $BENCH = 1 ]; then
  # 30 s of pink-ish noise under a tone, 24-bit 96 kHz: close to worst-case FLAC work
  ffmpeg -loglevel error -y -f lavfi -i "anoisesrc=color=pink:amplitude=0.3:r=96000:d=30" \
         -f lavfi -i "sine=f=440:r=96000:d=30" -filter_complex "amix=inputs=2,aformat=channel_layouts=stereo" \
         -c:a flac -sample_fmt s32 -bits_per_raw_sample 24 "$OUT/bench-24-96.flac"
  ffmpeg -loglevel error -y -i "$OUT/bench-24-96.flac" -ar 44100 -sample_fmt s16 "$OUT/bench-16-44.flac"
  ffmpeg -loglevel error -y -i "$OUT/bench-24-96.flac" -ar 44100 -b:a 320k "$OUT/bench-320.mp3"
fi
ls -l "$OUT"
