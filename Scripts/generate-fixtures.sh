#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
mkdir -p Tests/Fixtures

ffmpeg_bin="${FFMPEG_BIN:-$(command -v ffmpeg || true)}"
if [[ -z "$ffmpeg_bin" ]]; then
  echo "ffmpeg fehlt; die synthetische E2E-Fixture kann nicht erzeugt werden." >&2
  exit 1
fi

"$ffmpeg_bin" -hide_banner -loglevel error -y \
  -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=62" \
  -af "volume=0.45" -ac 1 -ar 44100 -c:a pcm_s16le \
  Tests/Fixtures/e2e-sine-62s.wav

for fixture in \
  "format-sine-2s.wav:pcm_s16le" \
  "format-sine-2s.aiff:pcm_s16be" \
  "format-sine-2s.caf:pcm_s16le" \
  "format-sine-2s.m4a:aac" \
  "format-sine-2s.mp3:libmp3lame"
do
  name="${fixture%%:*}"
  codec="${fixture##*:}"
  "$ffmpeg_bin" -hide_banner -loglevel error -y \
    -f lavfi -i "sine=frequency=523.25:sample_rate=44100:duration=2" \
    -af "volume=0.35" -ac 1 -ar 44100 -c:a "$codec" \
    "Tests/Fixtures/$name"
done

echo "Synthetische E2E- und Format-Fixtures erzeugt."
