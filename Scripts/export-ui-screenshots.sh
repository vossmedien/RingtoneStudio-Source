#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Verwendung: $0 /pfad/zu/RingtoneStudio-UI.xcresult" >&2
}

fail() {
  echo "Fehler: $*" >&2
  exit 1
}

if [[ $# -ne 1 ]]; then
  usage
  exit 64
fi

for required_tool in /usr/bin/xcrun /usr/bin/jq /usr/bin/od /usr/bin/tr /usr/bin/ditto /usr/bin/ruby; do
  [[ -x "$required_tool" ]] || fail "Erforderliches Werkzeug fehlt: $required_tool"
done

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
screenshots_parent="$repo_root/Documentation"
screenshots_directory="$screenshots_parent/Screenshots"
result_argument="$1"

[[ -d "$result_argument" ]] || fail "Das UI-Testergebnis existiert nicht oder ist kein xcresult-Verzeichnis: $result_argument"
result_parent="$(cd "$(dirname "$result_argument")" && pwd -P)"
result_path="$result_parent/$(basename "$result_argument")"
[[ "$result_path" == *.xcresult ]] || fail "Erwartet wird ein Pfad mit der Endung .xcresult: $result_path"

required_names=(
  "01-welcome-dark"
  "02-welcome-light"
  "03-editor-62s-standard"
  "04-editor-one-hour-selection"
  "05-minimum-760x540"
  "06-analysis-loading"
  "07-analysis-error"
  "08-recording"
  "09-export-success"
  "10-export-stale"
  "11-iphone-handoff"
  "12-recovery-prompt"
  "13-iphone-handoff-real-export"
  "14-editor-increased-contrast"
  "15-editor-reduced-transparency"
)

temporary_base="${TMPDIR:-/private/tmp}"
temporary_base="${temporary_base%/}"
temporary_root="$(mktemp -d "$temporary_base/ringtonestudio-ui-screenshots.XXXXXX")"
stage_directory=""

cleanup() {
  local status=$?
  trap - EXIT HUP INT TERM

  if [[ -n "$stage_directory" && -d "$stage_directory" ]]; then
    case "$stage_directory" in
      "$screenshots_parent"/.Screenshots.stage.*)
        /bin/rm -rf "$stage_directory" || true
        ;;
      *)
        echo "Warnung: Unerwartetes Staging-Verzeichnis wurde nicht entfernt: $stage_directory" >&2
        ;;
    esac
  fi

  case "$temporary_root" in
    "$temporary_base"/ringtonestudio-ui-screenshots.*)
      /bin/rm -rf "$temporary_root" || true
      ;;
    *)
      echo "Warnung: Unerwartetes temporäres Verzeichnis wurde nicht entfernt: $temporary_root" >&2
      ;;
  esac

  exit "$status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

attachments_directory="$temporary_root/attachments"
export_log="$temporary_root/xcresulttool-export.log"
if ! /usr/bin/xcrun xcresulttool export attachments \
  --path "$result_path" \
  --output-path "$attachments_directory" >"$export_log" 2>&1; then
  echo "xcresulttool-Ausgabe:" >&2
  /bin/cat "$export_log" >&2
  fail "Attachments konnten nicht aus $result_path exportiert werden."
fi

manifest="$attachments_directory/manifest.json"
[[ -f "$manifest" ]] || fail "xcresulttool hat keinen manifest.json erzeugt."
/usr/bin/jq -e 'type == "array"' "$manifest" >/dev/null \
  || fail "Der Attachment-Manifest ist kein gültiges JSON-Array: $manifest"

attachments_root="$(cd "$attachments_directory" && pwd -P)"
resolved_sources=()
validation_failed=0

for required_name in "${required_names[@]}"; do
  matches_json="$(
    /usr/bin/jq -c --arg required_name "$required_name" '
      [
        .[]? as $test
        | $test.attachments[]?
        | select(.suggestedHumanReadableName == $required_name)
        | {
            exportedFileName: .exportedFileName,
            testIdentifier: ($test.testIdentifier // "<unbekannter Test>")
          }
      ]
    ' "$manifest"
  )" || fail "Der Attachment-Manifest konnte nicht ausgewertet werden."

  match_count="$(/usr/bin/jq -r 'length' <<<"$matches_json")"
  if [[ "$match_count" -eq 0 ]]; then
    echo "Fehlt: Attachment mit exaktem Namen '$required_name'" >&2
    validation_failed=1
    resolved_sources+=("")
    continue
  fi
  if [[ "$match_count" -ne 1 ]]; then
    echo "Mehrdeutig: '$required_name' kommt $match_count-mal vor:" >&2
    /usr/bin/jq -r '.[] | "  - \(.testIdentifier): \(.exportedFileName // "<kein Dateiname>")"' \
      <<<"$matches_json" >&2
    validation_failed=1
    resolved_sources+=("")
    continue
  fi

  exported_file="$(/usr/bin/jq -er '.[0].exportedFileName | select(type == "string" and length > 0)' \
    <<<"$matches_json")" || {
      echo "Ungültig: '$required_name' besitzt keinen exportierten Dateinamen." >&2
      validation_failed=1
      resolved_sources+=("")
      continue
    }

  candidate="$attachments_directory/$exported_file"
  if [[ ! -f "$candidate" || -L "$candidate" ]]; then
    echo "Ungültig: Exportdatei für '$required_name' fehlt, ist kein reguläres File oder ist ein Symlink: $candidate" >&2
    validation_failed=1
    resolved_sources+=("")
    continue
  fi

  candidate_parent="$(cd "$(dirname "$candidate")" && pwd -P)" || {
    echo "Ungültig: Übergeordnetes Verzeichnis für '$required_name' kann nicht aufgelöst werden." >&2
    validation_failed=1
    resolved_sources+=("")
    continue
  }
  candidate_path="$candidate_parent/$(basename "$candidate")"
  case "$candidate_path" in
    "$attachments_root"/*) ;;
    *)
      echo "Ungültig: Exportdatei für '$required_name' liegt außerhalb des Attachment-Verzeichnisses." >&2
      validation_failed=1
      resolved_sources+=("")
      continue
      ;;
  esac

  png_signature="$(/usr/bin/od -An -tx1 -N8 "$candidate_path" | /usr/bin/tr -d '[:space:]')"
  if [[ "$png_signature" != "89504e470d0a1a0a" ]]; then
    echo "Ungültig: Attachment '$required_name' ist keine PNG-Datei (Signatur: ${png_signature:-leer})." >&2
    validation_failed=1
    resolved_sources+=("")
    continue
  fi

  resolved_sources+=("$candidate_path")
done

if [[ "$validation_failed" -ne 0 ]]; then
  fail "Screenshot-Satz unvollständig oder mehrdeutig; bestehende Screenshots bleiben unverändert."
fi

[[ "${#resolved_sources[@]}" -eq "${#required_names[@]}" ]] \
  || fail "Interner Validierungsfehler; bestehende Screenshots bleiben unverändert."

mkdir -p "$screenshots_parent"
if [[ -L "$screenshots_directory" ]]; then
  fail "Das Screenshot-Ziel darf kein Symlink sein: $screenshots_directory"
fi
if [[ -e "$screenshots_directory" && ! -d "$screenshots_directory" ]]; then
  fail "Das Screenshot-Ziel existiert, ist aber kein Verzeichnis: $screenshots_directory"
fi

stage_directory="$(mktemp -d "$screenshots_parent/.Screenshots.stage.XXXXXX")"
if [[ -d "$screenshots_directory" ]]; then
  /usr/bin/ditto "$screenshots_directory" "$stage_directory"
  while IFS= read -r -d '' old_png; do
    /bin/rm -f "$old_png"
  done < <(/usr/bin/find "$stage_directory" -maxdepth 1 -type f -iname '*.png' -print0)
fi

for index in "${!required_names[@]}"; do
  destination="$stage_directory/${required_names[$index]}.png"
  /bin/cp -p "${resolved_sources[$index]}" "$destination"
done

staged_png_count="$(
  /usr/bin/find "$stage_directory" -maxdepth 1 -type f -name '*.png' -print \
    | /usr/bin/wc -l \
    | /usr/bin/tr -d '[:space:]'
)"
[[ "$staged_png_count" -eq "${#required_names[@]}" ]] \
  || fail "Staging enthält $staged_png_count statt ${#required_names[@]} PNG-Dateien."

for required_name in "${required_names[@]}"; do
  staged_file="$stage_directory/$required_name.png"
  [[ -f "$staged_file" ]] || fail "Staging-Datei fehlt unerwartet: $staged_file"
  png_signature="$(/usr/bin/od -An -tx1 -N8 "$staged_file" | /usr/bin/tr -d '[:space:]')"
  [[ "$png_signature" == "89504e470d0a1a0a" ]] \
    || fail "Staging-Datei ist kein gültiges PNG: $staged_file"
done

if [[ -d "$screenshots_directory" ]]; then
  # APFS rename-swap publishes the complete directory in one namespace operation.
  # After success, stage_directory contains the previous screenshot set and is
  # removed by the EXIT trap.
  /usr/bin/ruby -rfiddle - "$stage_directory" "$screenshots_directory" <<'RUBY'
stage, destination = ARGV
renamex = Fiddle::Function.new(
  Fiddle::Handle::DEFAULT["renamex_np"],
  [Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT],
  Fiddle::TYPE_INT
)
result = renamex.call(stage, destination, 0x00000002) # RENAME_SWAP
if result != 0
  error_number = Fiddle.last_error
  warn "renamex_np(RENAME_SWAP) fehlgeschlagen: #{SystemCallError.new('renamex_np', error_number).message}"
  exit 1
end
RUBY
else
  # The first publication is an atomic rename because both paths share a parent.
  /bin/mv "$stage_directory" "$screenshots_directory"
  stage_directory=""
fi

echo "${#required_names[@]} UI-Screenshots wurden atomar aus $result_path aktualisiert:"
for required_name in "${required_names[@]}"; do
  echo "  Documentation/Screenshots/$required_name.png"
done
