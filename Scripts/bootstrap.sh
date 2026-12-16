#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

xcodegen_bin="${XCODEGEN_BIN:-/opt/homebrew/bin/xcodegen}"
if [[ ! -x "$xcodegen_bin" ]]; then
  xcodegen_bin="$(command -v xcodegen || true)"
fi
if [[ -z "$xcodegen_bin" ]]; then
  echo "XcodeGen fehlt. Installiere es mit: brew install xcodegen" >&2
  exit 1
fi

fixture_missing=0
for fixture in \
  e2e-sine-62s.wav \
  format-sine-2s.wav \
  format-sine-2s.aiff \
  format-sine-2s.caf \
  format-sine-2s.m4a \
  format-sine-2s.mp3
do
  if [[ ! -f "Tests/Fixtures/$fixture" ]]; then
    fixture_missing=1
  fi
done
if [[ "$fixture_missing" == "1" ]]; then
  ./Scripts/generate-fixtures.sh
fi

"$xcodegen_bin" generate
xcodebuild -project RingtoneStudio.xcodeproj -scheme RingtoneStudio -showBuildSettings >/dev/null
echo "RingtoneStudio.xcodeproj wurde erfolgreich erzeugt."
