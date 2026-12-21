# AGENTS.md — `asdatapel/platform`

Public MIT shared platform repository for reusable GitHub Actions workflows, pinned build/release scripts, and cross-app mobile client kits (`AsdaCoreKit` for SwiftPM and `asda-core-android` for Gradle).

## Rules & Invariants
1. **Public MIT hygiene:** Never commit secrets, personal domains, Apple Team IDs, bundle IDs, or private server URLs. Everything app-specific must be passed via inputs/config.
2. **Version pinning:** All project repos reference `@v1` (reusable workflows) and `from: "1.1.0"` (`AsdaCoreKit`). Keep backward compatibility on `v1` and move the `v1` tag alongside semver tags (`v1.x.y`).
3. **Odin baseline:** Single pinned Odin release (`dev-2026-12`) + SHA-256 checksums live in `scripts/install_odin.sh`.
4. **iOS CI cert hygiene:** `scripts/ios/prune_api_dev_certs.py` revokes orphaned `DEVELOPMENT` `"Created via API"` certs before/after archive so ephemeral runners never hit Apple's certificate cap. Never touch personal or distribution certs.
5. **SHA-256 Git compatibility:** Any step cloning `asdatapel/platform` inside caller workflows must run `env -u GIT_DEFAULT_HASH git clone ...` so Git SHA-256 repos (`put-aside-some-time`) work cleanly.

## Verification
- `swift test` (macOS 26) validates `AsdaCoreKit` (`swift/Sources/AsdaCoreKit`).
- `cd android && ./gradlew :asda-core:testDebugUnitTest` validates `asda-core-android`.
- Both run automatically via `.github/workflows/ci.yml`.
