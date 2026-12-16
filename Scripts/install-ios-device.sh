#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

device_name="${IOS_DEVICE_NAME:-${1:-}}"
if [[ -z "$device_name" ]]; then
  echo "Aufruf: $0 <iPhone-Name> oder IOS_DEVICE_NAME=<Name> $0" >&2
  exit 64
fi

./Scripts/bootstrap.sh

configuration="${CONFIGURATION:-Debug}"
development_team="${DEVELOPMENT_TEAM:?DEVELOPMENT_TEAM muss für die signierte iOS-Installation gesetzt sein.}"
derived_data="${DERIVED_DATA:-${TMPDIR:-/private/tmp}/RingtoneStudioDeviceDerivedData}"
destination="platform=iOS,name=$device_name"

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS \
  -configuration "$configuration" \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$development_team" \
  CODE_SIGN_STYLE=Automatic \
  build

app_bundle="$derived_data/Build/Products/$configuration-iphoneos/Ringtone Studio.app"
codesign --verify --deep --strict --verbose=2 "$app_bundle"
xcrun devicectl device install app --device "$device_name" "$app_bundle" --timeout 120
echo "Ringtone Studio wurde auf $device_name installiert."

if [[ "${SKIP_LAUNCH:-0}" != "1" ]]; then
  xcrun devicectl device process launch \
    --device "$device_name" \
    --terminate-existing \
    --timeout 30 \
    de.vossmedien.ringtonestudio.ios
  echo "Ringtone Studio wurde auf $device_name gestartet."
fi
