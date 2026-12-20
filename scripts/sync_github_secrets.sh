#!/usr/bin/env bash
# Syncs canonical shared Apple & Google Play secrets to one or more GitHub repos via `gh`.
#
# Reads from local environment variables (only sets variables that are non-empty):
#   ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH (path to AuthKey_*.p8)
#   APPLE_DIST_CERT_P12_PATH, APPLE_DIST_CERT_PASSWORD
#   PLAY_SERVICE_ACCOUNT_PATH (path to play-publisher.json)
#
# Usage:
#   ASC_KEY_ID=... ASC_ISSUER_ID=... ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXX.p8 \
#     PLAY_SERVICE_ACCOUNT_PATH=~/.android/play-publisher.json \
#     ./scripts/sync_github_secrets.sh asdatapel/itinerant asdatapel/companion
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <owner/repo> [owner/repo ...]" >&2
  exit 2
fi

b64_file() {
  python3 -c 'import base64, sys; sys.stdout.write(base64.b64encode(open(sys.argv[1], "rb").read()).decode("ascii"))' "$1"
}

for repo in "$@"; do
  echo "==> Syncing shared secrets to ${repo}"
  [[ -n "${ASC_KEY_ID:-}" ]] && gh secret set APP_STORE_CONNECT_API_KEY_ID -R "${repo}" --body "${ASC_KEY_ID}"
  [[ -n "${ASC_ISSUER_ID:-}" ]] && gh secret set APP_STORE_CONNECT_ISSUER_ID -R "${repo}" --body "${ASC_ISSUER_ID}"
  [[ -n "${ASC_KEY_PATH:-}" ]] && gh secret set APP_STORE_CONNECT_API_KEY_B64 -R "${repo}" --body "$(b64_file "${ASC_KEY_PATH}")"
  [[ -n "${APPLE_DIST_CERT_P12_PATH:-}" ]] && gh secret set APPLE_DIST_CERT_P12_B64 -R "${repo}" --body "$(b64_file "${APPLE_DIST_CERT_P12_PATH}")"
  [[ -n "${APPLE_DIST_CERT_PASSWORD:-}" ]] && gh secret set APPLE_DIST_CERT_PASSWORD -R "${repo}" --body "${APPLE_DIST_CERT_PASSWORD}"
  [[ -n "${PLAY_SERVICE_ACCOUNT_PATH:-}" ]] && gh secret set PLAY_SERVICE_ACCOUNT_JSON_B64 -R "${repo}" --body "$(b64_file "${PLAY_SERVICE_ACCOUNT_PATH}")"
done
echo "==> Done."
