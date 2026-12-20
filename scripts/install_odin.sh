#!/usr/bin/env bash
# Installs the pinned Odin compiler release with SHA-256 verification.
# Supports linux-amd64, linux-arm64, and macos-arm64.
set -euo pipefail

ODIN_VERSION="${ODIN_VERSION:-dev-2026-12}"
INSTALL_DIR="${ODIN_INSTALL_DIR:-$HOME/odin}"

OS="$(uname -s)"
ARCH="$(uname -m)"

case "${OS}:${ARCH}" in
  Linux:x86_64)
    PLATFORM="linux-amd64"
    EXPECTED_SHA256="ba6a84b22abf05827792352b859a573ddca5c25c7fd1743ca9194609b11fec01"
    ;;
  Linux:aarch64|Linux:arm64)
    PLATFORM="linux-arm64"
    EXPECTED_SHA256="5355be842234b095c9ba3389f41f269aa8f207046b0027de263fec18f106d935"
    ;;
  Darwin:arm64)
    PLATFORM="macos-arm64"
    EXPECTED_SHA256="bb143e9cfcab34212fe431d40d8b728d75e6d1fd6491d7c0fa91cf97e07ec1fe"
    ;;
  *)
    echo "Unsupported host platform: ${OS}:${ARCH}" >&2
    exit 1
    ;;
esac

if [[ "${OS}" == "Linux" ]] && ! command -v clang >/dev/null 2>&1; then
  sudo apt-get update -qq
  sudo apt-get install -y -qq --no-install-recommends clang
fi

TMP_ARCHIVE="$(mktemp "${TMPDIR:-/tmp}/odin.XXXXXX.tar.gz")"
trap 'rm -f "${TMP_ARCHIVE}"' EXIT

URL="https://github.com/odin-lang/Odin/releases/download/${ODIN_VERSION}/odin-${PLATFORM}-${ODIN_VERSION}.tar.gz"
echo "==> Downloading Odin ${ODIN_VERSION} (${PLATFORM})..."
curl -fsSL -o "${TMP_ARCHIVE}" "${URL}"

if command -v sha256sum >/dev/null 2>&1; then
  echo "${EXPECTED_SHA256}  ${TMP_ARCHIVE}" | sha256sum -c -
else
  echo "${EXPECTED_SHA256}  ${TMP_ARCHIVE}" | shasum -a 256 -c -
fi

rm -rf "${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}"
tar -xzf "${TMP_ARCHIVE}" -C "${INSTALL_DIR}" --strip-components=1

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "${INSTALL_DIR}" >> "${GITHUB_PATH}"
fi
if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "ODIN_ROOT=${INSTALL_DIR}" >> "${GITHUB_ENV}"
fi
if [[ "${OS}" == "Darwin" && -d /opt/homebrew/bin && -w /opt/homebrew/bin ]]; then
  ln -sf "${INSTALL_DIR}/odin" /opt/homebrew/bin/odin
fi

"${INSTALL_DIR}/odin" version
