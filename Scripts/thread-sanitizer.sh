#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

derived_data="$repo_root/DerivedDataThreadSanitizer"
result_directory="$derived_data/Results"
mkdir -p "$result_directory"
result_bundle="$result_directory/RingtoneStudio-TSAN-$(date +%Y%m%d-%H%M%S)-$$.xcresult"
export TSAN_OPTIONS="${TSAN_OPTIONS:-halt_on_error=1:history_size=7}"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-ThreadSanitizer \
  -configuration Debug \
  -derivedDataPath "$derived_data" \
  -resultBundlePath "$result_bundle" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  test

echo "Thread Sanitizer result bundle: $result_bundle"
