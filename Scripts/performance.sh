#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

export RINGTONE_STUDIO_PERF_REPETITIONS="${RINGTONE_STUDIO_PERF_REPETITIONS:-5}"
export RINGTONE_STUDIO_COARSE_BUDGET_SECONDS="${RINGTONE_STUDIO_COARSE_BUDGET_SECONDS:-0.5}"
export RINGTONE_STUDIO_FULL_BUDGET_SECONDS="${RINGTONE_STUDIO_FULL_BUDGET_SECONDS:-1.5}"
export RINGTONE_STUDIO_CACHE_BUDGET_SECONDS="${RINGTONE_STUDIO_CACHE_BUDGET_SECONDS:-0.25}"
export RINGTONE_STUDIO_RSS_BUDGET_MIB="${RINGTONE_STUDIO_RSS_BUDGET_MIB:-200}"
export RINGTONE_STUDIO_HARDWARE="$(sysctl -n hw.model 2>/dev/null || uname -m) / $(sysctl -n machdep.cpu.brand_string 2>/dev/null || true)"
export RINGTONE_STUDIO_OS="$(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
export RINGTONE_STUDIO_XCODE="$(xcodebuild -version | tr '\n' ' ')"

result_directory="$repo_root/DerivedDataPerformance/Results"
mkdir -p "$result_directory"
result_bundle="$result_directory/RingtoneStudio-Performance-$(date +%Y%m%d-%H%M%S)-$$.xcresult"

echo "Performance reference: $RINGTONE_STUDIO_HARDWARE"
echo "OS: $RINGTONE_STUDIO_OS"
echo "Xcode: $RINGTONE_STUDIO_XCODE"
echo "Release, coverage disabled, repetitions: $RINGTONE_STUDIO_PERF_REPETITIONS"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Performance \
  -configuration Release \
  -derivedDataPath "$repo_root/DerivedDataPerformance" \
  -resultBundlePath "$result_bundle" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES \
  RINGTONE_STUDIO_PERF_REPETITIONS="$RINGTONE_STUDIO_PERF_REPETITIONS" \
  RINGTONE_STUDIO_COARSE_BUDGET_SECONDS="$RINGTONE_STUDIO_COARSE_BUDGET_SECONDS" \
  RINGTONE_STUDIO_FULL_BUDGET_SECONDS="$RINGTONE_STUDIO_FULL_BUDGET_SECONDS" \
  RINGTONE_STUDIO_CACHE_BUDGET_SECONDS="$RINGTONE_STUDIO_CACHE_BUDGET_SECONDS" \
  RINGTONE_STUDIO_RSS_BUDGET_MIB="$RINGTONE_STUDIO_RSS_BUDGET_MIB" \
  RINGTONE_STUDIO_HARDWARE="$RINGTONE_STUDIO_HARDWARE" \
  RINGTONE_STUDIO_OS="$RINGTONE_STUDIO_OS" \
  RINGTONE_STUDIO_XCODE="$RINGTONE_STUDIO_XCODE" \
  test

echo "Performance result bundle: $result_bundle"
