#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Verwendung: $0 /Pfad/zu/Klingelton.m4r" >&2
  exit 64
fi

audio_path="$1"
ffprobe_bin="${FFPROBE_BIN:-$(command -v ffprobe || true)}"
ffmpeg_bin="${FFMPEG_BIN:-$(command -v ffmpeg || true)}"
if [[ -z "$ffprobe_bin" ]]; then
  echo "ffprobe fehlt." >&2
  exit 1
fi
if [[ -z "$ffmpeg_bin" ]]; then
  echo "ffmpeg fehlt." >&2
  exit 1
fi
if [[ ! -f "$audio_path" ]]; then
  echo "Exportdatei fehlt: $audio_path" >&2
  exit 1
fi
if [[ -L "$audio_path" ]]; then
  echo "Exportdatei darf kein symbolischer Link sein: $audio_path" >&2
  exit 1
fi
case "${audio_path##*.}" in
  m4r | m4a) ;;
  *)
    echo "Exportdatei muss .m4r oder .m4a verwenden." >&2
    exit 1
    ;;
esac

probe_stream() {
  "$ffprobe_bin" -v error -select_streams a:0 \
    -show_entries "stream=$1" -of default=noprint_wrappers=1:nokey=1 "$audio_path"
}

probe_format() {
  "$ffprobe_bin" -v error \
    -show_entries "format=$1" -of default=noprint_wrappers=1:nokey=1 "$audio_path"
}

codec="$(probe_stream codec_name)"
profile="$(probe_stream profile)"
sample_rate="$(probe_stream sample_rate)"
channels="$(probe_stream channels)"
bit_rate="$(probe_stream bit_rate)"
duration="$(probe_format duration)"
file_size="$(probe_format size)"

[[ "$codec" == "aac" ]] || {
  echo "Codec ist nicht AAC: $codec" >&2
  exit 1
}
[[ "$profile" == "LC" ]] || {
  echo "AAC-Profil ist nicht LC: $profile" >&2
  exit 1
}
[[ "$sample_rate" == "44100" ]] || {
  echo "Abtastrate ist nicht 44.100 Hz: $sample_rate" >&2
  exit 1
}
[[ "$channels" == "2" ]] || {
  echo "Kanalzahl ist nicht Stereo: $channels" >&2
  exit 1
}
awk -v value="$bit_rate" 'BEGIN { exit !(value >= 248000 && value <= 264000) }' || {
  echo "Stream-Bitrate liegt nicht im 256-kbit/s-Toleranzbereich: $bit_rate" >&2
  exit 1
}
awk -v value="$duration" 'BEGIN { exit !(value > 0 && value <= 30.12) }' || {
  echo "Dauer liegt außerhalb 0–30,12 Sekunden: $duration" >&2
  exit 1
}
awk -v value="$file_size" 'BEGIN { exit !(value > 0) }' || {
  echo "Exportdatei ist leer." >&2
  exit 1
}

"$ffmpeg_bin" -v error -i "$audio_path" -f null -

echo "AAC-LC geprüft: ${sample_rate} Hz, ${channels} Kanäle, ${bit_rate} bit/s, ${duration} s, ${file_size} Bytes"
