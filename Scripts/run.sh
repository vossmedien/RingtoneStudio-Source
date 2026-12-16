#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/build.sh

app_path="$repo_root/DerivedData/Build/Products/Debug/Ringtone Studio.app"
if [[ "$#" -gt 0 ]]; then
  open -n "$app_path" --args "$@"
else
  open -n "$app_path"
fi

echo "Ringtone Studio gestartet: $app_path"
