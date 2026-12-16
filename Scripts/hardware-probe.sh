#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

kind="${1:-microphone}"
duration="${2:-5}"
if [[ "$kind" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  duration="$kind"
  kind="microphone"
fi
if [[ "$kind" != "microphone" && "$kind" != "system-audio" ]]; then
  echo "Quelle muss microphone oder system-audio sein." >&2
  exit 2
fi
if ! [[ "$duration" =~ ^[0-9]+([.][0-9]+)?$ ]] \
  || ! awk -v duration="$duration" 'BEGIN { exit !(duration >= 1 && duration <= 900) }'; then
  echo "Dauer muss zwischen 1 und 900 Sekunden liegen." >&2
  exit 2
fi

team_id="${TEAM_ID:?TEAM_ID muss für den TCC-stabil signierten Hardware-Probe gesetzt sein.}"
sign_identity="${SIGN_IDENTITY:-Developer ID Application}"
derived_data="$repo_root/DerivedDataHardwareProbeDeveloperID"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Hardware \
  -configuration Debug \
  -derivedDataPath "$derived_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$sign_identity" \
  DEVELOPMENT_TEAM="$team_id" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  build

app_path="$derived_data/Build/Products/Debug/Ringtone Studio.app"
codesign --verify --deep --strict --verbose=2 "$app_path"

arguments=(
  "--hardware-probe-$kind"
  "--hardware-probe-duration=$duration"
)
if [[ "$kind" == "microphone" && -n "${DEVICE_ID:-}" ]]; then
  arguments+=("--hardware-probe-device-id=$DEVICE_ID")
fi

exec "$app_path/Contents/MacOS/Ringtone Studio" "${arguments[@]}"
