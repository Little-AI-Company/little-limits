# 0002. Separate bundle identifier and Keychain service for development builds

- Status: accepted
- Date: 2026-12-27
- Code: `Sources/UsageCore/ClaudeOAuthClient.swift`, `scripts/package_app.sh`

## Context

On 2026-11-13 the installed release build could not open Claude sign-ins saved by a local development build because both builds shared the same bundle identifier (`com.parkerrex.ai-usage-stats`) and Keychain service (`AI Usage Stats Claude OAuth`), while carrying different code-signing identities. LaunchServices could also start a stale local development copy when opening Little Limits by name.

## Decision

Keep local development builds isolated from installed public releases with a `.dev` suffix on both the bundle identifier and the Claude Keychain service.

- `scripts/package_app.sh` writes `com.parkerrex.ai-usage-stats.dev` into `Contents/Info.plist` whenever `DISTRIBUTION` is not `1`. Public release builds (`DISTRIBUTION=1`, used by `scripts/release.sh`) keep `com.parkerrex.ai-usage-stats`.
- `ClaudeKeychainStore` selects `AI Usage Stats Claude OAuth.dev` for Debug builds, unbundled executables, and any bundle whose identifier ends with `.dev`. Installed release builds keep `AI Usage Stats Claude OAuth`.

## Consequences

- Installed release builds and local development builds never silently overwrite or lock each other's Claude OAuth credentials in Keychain.
- Preferences, WebKit data stores, login item registration, and LaunchServices records stay separate between release and development builds.
- Existing installed releases continue using `com.parkerrex.ai-usage-stats` and `AI Usage Stats Claude OAuth` with no migration or extra prompt.
