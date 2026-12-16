#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

configuration="${CONFIGURATION:-Debug}"
derived_data="${DERIVED_DATA:-$repo_root/DerivedData}"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio \
  -configuration "$configuration" \
  -derivedDataPath "$derived_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  build

echo "Build: $derived_data/Build/Products/$configuration/Ringtone Studio.app"
