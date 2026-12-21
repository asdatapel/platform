# platform

Shared, domain-agnostic CI workflows, build/release scripts, and mobile client kits for Odin + SwiftUI + Jetpack Compose apps and services.

MIT-licensed with zero hardcoded domains, bundle IDs, team IDs, or secrets so any consuming app can be spun off independently with zero lock-in.

## Reusable Workflows (`.github/workflows/`)

- `reusable-odin-app.yml` — Odin `core/` tests + Android AAB (Google Play) + iOS archive (TestFlight)
- `reusable-swift-ios.yml` — SwiftPM tests + iOS simulator check / archive (TestFlight)
- `reusable-odin-cli.yml` — Odin CLI build & test (`make test` / `make build`)
- `reusable-python-tool.yml` — Python syntax & unit test checks
- `reusable-server.yml` — arm64 Odin server build, test, package & Tailscale SSH deploy

## Canonical Scripts (`scripts/`)

- `scripts/install_odin.sh` — Installs pinned Odin `dev-2026-12` with verified SHA-256 checksums (`linux-amd64`, `linux-arm64`, `macos-arm64`)
- `scripts/build_core.sh` — Parameterized Odin FFI core builder (`ios-sim`, `ios-device`, `macos`, `android`, `test`, `all`)
- `scripts/upload_play_store.py` — Zero-dependency Google Play Android Publisher v3 uploader
- `scripts/sync_github_secrets.sh` — Local `gh secret set` helper for syncing canonical Apple/Play secrets across repos
- `scripts/ios/ExportOptions.plist.tmpl` — Parameterized App Store Connect export plist template
- `scripts/ios/prune_api_dev_certs.py` — Prunes stale App Store Connect API-created Development certificates before/after CI archives to prevent hitting Apple's certificate cap

## Shared Mobile Client Kits

- **iOS (`swift/` — `AsdaCoreKit` SwiftPM package):** `KeychainStore`, `AsdaAPIClient`, `AsdaAuthClient` (Email OTP, Google, Sign in with Apple, PATs, account deletion), `AsdaPushClient`, and `OdinFFI`.
- **Android (`android/asda-core/` — `com.asdatapel.core` Gradle library):** `SecureTokenStore`, `AsdaHttpClient`, `AsdaAuthClient`, `AsdaPushClient`, and `OdinJniBridge`.

## Security & MCP Architecture

See `asdatapel/server/docs/mcp_and_security.md` for the standardized per-app DB isolation model, OAuth 2.1 + PKCE / PAT Internet MCP architecture, and scoped `op_*` operator token setup.
