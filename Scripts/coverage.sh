#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

derived_data="$repo_root/DerivedDataCoverage"
result_directory="$derived_data/Results"
mkdir -p "$result_directory"
result_bundle="$result_directory/RingtoneStudio-Coverage-$(date +%Y%m%d-%H%M%S)-$$.xcresult"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Unit \
  -configuration Debug \
  -derivedDataPath "$derived_data" \
  -resultBundlePath "$result_bundle" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  test

echo "Coverage result bundle: $result_bundle"
xcrun xccov view --report --only-targets "$result_bundle"
