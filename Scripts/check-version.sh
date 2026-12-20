#!/bin/zsh
set -euo pipefail

script_root="${0:A:h:h}"
repository_root="${OHM_VERSION_REPOSITORY_ROOT:-$script_root}"
mode="${1:-}"

# Checks the version metadata: Config/Version.xcconfig holds only the release
# line's anchor version, which builds start from, and the Info.plists take it
# from the build settings. Published builds pass the version
# Scripts/ohm_version.py computes from git. --static skips resolving the
# Xcode project's build settings.
if [[ -n "$mode" && "$mode" != "--static" ]]; then
  print -u2 "Usage: Scripts/check-version.sh [--static]"
  exit 64
fi

fail() {
  print -u2 "error: $1"
  exit 1
}

is_strict_semver() {
  print -r -- "$1" | grep -Eq \
    '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
}

version_file="$repository_root/Config/Version.xcconfig"
project_file="$repository_root/project.yml"
project_bundle="$repository_root/Ohm.xcodeproj"
mac_plist="$repository_root/OhmMac/Configuration/Ohm-Info.plist"
mobile_plist="$repository_root/OhmMobile/Configuration/OhmMobile-Info.plist"
release_note_catalog_check="$script_root/Scripts/release_note_catalog.py"

[[ -f "$version_file" ]] || fail "Config/Version.xcconfig is missing."
[[ -f "$project_file" ]] || fail "project.yml is missing."
[[ -f "$release_note_catalog_check" ]] \
  || fail "Scripts/release_note_catalog.py is missing."

setting_count="$({ grep -Evc '^[[:space:]]*(//.*|#.*)?$' "$version_file" || true; } | tr -d '[:space:]')"
[[ "$setting_count" == "1" ]] \
  || fail "Config/Version.xcconfig must contain only MARKETING_VERSION."

marketing_setting_count="$({ grep -Ec '^[[:space:]]*MARKETING_VERSION[[:space:]]*=' "$version_file" || true; } | tr -d '[:space:]')"
[[ "$marketing_setting_count" == "1" ]] \
  || fail "Config/Version.xcconfig must define MARKETING_VERSION exactly once."

if grep -Eq '^[[:space:]]*CURRENT_PROJECT_VERSION[[:space:]]*=' "$version_file"; then
  fail "Xcode Cloud owns distributed build numbers; keep CURRENT_PROJECT_VERSION out of Config/Version.xcconfig."
fi

marketing_version="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION[[:space:]]*=[[:space:]]*([^[:space:]]+)[[:space:]]*$/\1/p' "$version_file")"
is_strict_semver "$marketing_version" \
  || fail "MARKETING_VERSION must use strict X.Y.Z SemVer without leading zeroes or suffixes."

python3 "$release_note_catalog_check" --repository-root "$repository_root"

for plist in "$mac_plist" "$mobile_plist"; do
  [[ -f "$plist" ]] || fail "${plist#$repository_root/} is missing."

  short_version="$(plutil -extract CFBundleShortVersionString raw -o - "$plist")"
  build_version="$(plutil -extract CFBundleVersion raw -o - "$plist")"
  [[ "$short_version" == '$(MARKETING_VERSION)' ]] \
    || fail "${plist#$repository_root/} must substitute \$(MARKETING_VERSION)."
  [[ "$build_version" == '$(CURRENT_PROJECT_VERSION)' ]] \
    || fail "${plist#$repository_root/} must substitute \$(CURRENT_PROJECT_VERSION)."
done

for configuration in Debug Release; do
  configured_path="$(awk -v configuration="$configuration" '
    $0 == "configFiles:" { in_config_files = 1; next }
    in_config_files && $0 !~ /^  / { in_config_files = 0 }
    in_config_files {
      key = $1
      sub(/:$/, "", key)
      if (key == configuration) {
        print $2
        exit
      }
    }
  ' "$project_file")"

  [[ "$configured_path" == "Config/Version.xcconfig" ]] \
    || fail "$configuration must inherit Config/Version.xcconfig in project.yml."
done

grep -Eq '^[[:space:]]+CURRENT_PROJECT_VERSION:[[:space:]]+"1"[[:space:]]*$' "$project_file" \
  || fail "project.yml must keep CURRENT_PROJECT_VERSION at the local fallback value 1."

if [[ -z "$mode" ]]; then
  [[ -d "$project_bundle" ]] || fail "Ohm.xcodeproj is missing; run XcodeGen first."

  settings_dir="$(mktemp -d "${TMPDIR:-/tmp}/ohm-version-settings.XXXXXX")"
  settings_pids=()
  cleanup_settings() {
    local pid
    if (( ${#settings_pids[@]} > 0 )); then
      for pid in "${settings_pids[@]}"; do
        [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
      done
    fi
    rm -rf "$settings_dir"
  }
  trap cleanup_settings EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  configurations=(Debug Release)
  targets=(Ohm OhmMobile)
  for configuration in "${configurations[@]}"; do
    xcodebuild \
      -project "$project_bundle" \
      -target Ohm \
      -target OhmMobile \
      -configuration "$configuration" \
      -showBuildSettings \
      >"$settings_dir/$configuration.out" 2>&1 &
    settings_pids+=($!)
  done

  failed_configurations=()
  for i in {1..${#configurations[@]}}; do
    configuration="${configurations[$i]}"
    if ! wait "${settings_pids[$i]}"; then
      failed_configurations+=("$configuration")
    fi
    settings_pids[$i]=""
  done
  settings_pids=()

  if (( ${#failed_configurations[@]} > 0 )); then
    for configuration in "${failed_configurations[@]}"; do
      cat "$settings_dir/$configuration.out" >&2
    done
    fail "Unable to resolve ${(j:, :)failed_configurations} build settings."
  fi

  resolved_setting() {
    awk -F ' = ' -v target="$2" -v key="$3" '
      /^Build settings for .* and target / {
        header = $0
        sub(/^Build settings for .* and target /, "", header)
        sub(/:$/, "", header)
        in_target = (header == target)
        next
      }
      in_target && NF >= 2 {
        name = $1
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
        if (name == key) {
          print substr($0, index($0, " = ") + 3)
          exit
        }
      }
    ' "$1"
  }

  for configuration in "${configurations[@]}"; do
    settings_file="$settings_dir/$configuration.out"
    for target in "${targets[@]}"; do
      resolved_marketing_version="$(resolved_setting "$settings_file" "$target" MARKETING_VERSION)"
      resolved_build_version="$(resolved_setting "$settings_file" "$target" CURRENT_PROJECT_VERSION)"

      [[ "$resolved_marketing_version" == "$marketing_version" ]] \
        || fail "$target $configuration resolves MARKETING_VERSION as '${resolved_marketing_version:-unset}', expected $marketing_version."
      [[ "$resolved_build_version" == "1" ]] \
        || fail "$target $configuration resolves CURRENT_PROJECT_VERSION as '${resolved_build_version:-unset}', expected local fallback 1."
    done
  done
fi

if [[ "$mode" == "--static" ]]; then
  print "Validated Ohm's anchor version $marketing_version and its metadata (static)."
else
  print "Validated Ohm's anchor version $marketing_version and its metadata."
fi
