#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
notary_profile="${NOTARY_PROFILE:?NOTARY_PROFILE muss auf ein notarytool-Schlüsselbundprofil zeigen.}"
sign_identity="${SIGN_IDENTITY:-Developer ID Application}"
if ! xcrun notarytool history --keychain-profile "$notary_profile" >/dev/null 2>&1; then
  echo "Release abgebrochen: Das Notarisierungsprofil ist nicht verwendbar." >&2
  exit 1
fi
if [[ -n "$(git status --porcelain=v1)" ]]; then
  echo "Release abgebrochen: Ein notarisierbares Release darf nur aus einem cleanen Working Tree entstehen." >&2
  exit 1
fi
./Scripts/archive.sh

archive_path="$repo_root/Release/RingtoneStudio.xcarchive"
app_path="$archive_path/Products/Applications/Ringtone Studio.app"
submission_zip="$repo_root/Release/Ringtone-Studio-notary-upload.zip"
result_json="$repo_root/Release/Ringtone-Studio-notarization.json"
dmg_result_json="$repo_root/Release/Ringtone-Studio-dmg-notarization.json"
version="${MARKETING_VERSION_OVERRIDE:-$(awk '$1 == "MARKETING_VERSION:" { print $2; exit }' project.yml)}"
final_zip="$repo_root/Release/Ringtone-Studio-$version-macOS.zip"
final_dmg="$repo_root/Release/Ringtone-Studio-$version-macOS.dmg"
final_provenance="$repo_root/Release/Ringtone-Studio-$version-macOS-provenance.txt"
final_extract="$(mktemp -d -t ringtonestudio-final-release)"
final_dmg_staging="$(mktemp -d -t ringtonestudio-final-dmg)"
final_dmg_mountpoint="$(mktemp -d -t ringtonestudio-final-dmg-mount)"
mounted_dmg=0
network_log="$(mktemp -t ringtonestudio-final-network)"
launch_pid=""
cleanup() {
  if [[ "$mounted_dmg" == "1" ]]; then
    hdiutil detach "$final_dmg_mountpoint" >/dev/null 2>&1 || true
  fi
  if [[ -n "$launch_pid" ]] && kill -0 "$launch_pid" 2>/dev/null; then
    kill -TERM "$launch_pid" 2>/dev/null || true
    wait "$launch_pid" 2>/dev/null || true
  fi
  rm -f "$submission_zip" "$network_log"
  rm -rf "$final_extract" "$final_dmg_staging" "$final_dmg_mountpoint"
}
trap cleanup EXIT

ditto -c -k --sequesterRsrc --keepParent "$app_path" "$submission_zip"
xcrun notarytool submit "$submission_zip" \
  --keychain-profile "$notary_profile" \
  --wait --output-format json | tee "$result_json"

if ! grep -q '"status"[[:space:]]*:[[:space:]]*"Accepted"' "$result_json"; then
  echo "Notarisierung wurde nicht akzeptiert; kein fertiges Release erzeugt." >&2
  exit 1
fi

xcrun stapler staple "$app_path"
xcrun stapler validate "$app_path"
codesign --verify --deep --strict --verbose=2 "$app_path"
spctl --assess --type execute --verbose=4 "$app_path"
rm -f "$final_zip"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$final_zip"

# The app itself carries the stapled notarization ticket. The DMG is a
# read-only delivery container and is built only after the app passes the
# same detached checks as the ZIP.
rm -f "$final_dmg"
ditto "$app_path" "$final_dmg_staging/Ringtone Studio.app"
ditto "$repo_root/LICENSE" "$final_dmg_staging/LICENSE"
ln -s /Applications "$final_dmg_staging/Applications"
hdiutil create \
  -volname "Ringtone Studio" \
  -srcfolder "$final_dmg_staging" \
  -format UDZO \
  -ov "$final_dmg" >/dev/null
codesign --force --sign "$sign_identity" --timestamp "$final_dmg"
codesign --verify --verbose=2 "$final_dmg"
xcrun notarytool submit "$final_dmg" \
  --keychain-profile "$notary_profile" \
  --wait --output-format json | tee "$dmg_result_json"
if ! grep -q '"status"[[:space:]]*:[[:space:]]*"Accepted"' "$dmg_result_json"; then
  echo "Notarisierung des DMG wurde nicht akzeptiert; kein fertiges Release erzeugt." >&2
  exit 1
fi
xcrun stapler staple "$final_dmg"
xcrun stapler validate "$final_dmg"
spctl --assess --type open --context context:primary-signature --verbose=4 "$final_dmg"

ditto -x -k "$final_zip" "$final_extract"
final_app="$final_extract/Ringtone Studio.app"
final_binary="$final_app/Contents/MacOS/Ringtone Studio"
final_support="$final_extract/Application Support"
codesign --verify --deep --strict --verbose=2 "$final_app"
xcrun stapler validate "$final_app"
spctl --assess --type execute --verbose=4 "$final_app"

hdiutil attach -nobrowse -readonly -mountpoint "$final_dmg_mountpoint" "$final_dmg" >/dev/null
mounted_dmg=1
if [[ ! -d "$final_dmg_mountpoint/Ringtone Studio.app" || ! -f "$final_dmg_mountpoint/LICENSE" ]]; then
  echo "Release abgebrochen: Das finale DMG enthält die App nicht lesbar." >&2
  exit 1
fi
codesign --verify --deep --strict --verbose=2 "$final_dmg_mountpoint/Ringtone Studio.app"
xcrun stapler validate "$final_dmg_mountpoint/Ringtone Studio.app"
hdiutil detach "$final_dmg_mountpoint" >/dev/null
mounted_dmg=0

architectures="$(lipo -archs "$final_binary")"
if [[ " $architectures " != *" arm64 "* || " $architectures " != *" x86_64 "* ]]; then
  echo "Release abgebrochen: Das finale ZIP ist nicht universal (gefunden: $architectures)." >&2
  exit 1
fi
if [[ "$(plutil -extract CFBundleIdentifier raw -o - "$final_app/Contents/Info.plist")" != "de.vossmedien.ringtonestudio" ]]; then
  echo "Release abgebrochen: Bundle-Identifier im finalen ZIP stimmt nicht." >&2
  exit 1
fi
if [[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$final_app/Contents/Info.plist")" != "14.0" ]]; then
  echo "Release abgebrochen: Mindestversion im finalen ZIP ist nicht macOS 14.0." >&2
  exit 1
fi

"$final_binary" \
  --release-smoke-test \
  -ApplePersistenceIgnoreState YES \
  >"$final_extract/launch.log" 2>&1 &
launch_pid=$!
for _ in {1..150}; do
  if grep -q '^RINGTONE_STUDIO_READY$' "$final_extract/launch.log"; then break; fi
  if ! kill -0 "$launch_pid" 2>/dev/null; then break; fi
  sleep 0.1
done
if ! kill -0 "$launch_pid" 2>/dev/null; then
  echo "Release abgebrochen: Die App aus dem finalen ZIP startet nicht." >&2
  cat "$final_extract/launch.log" >&2
  exit 1
fi
if ! grep -q '^RINGTONE_STUDIO_READY$' "$final_extract/launch.log"; then
  echo "Release abgebrochen: Die App hat keine erfolgreiche Initialisierung gemeldet." >&2
  cat "$final_extract/launch.log" >&2
  exit 1
fi
lsof -nP -a -p "$launch_pid" -i >"$network_log" 2>/dev/null || true
if [[ -s "$network_log" ]]; then
  echo "Release abgebrochen: Die App aus dem finalen ZIP hält Netzwerk-Sockets offen." >&2
  cat "$network_log" >&2
  exit 1
fi
kill -TERM "$launch_pid"
wait "$launch_pid" 2>/dev/null || true
launch_pid=""

artifact_sha256="$(shasum -a 256 "$final_zip" | awk '{print $1}')"
dmg_sha256="$(shasum -a 256 "$final_dmg" | awk '{print $1}')"
notarization_sha256="$(shasum -a 256 "$result_json" | awk '{print $1}')"
dmg_notarization_sha256="$(shasum -a 256 "$dmg_result_json" | awk '{print $1}')"
source_sha="$(git rev-parse HEAD)"
printf '%s\n' \
  "Ringtone Studio notarized release provenance" \
  "source_sha=$source_sha" \
  "working_tree=clean" \
  "artifact=$final_zip" \
  "artifact_sha256=$artifact_sha256" \
  "dmg=$final_dmg" \
  "dmg_sha256=$dmg_sha256" \
  "notarization_result=$result_json" \
  "notarization_result_sha256=$notarization_sha256" \
  "dmg_notarization_result=$dmg_result_json" \
  "dmg_notarization_result_sha256=$dmg_notarization_sha256" \
  "architectures=$architectures" \
  "minimum_macos=14.0" \
  "stapler=valid" \
  "gatekeeper=accepted" \
  "runtime_network_sockets=none" \
  >"$final_provenance"

echo "Notarisiertes Release: $final_zip"
echo "SHA-256: $artifact_sha256"
echo "Notarisiertes DMG: $final_dmg"
echo "DMG SHA-256: $dmg_sha256"
echo "Provenienz: $final_provenance"
