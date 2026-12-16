#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

unit_data="$repo_root/DerivedDataTests"
xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Unit \
  -configuration Debug \
  -derivedDataPath "$unit_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  test

if [[ "${SKIP_UI_TESTS:-0}" == "1" ]]; then
  echo "UI-Tests wurden mit SKIP_UI_TESTS=1 ausgelassen."
  exit 0
fi

ui_data="$repo_root/DerivedDataUITests"
if ! xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-UI \
  -configuration Debug \
  -derivedDataPath "$ui_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  test; then
  echo "UI-Tests fehlgeschlagen. Prüfe insbesondere Datenschutz & Sicherheit > Bedienungshilfen für Xcode/Test-Runner." >&2
  exit 1
fi
