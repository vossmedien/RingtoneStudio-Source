#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Release \
  -configuration Release \
  -derivedDataPath "$repo_root/DerivedDataAnalyze" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO \
  analyze
