#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

destination="${IOS_DESTINATION:-platform=iOS Simulator,name=Ringtone Studio QA,OS=latest}"
derived_data="${DERIVED_DATA:-$repo_root/DerivedDataIOSTests}"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS-Unit \
  -configuration Debug \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  test

if [[ "${SKIP_UI_TESTS:-0}" == "1" ]]; then
  echo "iOS-UI-Tests wurden mit SKIP_UI_TESTS=1 ausgelassen."
  exit 0
fi

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS \
  -configuration Debug \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  -enableCodeCoverage NO \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 90 \
  -maximum-test-execution-time-allowance 120 \
  -only-testing:RingtoneStudioIOSUITests \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  test
