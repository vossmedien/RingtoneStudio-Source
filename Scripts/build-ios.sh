#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

configuration="${CONFIGURATION:-Debug}"
derived_data="${DERIVED_DATA:-$repo_root/DerivedDataIOS}"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS \
  -configuration "$configuration" \
  -destination "generic/platform=iOS Simulator" \
  -derivedDataPath "$derived_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  build

echo "iOS-Build: $derived_data/Build/Products/$configuration-iphonesimulator/Ringtone Studio.app"
