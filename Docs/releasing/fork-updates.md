# Update signing and data identity in the fork

The ad hoc build disables Hardened Runtime library validation so its bundled native libraries can load without an Apple Team ID. This weakens protection against loading untrusted libraries. Sparkle's Ed25519 signature authenticates update archives; it does not replace macOS code signing or notarization.

The fork uses its own Sparkle feed and Ed25519 key. Its macOS feed is
`https://github.com/1tuz/LokalBot/releases/latest/download/appcast.xml`. The
public key is pinned in `project.yml`, `LokalBot/Info.plist`, and the shared
Linux and Windows updater configuration. The private key lives in the fork's
GitHub `SPARKLE_PRIVATE_KEY` secret and a secure backup. Never reuse an upstream
private key or publish a feed URL that points at another repository.

Release preflight checks that the project settings, built app metadata, and
Linux and Windows verifier use the same public key. Appcast generation checks
that the built app points at the repository being released. A key or feed
mismatch blocks publication.

## macOS signing limits

The macOS release workflow uses an ad hoc code signature with Hardened Runtime.
It uses no Developer ID certificate and performs no notarization. The signature
seals the app but does not identify a trusted publisher to macOS; Gatekeeper
may block a downloaded app. Sparkle's Ed25519 signature authenticates update
bytes only. It does not establish Gatekeeper trust, preserve an Apple Team ID,
or guarantee that TCC permissions survive replacement. Review the release
runbook's two-build update check before publishing a tag.

## What happens to an existing installation

Sparkle accepts an update only when its archive matches the app's embedded
public key. Rotating from the upstream key therefore stops updates from that
appcast. The direct installer checks bundle ID and whether the new signature
satisfies the installed app's designated signing requirement. Ad hoc signatures
do not provide a stable Apple Team ID to establish continuity. Validate
in-place replacement on the actual installed build; do not assume an upstream
app can migrate seamlessly. TCC grants such as Screen Recording or
Accessibility may need to be granted again.

The fork keeps bundle ID `me.dotenv.LokalBot`. Its work library is stored under
`~/Library/Application Support/me.dotenv.LokalBot`, so a fork install under the
same macOS user can read and may migrate or update the same meeting library,
settings, and local memory as the upstream app. The installer does not delete
that data, but the shared bundle identity is not data isolation. Back up the
library before switching versions. A separate library requires a distinct
bundle ID and a planned data migration; changing that identity casually makes
the existing library appear absent and can change macOS permission grants.

The Sparkle key protects update authenticity. It does not preserve Apple code
identity, TCC permissions, or application data. Keep these as separate release
checks.
