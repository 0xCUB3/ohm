#!/bin/bash
# Publishes the native core and runs the C and C++ ABI checks against it.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
build_root="$(mktemp -d "${TMPDIR:-/tmp}/ohm-native-abi.XXXXXX")"
trap 'rm -rf "$build_root"' EXIT

cd "$repo_root"
dotnet publish OhmKernel/src/OhmKernel.Native -c Release -r osx-arm64 -o "$build_root/core" --nologo
check() {
    local source="$1"
    shift
    "$@" -Wall -Wextra -Werror -I OhmContracts/include "$source" \
        "$build_root/core/OhmKernel.Native.dylib" -Wl,-rpath,"$build_root/core" -o "$build_root/check"
    "$build_root/check"
}
check OhmContracts/tests/native_abi.c clang -std=c11
check OhmContracts/tests/engine_abi.cc clang++ -std=c++20 -Wconversion
