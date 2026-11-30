# macOS release installer

The fork's command line installer reads a release from GitHub, downloads the
release's Apple Silicon DMG, checks its GitHub SHA-256 asset digest, and
validates the signed app with codesign and Gatekeeper before installation. It
does not request administrator access, clear quarantine, disable Gatekeeper, or
remove the installed app before it has staged the replacement.

Install the latest stable release:

```sh
curl -fsSL https://raw.githubusercontent.com/1tuz/LokalBot/master/Scripts/install.sh | bash
```

Install a specific release tag:

```sh
curl -fsSL https://raw.githubusercontent.com/1tuz/LokalBot/master/Scripts/install.sh | bash -s -- --tag vX.Y.Z
```

Use a different fork explicitly:

```sh
curl -fsSL https://raw.githubusercontent.com/1tuz/LokalBot/master/Scripts/install.sh | bash -s -- --repository OWNER/REPO
```

The installer supports Apple Silicon macOS and requires the system `curl`,
Ruby, and macOS signing and disk image tools. It selects only a stable release
with exactly one versioned `LokalBot-<version>-macos-arm64.dmg` asset and a
GitHub-provided SHA-256 digest. Drafts, prereleases, missing digests, ambiguous
assets, unsigned or unnotarized apps, and other repositories' assets are
rejected.

Before publishing a fork, its maintainer must replace the
`REPLACE_WITH_FORK_TEAM_ID` placeholder in `Scripts/install.sh` with that
fork's 10-character Developer ID Team ID. The installer deliberately fails
before contacting GitHub while the placeholder remains. This value is pinned
in the published script; an environment variable cannot override it. The
release app must also have bundle ID `me.dotenv.LokalBot`.

For an existing installation, the installer checks that the release Team ID
matches and the new signature satisfies the installed app's designated signing
requirement. An installation signed by upstream is compatible only when the
fork release has the same team and satisfies that requirement. If the fork uses
a different Developer ID, updating an existing upstream installation is
refused; macOS privacy permissions such as Accessibility and Screen Recording
may not survive a signing identity change. Users must keep the upstream app or
make a separate installation after resolving the duplicate app location.

An existing app in `/Applications` or `~/Applications` is updated at its
current location. If neither exists, the installer uses `/Applications` when
writable and otherwise `~/Applications`. If neither destination is writable,
it exits without requesting `sudo`. Quit LokalBot before updating. A failed
replacement restores the previous app.

These instructions describe the public installation path. Do not use
`Scripts/build/install-app.sh` for release installation; that script builds a
local checkout and is intended for development.
