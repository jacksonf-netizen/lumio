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

## Where things stand (2026-12-13)

- 0.7.2 is the latest release (2026-12-13): `ScreenKeeper` keeps the screen on while the player or
  multiview plays (not for Live TV's silent preview). Check it with `pmset -g assertions`.
- 0.7.1 (2026-12-13): Refresh All shows each step and what changed
  (`RefreshSummary` in the core; `SyncEvent.finished` carries the report). Some of Jackson's channels
  are named after the current matchup, so refreshed names matter to Jackson.
- 0.7.0 (2026-12-13) brought a sidebar of buttons (`Root/Sidebar.swift`) with the
  search box and favorite channels in it, chosen by Jackson from three drawings; Recents is top left
  and the opening page; Lumio's blue whenever nothing is selected.
- 0.6.0 (2026-12-13) brought the "room light" look (the window takes its color from what's selected;
  rules in `Docs/Mac/development.md`, "The look"), Live TV groups in a menu above the channels, and
  property tests (`Docs/Shared/invariants.md`).
- Jackson discontinued the Android TV app on 2026-12-12 to focus on the Mac: `AndroidTV/`, the
  `IPTVBridge` JSON bridge, its CI and docs were removed (they're in git history up to commit
  d2336fa). Since 0.5.1 releases carry no APK, and `publish.sh` writes only `mac=` in the release
  marker; `UpdateChecker` ignores the `android=` entries of older releases. TVs that have it keep
  working but get no updates.
- GitHub's Mac builds with an older Xcode (26.6) than Jackson's (27): long expressions that compile
  here can fail there, so write them out in steps.
- `IPTV_DEV_DATABASE` / `-databaseName` libraries are deleted at every launch, so they can't show
  whether an upgrade keeps data. Compare the two versions' cores on one database file instead.
- The refresh speed-up: the search index is rebuilt once per bulk store, and `CatalogRelinker`
  cleans each name only when needed, once. Time such changes in a release build and include the
  whole store (55,000 channels with favorites: 40.7 s in 0.5.0, 0.44 s in 0.5.1).
- In the core with no Mac screen yet: guide links (`GuideLinkStore`, `programme.source = 1`) and
  `ShortGuideFiller`.
- A guide-only failure is a note, not "Problem": `RefreshProblems` splits `lastError`.
- The test harness has `--no-guide` (`xmltv.php` answers 404), `--scale` (a provider the size of
  Jackson's: 55k channels, 200k movies), and its `get_short_epg` returns programmes.
- "Lumio Android signing key" is still in Jackson's Keychain (and an offline backup); nothing uses
  it unless the TV app comes back.
