#!/bin/zsh
set -euo pipefail

repository_root="${0:A:h:h}"
derived_data="${OHM_DERIVED_DATA_PATH:-}"
owns_derived_data=0
if [[ -z "$derived_data" ]]; then
  derived_data="$(mktemp -d /private/tmp/ohm-validation.XXXXXX)"
  owns_derived_data=1
else
  mkdir -p "$derived_data"
fi

log_dir="$(mktemp -d "${TMPDIR:-/tmp}/ohm-validation-logs.XXXXXX")"
track_labels=()
track_pids=()
track_logs=()

cleanup() {
  local pid
  if (( ${#track_pids[@]} > 0 )); then
    for pid in "${track_pids[@]}"; do
      [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
    done
  fi
  if [[ -n "${log_dir:-}" && -d "$log_dir" ]]; then
    rm -rf "$log_dir"
  fi
  if (( owns_derived_data )) && [[ -n "${derived_data:-}" && -d "$derived_data" ]]; then
    find "$derived_data" -depth -delete
  fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

start_track() {
  local label="$1"
  local log_name="$2"
  shift 2
  local log_file="$log_dir/$log_name.log"
  "$@" >"$log_file" 2>&1 &
  track_labels+=("$label")
  track_pids+=($!)
  track_logs+=("$log_file")
}

run_package_tests() {
  local overall_status=0
  local pkg_status=0

  print -- "--- Packages/OhmCore ---"
  pkg_status=0
  swift test --package-path Packages/OhmCore || pkg_status=$?
  if (( pkg_status != 0 && overall_status == 0 )); then
    overall_status="$pkg_status"
  fi

  print -- "--- Packages/OhmDeviceLink ---"
  pkg_status=0
  swift test --package-path Packages/OhmDeviceLink || pkg_status=$?
  if (( pkg_status != 0 && overall_status == 0 )); then
    overall_status="$pkg_status"
  fi

  print -- "--- Packages/OhmPageProbe ---"
  pkg_status=0
  swift test --package-path Packages/OhmPageProbe || pkg_status=$?
  if (( pkg_status != 0 && overall_status == 0 )); then
    overall_status="$pkg_status"
  fi

  print -- "--- Packages/OhmMemory ---"
  pkg_status=0
  swift test --package-path Packages/OhmMemory --skip MemoryV2RouterTests/routerLatency || pkg_status=$?
  if (( pkg_status != 0 && overall_status == 0 )); then
    overall_status="$pkg_status"
  fi

  print -- "--- Packages/OhmAgentRuntime ---"
  pkg_status=0
  swift test --package-path Packages/OhmAgentRuntime --no-parallel || pkg_status=$?
  if (( pkg_status != 0 && overall_status == 0 )); then
    overall_status="$pkg_status"
  fi

  return "$overall_status"
}

cd "$repository_root"
# The script tests need Python 3.11 or newer; Xcode's own python3 is older.
python=""
for candidate in python3.14 python3.13 python3.12 python3.11 python3; do
  if command -v "$candidate" >/dev/null \
    && "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
    python="$candidate"
    break
  fi
done
[[ -n "$python" ]] || { print -u2 "error: the script tests need Python 3.11 or newer on PATH."; exit 69; }

Scripts/bootstrap.sh

script_tests_log="$log_dir/script-tests.log"
script_tests_status=0
"$python" -m unittest discover -s Scripts/Tests >"$script_tests_log" 2>&1 || script_tests_status=$?
if (( script_tests_status == 0 )); then
  print "=== script tests (passed) ==="
  cat "$script_tests_log"
else
  print -u2 "=== script tests (failed, exit $script_tests_status) ==="
  cat "$script_tests_log" >&2
  exit "$script_tests_status"
fi

macos_derived_data="$derived_data/macos"
ios_derived_data="$derived_data/ios"
mkdir -p "$macos_derived_data" "$ios_derived_data"
ios_destination="${OHM_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17 Pro,OS=latest}"

start_track "macOS tests" macos-tests \
  xcodebuild \
    -project Ohm.xcodeproj \
    -scheme Ohm \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$macos_derived_data" \
    test

start_track "iOS tests" ios-tests \
  xcodebuild \
    -project Ohm.xcodeproj \
    -scheme OhmMobile \
    -destination "$ios_destination" \
    -derivedDataPath "$ios_derived_data" \
    -only-testing:OhmMobileTests \
    test

start_track "package tests" package-tests \
  run_package_tests

exit_code=0
for i in {1..${#track_pids[@]}}; do
  track_status=0
  wait "${track_pids[$i]}" || track_status=$?
  track_pids[$i]=""
  label="${track_labels[$i]}"
  log_file="${track_logs[$i]}"
  if (( track_status == 0 )); then
    print "=== $label (passed) ==="
    cat "$log_file"
  else
    print -u2 "=== $label (failed, exit $track_status) ==="
    cat "$log_file" >&2
    (( exit_code != 0 )) || exit_code="$track_status"
  fi
done
track_pids=()

exit "$exit_code"
