#!/usr/bin/env bash
# Parameterized Odin FFI core builder for iOS, macOS, and Android (arm64-v8a).
# Usage: CORE_NAME=<name> [PROJECT_ROOT=<dir>] build_core.sh [test|ios-sim|ios-device|macos|android|all]
set -euo pipefail

PROJECT_ROOT="${PROJECT_ROOT:-$(pwd)}"
cd "${PROJECT_ROOT}"

CORE_NAME="${CORE_NAME:?CORE_NAME env var is required (e.g. tabs, itinerant, taketime)}"
TARGET="${1:-ios-sim}"
CHECKS=(-vet -strict-style)

build_ios_sim() {
  mkdir -p build/core/ios-sim
  odin build core \
    -out:"build/core/ios-sim/lib${CORE_NAME}_core.a" \
    -target:darwin_arm64 -subtarget:iphonesimulator \
    -build-mode:static -o:size "${CHECKS[@]}"
  echo "built build/core/ios-sim/lib${CORE_NAME}_core.a"
}

build_ios_device() {
  mkdir -p build/core/ios-device
  odin build core \
    -out:"build/core/ios-device/lib${CORE_NAME}_core.a" \
    -target:darwin_arm64 -subtarget:iphone \
    -build-mode:static -o:size "${CHECKS[@]}"
  echo "built build/core/ios-device/lib${CORE_NAME}_core.a"
}

build_macos() {
  mkdir -p build/core/macos
  odin build core \
    -out:"build/core/macos/lib${CORE_NAME}_core.a" \
    -build-mode:static -o:size "${CHECKS[@]}"
  echo "built build/core/macos/lib${CORE_NAME}_core.a"
}

build_android() {
  if [[ -z "${ODIN_ANDROID_NDK:-}" ]]; then
    local ndk_dir=""
    for candidate in "${ANDROID_NDK_LATEST_HOME:-}" "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}"; do
      if [[ -n "${candidate}" && -d "${candidate}" ]]; then
        ndk_dir="${candidate}"
        break
      fi
    done
    if [[ -z "${ndk_dir}" ]]; then
      for sdk_root in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
        if [[ -n "${sdk_root}" && -d "${sdk_root}/ndk" ]]; then
          ndk_dir="$(ls -d "${sdk_root}/ndk/"* 2>/dev/null | sort -V | tail -n 1 || true)"
          if [[ -n "${ndk_dir}" ]]; then
            break
          fi
        fi
      done
    fi
    if [[ -n "${ndk_dir}" ]]; then
      export ODIN_ANDROID_NDK="${ndk_dir}"
    else
      echo "Android NDK not found. Install NDK via Android Studio SDK Manager or set ODIN_ANDROID_NDK." >&2
      exit 1
    fi
  fi
  mkdir -p android/app/src/main/cpp/libs/arm64-v8a
  odin build core \
    -out:"android/app/src/main/cpp/libs/arm64-v8a/${CORE_NAME}_core.o" \
    -target:linux_arm64 -subtarget:android \
    -build-mode:object -reloc-mode:pic -o:size "${CHECKS[@]}"
  echo "built android/app/src/main/cpp/libs/arm64-v8a/${CORE_NAME}_core.o"
}

case "${TARGET}" in
  test)       odin test core "${CHECKS[@]}" -debug ;;
  ios-sim)    build_ios_sim ;;
  ios-device) build_ios_device ;;
  macos)      build_macos ;;
  android)    build_android ;;
  all)
    odin test core "${CHECKS[@]}" -debug
    build_ios_sim
    build_ios_device
    build_macos
    build_android
    ;;
  *)
    echo "usage: CORE_NAME=<name> $0 [test|ios-sim|ios-device|macos|android|all]" >&2
    exit 2
    ;;
esac
