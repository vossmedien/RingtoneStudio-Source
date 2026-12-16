#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

device_name="${IOS_DEVICE_NAME:-${1:-}}"
if [[ -z "$device_name" ]]; then
  echo "Aufruf: $0 <iPhone-Name> oder IOS_DEVICE_NAME=<Name> $0" >&2
  exit 64
fi

capture_mode="${IOS_HARDWARE_CAPTURE_MODE:-device}"
case "$capture_mode" in
  device)
    test_selector="RingtoneStudioIOSUITests/RingtoneStudioIOSUITests/testHardwareReplayKitToneToM4RShareSheet"
    ;;
  combined)
    test_selector="RingtoneStudioIOSUITests/RingtoneStudioIOSUITests/testHardwareReplayKitCombinedToneAndMicrophoneToM4RShareSheet"
    ;;
  *)
    echo "IOS_HARDWARE_CAPTURE_MODE muss 'device' oder 'combined' sein." >&2
    exit 64
    ;;
esac

if pgrep -f '/iPhone Mirroring.app/' >/dev/null; then
  echo "iPhone-Synchronisierung muss für den ReplayKit-Hardwaretest beendet sein." >&2
  echo "Entsperre das iPhone stattdessen physisch und lasse den Bildschirm eingeschaltet." >&2
  exit 65
fi

lock_state_dir="$(mktemp -d "${TMPDIR:-/private/tmp}/RingtoneStudioLockState.XXXXXX")"
lock_state_json="$lock_state_dir/state.json"
cleanup_lock_state() {
  [[ ! -f "$lock_state_json" ]] || unlink "$lock_state_json"
  [[ ! -d "$lock_state_dir" ]] || rmdir "$lock_state_dir" 2>/dev/null || true
}
trap cleanup_lock_state EXIT
xcrun devicectl device info lockState \
  --device "$device_name" \
  --timeout 15 \
  --json-output "$lock_state_json" \
  >/dev/null
passcode_required="$(/usr/bin/plutil -extract result.passcodeRequired raw -o - "$lock_state_json")"
if [[ "$passcode_required" == "true" ]]; then
  echo "Entsperre $device_name, bevor der ReplayKit-Hardwaretest startet." >&2
  exit 66
fi
cleanup_lock_state
trap - EXIT

./Scripts/bootstrap.sh

configuration="${CONFIGURATION:-Debug}"
development_team="${DEVELOPMENT_TEAM:?DEVELOPMENT_TEAM muss für einen signierten iOS-Hardwaretest gesetzt sein.}"
derived_data="${DERIVED_DATA:-${TMPDIR:-/private/tmp}/RingtoneStudioDeviceDerivedData}"
destination="platform=iOS,name=$device_name"

echo "Baue den signierten Hardware-Testkandidaten für '$capture_mode' …"
xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS \
  -configuration "$configuration" \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 720 \
  -maximum-test-execution-time-allowance 900 \
  -only-testing:"$test_selector" \
  DEVELOPMENT_TEAM="$development_team" \
  CODE_SIGN_STYLE=Automatic \
  build-for-testing

speaker_loop_pid=""
cleanup_speaker_loop() {
  if [[ -n "$speaker_loop_pid" ]] && kill -0 "$speaker_loop_pid" 2>/dev/null; then
    while IFS= read -r child_pid; do
      [[ -z "$child_pid" ]] || kill "$child_pid" 2>/dev/null || true
    done < <(pgrep -P "$speaker_loop_pid" 2>/dev/null || true)
    kill "$speaker_loop_pid" 2>/dev/null || true
    wait "$speaker_loop_pid" 2>/dev/null || true
  fi
}

if [[ "$capture_mode" == "combined" ]]; then
  echo "Der Mac spricht während der Aufnahme wiederholt einen eindeutigen Mikrofon-Prüfsatz."
  (
    /bin/sleep 10
    while true; do
      /usr/bin/say -v Anna "Ringtone Studio Außenmikrofon Test drei sieben neun"
      /bin/sleep 5
    done
  ) &
  speaker_loop_pid="$!"
  trap cleanup_speaker_loop EXIT INT TERM
fi

echo "Starte ReplayKit → vorgewärmten lokalen Referenzton → Editor → M4R → Share-Sheet …"
echo "Apple verlangt zwei physische Bestätigungen auf dem entsperrten iPhone:"
echo "  1. Im Geräteaudio-Screen den rosa Kreis und danach 'Broadcast starten' antippen."
echo "  2. Nach dem lokalen Referenzton den Kreis und danach 'Broadcast stoppen' antippen."
xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-iOS \
  -configuration "$configuration" \
  -destination "$destination" \
  -derivedDataPath "$derived_data" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 720 \
  -maximum-test-execution-time-allowance 900 \
  -only-testing:"$test_selector" \
  DEVELOPMENT_TEAM="$development_team" \
  CODE_SIGN_STYLE=Automatic \
  test-without-building
