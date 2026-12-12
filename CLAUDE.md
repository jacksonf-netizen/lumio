# Lumio: notes for Claude

Lumio is an IPTV player for Xtream Codes providers: a macOS app (Swift/SwiftUI, mpv) built on a
Swift core (`Shared/LumioCore`) that holds everything apart from the interface and runs its tests
on its own. Jackson knows Python and is new to Swift: explain things plainly.

Start with `Docs/Mac/development.md` (building, testing, releasing).

## Rules

- Never commit real credentials. Test fixtures live in test folders; secrets for manual testing go
  in the git-ignored `LocalSecrets.json`. Run `python3 Tools/check_secrets.py` before pushing.
- Never use Jackson's real provider login. Test against `Tools/StreamHarness/harness.py`
  (credentials test/test).
- Logins are stored only in the macOS Keychain, never in plain files, settings or logs. Never log
  credentials (`CredentialRedactor`).
- Network calls only to the user's own providers, their logo/poster hosts, guide links the user
  adds (Jackson allowed these on 2026-11-13; optional, never preset), and GitHub (update checks).
  No analytics, telemetry or third-party services.
- Ask before adding any third-party dependency. Approved: GRDB, MPVKit (LGPL), swift-crypto (only
  linked on Linux, for the shared tests).
- Never change the Mac signing team (`RELEASE_TEAM_ID` WJ9633G98F in `Mac/project.yml`).
- Logic that isn't interface goes in the shared core, with tests.

## Git and pull requests

- Work on a branch per piece of work and open a PR to `main`. Commit and push freely.
- No force-push. PRs are squash-merged; to bring the squashed `main` into a follow-on branch, check
  that `main`'s tree equals the merged branch's head, then `git merge -s ours origin/main`.
- When a PR is stacked on another, retarget it to `main` before merging and deleting its base,
  or GitHub closes it.
- GitHub auto-merge is off for this repository; merge by hand once checks pass, when Jackson has
  asked for it.
- Releases (`Tools/Release/publish.sh`) need Jackson's go-ahead: they're public and every copy is
  offered the update. When a new release comes out, the previous GitHub release is deleted and its
  tag kept (`publish.sh` does this).

## What only works on Jackson's Mac

A cloud session can edit code, run the shared Swift tests on Linux, and push. These need Jackson's
Mac:

- Publishing a release: the update signing key ("Lumio update signing key") is only in his login
  Keychain.
- Building and running the Mac app (Xcode 27, MPVKit) and its smoke test.
- CI (GitHub Actions) builds and tests the app on every PR, so changes made elsewhere still get
  checked there.

## Where things stand (2026-12-12)

- 0.5.0 is the latest release. Jackson discontinued the Android TV app on 2026-12-12 to focus on
  the Mac: `AndroidTV/`, the `IPTVBridge` JSON bridge, its CI and docs were removed (they're in
  git history up to commit d2336fa). Releases no longer carry an APK, and `publish.sh` writes only
  `mac=` in the release marker; `UpdateChecker` ignores the `android=` entries of older releases.
  TVs that have it keep working but get no updates.
- Unreleased for the Mac (from the last Android work, in the shared core): faster refreshes of big
  providers (search index rebuilt once per bulk store, relinker names cleaned once), and core
  support for guide links (`GuideLinkStore`, `programme.source = 1`) and `ShortGuideFiller` with no
  Mac screen yet.
- A guide-only failure is a note, not "Problem": `RefreshProblems` splits `lastError`.
- The test harness has `--no-guide` (`xmltv.php` answers 404), `--scale` (a provider the size of
  Jackson's: 55k channels, 200k movies), and its `get_short_epg` returns programmes.
- "Lumio Android signing key" is still in Jackson's Keychain (and an offline backup); nothing uses
  it unless the TV app comes back.
