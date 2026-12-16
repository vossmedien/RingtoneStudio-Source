#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
./Scripts/bootstrap.sh

source_sha="$(git rev-parse HEAD)"
working_tree_state="clean"
source_state_sha256="$source_sha"
if [[ -n "$(git status --porcelain=v1)" ]]; then
  if [[ "${ALLOW_DIRTY_ARCHIVE_FOR_LOCAL_VERIFICATION:-0}" != "1" ]]; then
    echo "Release abgebrochen: Für ein reproduzierbares Archiv muss der Working Tree clean sein." >&2
    echo "Nur für ein lokales, nicht releasefähiges Prüfarbeitsmittel ist ALLOW_DIRTY_ARCHIVE_FOR_LOCAL_VERIFICATION=1 zulässig." >&2
    exit 1
  fi
  working_tree_state="dirty-local-verification"
  source_state_sha256="$({
    git diff --binary HEAD -- .
    while IFS= read -r -d '' untracked_file; do
      printf 'untracked %s\n' "$untracked_file"
      shasum -a 256 "$untracked_file"
    done < <(git ls-files --others --exclude-standard -z)
  } | shasum -a 256 | awk '{print $1}')"
fi

team_id="${TEAM_ID:?TEAM_ID muss für ein Developer-ID-Archiv gesetzt sein.}"
sign_identity="${SIGN_IDENTITY:-Developer ID Application}"
archive_path="$repo_root/Release/RingtoneStudio.xcarchive"
mkdir -p "$repo_root/Release"
version="${MARKETING_VERSION_OVERRIDE:-$(awk '$1 == "MARKETING_VERSION:" { print $2; exit }' project.yml)}"
if [[ -z "$version" ]]; then
  echo "Release abgebrochen: MARKETING_VERSION konnte nicht ermittelt werden." >&2
  exit 1
fi

xcodebuild \
  -project RingtoneStudio.xcodeproj \
  -scheme RingtoneStudio-Release \
  -configuration Release \
  -archivePath "$archive_path" \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$sign_identity" \
  DEVELOPMENT_TEAM="$team_id" \
  archive

app_path="$archive_path/Products/Applications/Ringtone Studio.app"
binary_path="$app_path/Contents/MacOS/Ringtone Studio"
test_zip="$repo_root/Release/Ringtone-Studio-$version-DeveloperID-unnotarized.zip"
provenance_path="$repo_root/Release/Ringtone-Studio-$version-DeveloperID-unnotarized-provenance.txt"
codesign --verify --deep --strict --verbose=2 "$app_path"
entitlements_file="$(mktemp -t ringtonestudio-entitlements)"
launch_directory="$(mktemp -d -t ringtonestudio-archive-launch)"
network_log="$(mktemp -t ringtonestudio-network)"
launch_pid=""
cleanup() {
  if [[ -n "$launch_pid" ]] && kill -0 "$launch_pid" 2>/dev/null; then
    kill -TERM "$launch_pid" 2>/dev/null || true
    wait "$launch_pid" 2>/dev/null || true
  fi
  rm -f "$entitlements_file" "$network_log"
  rm -rf "$launch_directory"
}
trap cleanup EXIT
codesign -d --entitlements :- "$app_path" >"$entitlements_file" 2>/dev/null

expected_entitlements="$(printf '%s\n' \
  com.apple.security.app-sandbox \
  com.apple.security.device.audio-input \
  com.apple.security.files.bookmarks.app-scope \
  com.apple.security.files.user-selected.read-write | sort)"
actual_entitlements="$(plutil -p "$entitlements_file" \
  | sed -n 's/^[[:space:]]*"\([^"]*\)" =>.*/\1/p' \
  | sort)"
if [[ "$actual_entitlements" != "$expected_entitlements" ]]; then
  echo "Release abgebrochen: Entitlement-Allowlist stimmt nicht überein." >&2
  diff -u <(printf '%s\n' "$expected_entitlements") <(printf '%s\n' "$actual_entitlements") || true
  exit 1
fi
for entitlement in $expected_entitlements; do
  if [[ "$(/usr/libexec/PlistBuddy -c "Print :$entitlement" "$entitlements_file")" != "true" ]]; then
    echo "Release abgebrochen: $entitlement ist nicht aktiv." >&2
    exit 1
  fi
done

codesign_details="$(codesign -dvv "$app_path" 2>&1)"
if ! grep -q 'flags=.*runtime' <<<"$codesign_details"; then
  echo "Release abgebrochen: Hardened Runtime fehlt." >&2
  exit 1
fi
if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$app_path/Contents/Info.plist")" != "de.vossmedien.ringtonestudio" ]]; then
  echo "Release abgebrochen: Bundle-Identifier stimmt nicht." >&2
  exit 1
fi
architectures="$(lipo -archs "$binary_path")"
if [[ " $architectures " != *" arm64 "* || " $architectures " != *" x86_64 "* ]]; then
  echo "Release abgebrochen: Archiv ist nicht universal (gefunden: $architectures)." >&2
  exit 1
fi
if [[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$app_path/Contents/Info.plist")" != "14.0" ]]; then
  echo "Release abgebrochen: Mindestversion ist nicht macOS 14.0." >&2
  exit 1
fi

rm -f "$test_zip"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$test_zip"
ditto -x -k "$test_zip" "$launch_directory"
extracted_app="$launch_directory/Ringtone Studio.app"
codesign --verify --deep --strict --verbose=2 "$extracted_app"
"$extracted_app/Contents/MacOS/Ringtone Studio" \
  --release-smoke-test \
  -ApplePersistenceIgnoreState YES \
  >"$launch_directory/launch.log" 2>&1 &
launch_pid=$!
for _ in {1..30}; do
  if kill -0 "$launch_pid" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! kill -0 "$launch_pid" 2>/dev/null; then
  echo "Release abgebrochen: Das entpackte Archiv startet nicht." >&2
  cat "$launch_directory/launch.log" >&2
  exit 1
fi
sleep 1
if ! command -v lsof >/dev/null 2>&1; then
  echo "Release abgebrochen: lsof fehlt für den Laufzeit-Netzwerknachweis." >&2
  kill -TERM "$launch_pid" 2>/dev/null || true
  wait "$launch_pid" 2>/dev/null || true
  exit 1
fi
lsof -nP -a -p "$launch_pid" -i >"$network_log" 2>/dev/null || true
if [[ -s "$network_log" ]]; then
  echo "Release abgebrochen: Der gestartete App-Prozess hält Netzwerk-Sockets offen." >&2
  cat "$network_log" >&2
  kill -TERM "$launch_pid" 2>/dev/null || true
  wait "$launch_pid" 2>/dev/null || true
  exit 1
fi
kill -TERM "$launch_pid"
wait "$launch_pid" 2>/dev/null || true
launch_pid=""

artifact_sha256="$(shasum -a 256 "$test_zip" | awk '{print $1}')"
printf '%s\n' \
  "Ringtone Studio Developer-ID archive provenance" \
  "source_sha=$source_sha" \
  "working_tree=$working_tree_state" \
  "source_state_sha256=$source_state_sha256" \
  "artifact=$test_zip" \
  "artifact_sha256=$artifact_sha256" \
  "architectures=$architectures" \
  "minimum_macos=14.0" \
  "runtime_network_sockets=none" \
  >"$provenance_path"

echo "Archiv geprüft: $archive_path"
echo "Architekturen: $architectures"
echo "SHA-256: $artifact_sha256"
echo "Provenienz: $provenance_path"
echo "Nicht notarisiertes Installations-Testartefakt: $test_zip"
