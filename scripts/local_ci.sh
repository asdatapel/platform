#!/usr/bin/env bash
# Local zero-GitHub-Actions CI & Android release runner for the `asdatapel` ecosystem.
# Runs natively on the OCI ARM64 VM (Odin, server, Python, JDK 17, Android SDK 36, ARM64 NDK r31+).
#
# Usage:
#   local_ci.sh test [server|alpaca-trader|ynab|tabs|itinerant|put-aside-some-time|all]
#   local_ci.sh android <tabs|itinerant|put-aside-some-time> [--release] [--upload] [--track=internal] [--notes="..."]
#
# Local Android signing & Firebase secrets layout (chmod 700 ~/.android, NEVER committed):
#   ~/.android/play-publisher.json               (Google Play service account JSON)
#   ~/.android/<app>/keystore.properties         (storeFile, storePassword, keyAlias, keyPassword)
#   ~/.android/<app>/google-services.json        (required for tabs & put-aside-some-time)
#   ~/.android/<app>/maps_api_key                (single line Google Maps key, for itinerant)
set -euo pipefail

DEV_ROOT="${ASDA_DEV_ROOT:-/home/ubuntu/dev}"
PLATFORM_DIR="${ASDA_PLATFORM_DIR:-${DEV_ROOT}/platform}"
ANDROID_HOME="${ANDROID_HOME:-/home/ubuntu/android-sdk}"
export ANDROID_HOME
export ANDROID_SDK_ROOT="${ANDROID_HOME}"
export ASDA_PLATFORM_DIR="${PLATFORM_DIR}"

if [[ -x /home/linuxbrew/.linuxbrew/bin/brew ]]; then
  eval "$(/home/linuxbrew/.linuxbrew/bin/brew shellenv)"
fi

detect_ndk() {
  local ndk_dir=""
  if [[ -n "${ANDROID_NDK_HOME:-}" && -d "${ANDROID_NDK_HOME}" ]]; then
    ndk_dir="${ANDROID_NDK_HOME}"
  elif [[ -d "${ANDROID_HOME}/ndk" ]]; then
    ndk_dir="$(ls -d "${ANDROID_HOME}/ndk/"* 2>/dev/null | sort -V | tail -n 1 || true)"
  fi
  if [[ -z "${ndk_dir}" || ! -d "${ndk_dir}" ]]; then
    echo "error: Android NDK not found under ${ANDROID_HOME}/ndk" >&2
    exit 1
  fi
  echo "${ndk_dir}"
}

run_test_target() {
  local target="$1"
  case "${target}" in
    server)
      echo "==> Testing asdatapel/server..."
      (cd "${DEV_ROOT}/server" && ./build.sh test && ./build.sh debug)
      ;;
    alpaca-trader)
      echo "==> Testing alpaca-trader..."
      (cd "${DEV_ROOT}/alpaca-trader" && make test && make build)
      ;;
    ynab)
      echo "==> Checking ynab Python syntax..."
      python3 -m py_compile "${DEV_ROOT}/ynab/ynab_daily.py"
      ;;
    tabs)
      echo "==> Testing tabs Odin core..."
      CORE_NAME=tabs PROJECT_ROOT="${DEV_ROOT}/tabs" bash "${PLATFORM_DIR}/scripts/build_core.sh" test
      ;;
    itinerant)
      echo "==> Testing itinerant Odin core..."
      CORE_NAME=itinerant PROJECT_ROOT="${DEV_ROOT}/itinerant" bash "${PLATFORM_DIR}/scripts/build_core.sh" test
      ;;
    put-aside-some-time)
      echo "==> Testing put-aside-some-time (taketime) Odin core..."
      CORE_NAME=taketime PROJECT_ROOT="${DEV_ROOT}/put-aside-some-time" bash "${PLATFORM_DIR}/scripts/build_core.sh" test
      ;;
    all)
      for t in server alpaca-trader ynab tabs itinerant put-aside-some-time; do
        run_test_target "$t"
      done
      ;;
    *)
      echo "Unknown test target: ${target}" >&2
      exit 2
      ;;
  esac
}

run_android_build() {
  local app="$1"
  shift

  local core_name="" play_pkg="" default_track="internal" needs_gs="false"
  case "${app}" in
    tabs)
      core_name="tabs"
      play_pkg="com.asdatapel.tabs"
      default_track="internal"
      needs_gs="true"
      ;;
    itinerant)
      core_name="itinerant"
      play_pkg="com.asdatapel.itinerant"
      default_track="internal"
      needs_gs="false"
      ;;
    put-aside-some-time)
      core_name="taketime"
      play_pkg="com.asdatapel.taketime"
      default_track="alpha"
      needs_gs="true"
      ;;
    *)
      echo "Unknown Android app: ${app} (expected tabs, itinerant, or put-aside-some-time)" >&2
      exit 2
      ;;
  esac

  local mode="debug" do_upload="false" track="${default_track}" notes=""
  for arg in "$@"; do
    case "${arg}" in
      --release)  mode="release" ;;
      --upload)   mode="release"; do_upload="true" ;;
      --track=*)  track="${arg#--track=}" ;;
      --notes=*)  notes="${arg#--notes=}" ;;
      *)          echo "Unknown flag: ${arg}" >&2; exit 2 ;;
    esac
  done

  local repo_dir="${DEV_ROOT}/${app}"
  local secrets_dir="${HOME}/.android/${app}"
  local ndk_dir
  ndk_dir="$(detect_ndk)"
  local ndk_ver
  ndk_ver="$(basename "${ndk_dir}")"
  export ANDROID_NDK_HOME="${ndk_dir}"
  export ODIN_ANDROID_NDK="${ndk_dir}"
  export ANDROID_NDK_VERSION="${ndk_ver}"

  local copied_gs="false" copied_ks="false" copied_local="false"
  cleanup_android_secrets() {
    [[ "${copied_gs}" == "true" ]] && rm -f "${repo_dir}/android/app/google-services.json"
    [[ "${copied_ks}" == "true" ]] && rm -f "${repo_dir}/android/keystore.properties"
    [[ "${copied_local}" == "true" ]] && rm -f "${repo_dir}/android/local.properties"
  }
  trap cleanup_android_secrets EXIT

  if [[ "${needs_gs}" == "true" && ! -f "${repo_dir}/android/app/google-services.json" ]]; then
    if [[ -f "${secrets_dir}/google-services.json" ]]; then
      cp "${secrets_dir}/google-services.json" "${repo_dir}/android/app/google-services.json"
      copied_gs="true"
    else
      echo "error: missing ${secrets_dir}/google-services.json (required for ${app})" >&2
      exit 1
    fi
  fi

  if [[ "${mode}" == "release" && ! -f "${repo_dir}/android/keystore.properties" ]]; then
    if [[ -f "${secrets_dir}/keystore.properties" ]]; then
      cp "${secrets_dir}/keystore.properties" "${repo_dir}/android/keystore.properties"
      copied_ks="true"
    else
      echo "error: missing ${secrets_dir}/keystore.properties (required for --release)" >&2
      exit 1
    fi
  fi

  if [[ -z "${MAPS_API_KEY:-}" && -f "${secrets_dir}/maps_api_key" ]]; then
    export MAPS_API_KEY="$(tr -d '[:space:]' < "${secrets_dir}/maps_api_key")"
  fi

  echo "==> [1/3] Odin core tests & arm64-v8a object build for ${app} (${core_name})..."
  CORE_NAME="${core_name}" PROJECT_ROOT="${repo_dir}" bash "${PLATFORM_DIR}/scripts/build_core.sh" test
  CORE_NAME="${core_name}" PROJECT_ROOT="${repo_dir}" bash "${PLATFORM_DIR}/scripts/build_core.sh" android

  if [[ ! -f "${repo_dir}/android/local.properties" ]]; then
    printf 'sdk.dir=%s\ncmake.dir=/usr\n' "${ANDROID_HOME}" > "${repo_dir}/android/local.properties"
    copied_local="true"
  fi

  echo "==> [2/3] Gradle ${mode} build for ${app} (NDK ${ndk_ver})..."
  cd "${repo_dir}"
  chmod +x android/gradlew
  local init_script="${PLATFORM_DIR}/scripts/arm64-ndk.init.gradle"

  if [[ "${mode}" == "release" ]]; then
    ./android/gradlew -p android -I "${init_script}" bundleRelease --no-daemon
    local aab="android/app/build/outputs/bundle/release/app-release.aab"
    ls -lh "${aab}"

    if [[ "${do_upload}" == "true" ]]; then
      echo "==> [3/3] Uploading ${aab} to Google Play (${play_pkg}, track=${track})..."
      if [[ -z "${notes}" ]]; then
        notes="$(git log -1 --pretty=%s)"
      fi
      PLAY_PACKAGE_NAME="${play_pkg}" \
        PLAY_SERVICE_ACCOUNT="${PLAY_SERVICE_ACCOUNT:-${HOME}/.android/play-publisher.json}" \
        python3 "${PLATFORM_DIR}/scripts/upload_play_store.py" "${aab}" "${track}" "${notes}"
    fi
  else
    ./android/gradlew -p android -I "${init_script}" assembleDebug --no-daemon
    ls -lh android/app/build/outputs/apk/debug/app-debug.apk
  fi
}

if [[ $# -lt 1 ]]; then
  sed -n '2,15p' "$0" >&2
  exit 2
fi

CMD="$1"
shift
case "${CMD}" in
  test)
    run_test_target "${1:-all}"
    ;;
  android)
    if [[ $# -lt 1 ]]; then
      echo "Usage: $0 android <tabs|itinerant|put-aside-some-time> [--release] [--upload] [--track=...] [--notes=...]" >&2
      exit 2
    fi
    run_android_build "$@"
    ;;
  *)
    echo "Unknown command: ${CMD} (expected 'test' or 'android')" >&2
    exit 2
    ;;
esac
