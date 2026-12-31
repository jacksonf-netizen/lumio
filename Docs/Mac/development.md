# Developing Lumio

How to build, test, debug and release Lumio. Start with the project guide, [AGENTS.md](../../AGENTS.md). For
what the app does, see the [README](../../README.md).
Design details: [core-api.md](../Shared/core-api.md), [schema.md](../Shared/schema.md) and
[reconnect-state-machine.md](../Shared/reconnect-state-machine.md).

## Requirements

- Mac with Apple silicon, macOS 14 or later
- Xcode 27.1 (Swift 6.4). Xcode 26.6 also builds it; that's what GitHub's CI uses.
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`
- For releases: the [GitHub CLI](https://cli.github.com) (`brew install gh`, then `gh auth login`)

## Getting started

```bash
xcodegen --spec Mac/project.yml
open Mac/Lumio.xcodeproj
```

`xcodegen` reads `Mac/project.yml` and writes `Mac/Lumio.xcodeproj`, which is generated and not
committed. Run it again after pulling changes or editing `Mac/project.yml`. Swift files added inside
`Shared/LumioCore` or `Mac/LumioMac` are picked up without it. The first open takes a while: MPVKit downloads about
550 MB of prebuilt frameworks (SwiftPM also fetches the GPL variants, but they're never linked).

The bundle ID keeps the app's first name (`com.jackson.iptvstreamer`), so existing libraries,
logins and settings carry over.

| In Xcode | How |
|---|---|
| Pick what to run | Scheme **IPTVMac**, destination **My Mac** |
| Build and run / stop | **⌘R** / **⌘.** |
| Run all tests / one test | **⌘U** / the ◇ next to a `@Test` |
| Logs | Debug area (**⇧⌘Y**) |
| Clean build | **⇧⌘K** |

Tests use **Swift Testing** (`import Testing`), which works like pytest: `@Test` marks a test,
`#expect(a == b)` is `assert a == b`, and `@Test(arguments:)` is `@pytest.mark.parametrize`.
Rules that must hold for every input are property tests (like `hypothesis`): see
[invariants.md](../Shared/invariants.md).

From the terminal:

```bash
swift test --package-path Shared/LumioCore
swift test --package-path Mac/LumioMac
xcodebuild -project Mac/Lumio.xcodeproj -scheme IPTVMac -destination 'platform=macOS,arch=arm64' -derivedDataPath Mac/build/DerivedData.noindex build
```

**Installing your own copy:** `Mac/Tools/install.sh` builds the Release version and installs it as
`/Applications/Lumio.app` (quit Lumio first). Your library, logins and settings live outside the
app, so they're kept. Build output goes to `Mac/build/DerivedData.noindex`; the `.noindex` ending keeps
build copies out of Spotlight. Debug builds register themselves with LaunchServices when run, so
unregister one after testing if it shows up in Spotlight:
`/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u <path to the .app>`.

## Project layout

```
Shared/LumioCore/               Swift package with everything that isn't interface
  Sources/IPTVCore/             Models, database, Keychain, Xtream client, sync, EPG, server links,
                                playback state machine. Foundation + GRDB only.
  Sources/LumioUpdate/          Update signatures and installing (Foundation + CryptoKit)
  Tests/                        Swift Testing suites and fixtures
Mac/                            Everything only the Mac app uses
  project.yml                   XcodeGen spec: the app, its installer service, update settings
  Config/Signing.xcconfig       Code signing for Xcode builds (ad-hoc; releases are re-signed by sign_app.sh)
  Config/Version.xcconfig       Reads the version from version.properties (top of the repository)
  App/IPTVMac/                  The macOS app target: entry point, windows, menus
  App/LumioInstaller/           XPC service that installs signed updates (the app is sandboxed)
  LumioMac/                     Swift package with the Mac screens and players
    Sources/IPTVPlayback/       Playback engines: mpv (MPVKit) and AVPlayer
    Sources/IPTVUI/             SwiftUI views and view models
    Tests/                      Playback tests (some need the harness)
  Tools/                        install.sh, AppIcon/, Release/make_release.sh and sign_app.sh
  build/                        Build output (not committed)
Docs/Shared/                    The schema, the core API, the reconnect state machine
Docs/Mac/                       This guide
Docs/decisions.md               Why things are the way they are
Tools/StreamHarness/            Fake Xtream provider with fault injection, for testing the app
Tools/Release/                  publish.sh (publishes a release) and sign_update.swift (update signatures)
Tools/check_secrets.py          Secrets check, run before every push
Tools/check_docs.py             Fails when the documents name things that no longer exist
Mac/Tools/AppIcon/              Icon artwork and the script that builds the icon set
.github/workflows/mac.yml       Shared and Mac tests and a Release build (when Shared/ or Mac/ change)
.github/workflows/secrets.yml   Secrets check on every push
.github/workflows/docs.yml      Documents check on every push
```

Dependencies: **GRDB** (SQLite) and **MPVKit 1.0.0** (libmpv + FFmpeg, the LGPL product only).
No others without asking first. When a dependency or its version changes, update
[THIRD-PARTY-NOTICES.md](../../THIRD-PARTY-NOTICES.md) (it lists every bundled library, its version
and licence, and ships inside the app).

## Where data lives

The app is sandboxed, so its files are in its container:

| What | Where |
|---|---|
| Library (catalog, guide, favorites, settings) | `~/Library/Containers/com.jackson.iptvstreamer/Data/Library/Application Support/IPTVStreamer/iptv.sqlite` |
| Provider usernames and passwords | macOS Keychain, service `com.jackson.iptvstreamer.provider` |
| Image cache | `~/Library/Containers/com.jackson.iptvstreamer/Data/Library/Caches/IPTVStreamer/Images` |

To start over, quit Lumio, delete the `IPTVStreamer` folder and remove the Keychain items.
`sqlite3 <path to iptv.sqlite> ".tables"` shows the database. macOS keeps other apps out of a
signed app's data folder, so this says "authorization denied" unless Terminal has Full Disk Access
(System Settings → Privacy & Security).

**Signing.** macOS ties a sandboxed app's Keychain items and its data folder to who signed it.
Lumio is signed with the Apple Development certificate of one team (`RELEASE_TEAM_ID` in
`Mac/project.yml`, a free Apple ID's Personal Team), so every version reads the saved logins and opens
its data without asking. Ad-hoc or self-signed builds don't work for this: each build counts as a
different app, so macOS asks for the Mac password before every update can read the logins. A
build from another team also asks whether Lumio may access its own data.

- Releases and `Mac/Tools/install.sh` sign with `Mac/Tools/Release/sign_app.sh`, which refuses a
  certificate from another team.
- Xcode builds on this Mac use the same certificate through the git-ignored
  `Mac/Config/Local.xcconfig` (`CODE_SIGN_STYLE = Manual`, `CODE_SIGN_IDENTITY = Apple Development`,
  `DEVELOPMENT_TEAM = <team>`). Without it, Xcode signs ad-hoc and macOS asks before such a build
  may use Lumio's data folder.
- A newer build can read and change a Keychain item an older build saved, but not delete it, so
  removing a provider erases its stored login instead when deleting is refused.
- The certificate is renewed in Xcode (Settings → Accounts → Manage Certificates) before it
  expires each year; a renewed certificate of the same team keeps working.

## Debugging

- **Logs** use `os.Logger`, subsystem `com.jackson.iptvstreamer`, categories `app`, `database`,
  `network`, `sync`, `epg`, `connections`, `playback` and `security`. Outside Xcode, use
  Console.app or `/usr/bin/log show --last 10m --info --predicate 'subsystem == "com.jackson.iptvstreamer"'`
  (in zsh, plain `log` is a built-in, so use the full path). Credentials are never logged.
- **Stream info** in the player (**D** or the ⓘ button): engine, format, codecs, resolution, fps,
  decoder, buffer, dropped frames and the stream URL with credentials masked.
- **SwiftUI previews** (**⌥⌘↩** in a view file) use an in-memory database.
- **Release-only crashes:** the hardened runtime kills anything that generates code at run time
  (mpv's Lua scripts did, so they're off in `MPVEngine`). Look for "Code Signature Invalid".
- **Video size:** mpv reads its layer size only when the video output starts, so `MPVVideoView`
  waits for resizes to settle and `MPVEngine.matchOutputToDrawable()` recreates the output if mpv's
  size and the layer's differ.

## Testing against the stream harness

`Tools/StreamHarness/harness.py` is a fake Xtream provider (Python + ffmpeg) with three test
channels (H.264, HEVC with AC-3, 50 fps with E-AC-3), a guide, movies and series. It can stall,
drop, throttle, return any HTTP status or enforce a connection limit; see
[scenarios.md](../../Tools/StreamHarness/scenarios.md). Credentials are `test` / `test`.

```bash
python3 Tools/StreamHarness/harness.py --port 8098
```

Options: `--region-prefixes` (and `=alt` for other spellings) names groups like a real provider;
`--renumber` serves the same catalog under new IDs, like a provider moving panels.

Debug-build test runs. Each uses its own throwaway library and in-memory credentials, never your
real ones (`-databaseName NAME` → `dev-NAME.sqlite`):

| Run the Debug app with | What it does |
|---|---|
| `-databaseName dev -harness http://127.0.0.1:8098` | Opens with the harness added, to try things by hand |
| `-databaseName smoke -smokeTest http://127.0.0.1:8098 -smokeTestB http://127.0.0.1:8099 -smokeTestMoved http://127.0.0.1:8097` | End-to-end run of every section (two providers, plus a renumbered one), logging `SMOKE …` lines; any `FAIL` is a problem. Saves screenshots to the container's tmp folder. |
| `-databaseName layout -layoutTest http://127.0.0.1:8098` | Every section at three window sizes; prints `OVERFLOW` for anything past the edge |
| `-databaseName menus -menuTest YES` | Only the smoke test's menu bar part: shortcuts, ⌘F, the Guide and Player windows. No harness needed |
| `-databaseName probe -playProbe http://127.0.0.1:8098 -probeChannel 2 -probeSeconds 30` | Plays one channel and logs buffer, drops and decoder every 2 s |
| `-databaseName soak -smokeTest http://127.0.0.1:8097 -soakMinutes 240 -soakTiles 4` | Long playback run for memory checks. Its window opens behind others, so its `drops` count means nothing unless you bring it to the front |
| `-databaseName perf -perfTest YES` | Guide drawing timings |
| `-databaseName clip -guideClipTest YES` (with `IPTV_DEV_SEED=1`) | Scrolls the guide and checks nothing is drawn outside it |

The smoke test wants three harnesses, with region names on the first two (without them it skips
the region checks):

```bash
python3 Tools/StreamHarness/harness.py --port 8098 --region-prefixes --quiet &
python3 Tools/StreamHarness/harness.py --port 8099 --name "Harness B" --region-prefixes=alt --quiet &
python3 Tools/StreamHarness/harness.py --port 8097 --name "Harness Moved" --renumber --quiet &
```

Add `-openSection settings` (any sidebar section) to open on a section, and `-snapshotAfter 6`
to save the whole window after that many seconds. Snapshots go to the container's tmp folder,
which Terminal can't read once Lumio is certificate-signed; `-snapshotStdout YES` also prints
each one as a `SNAPSHOT-PNG name base64` line. With it, `-windowWidth 1200 -windowHeight 750` sets the
size, `-selectRow 3` selects a Live TV channel, `-scrollTo 300` scrolls the page, `-guideOverlay YES`
plays the channel with the guide over it, `-visit "630,520 channel:3 star:3 find:golden settings"`
clicks, picks or stars a channel, searches or opens a section, with a picture after each, `-NSRequiresAquaSystemAppearance YES`
shows light mode, and `-highContrast YES` the look with the Mac's Increase Contrast on.

## The look

The main window is a room lit by what's selected ("room light"), and Lumio's blue (`RoomLight.lumio`)
when nothing is. `Room` (in `Common/Room.swift`) holds the color. Every page says what it has selected or
open with `.lights(room, by:)`, nil for nothing; a page without it would keep the last page's color.
`RoomLight` in the shared core picks the color from the picture's pixels and makes every shade of it,
and its tests check that text stays readable in any color, light or dark. So:

- The sidebar (`Root/Sidebar.swift`) is buttons, not a `List`. Its search box fills `AppState.searchText`,
  which the Search page reads; with the sidebar closed, that page shows the box itself.
- Put nothing opaque behind a page, or the room stops there.
- Use the text color (`.primary` at some opacity) for selections, bars and buttons, not the accent
  color, which fights with the room. The main button is `.buttonStyle(.room)`, the ones beside it
  `.roomQuiet`.
- Scrolling pages need `.fadesUnderToolbar()`, as the toolbar has no background.
- Guide colors come from `GuideGenre`: the guide's category, else the channel's name, else the group's.

Within that look, Lumio follows Apple's Human Interface Guidelines
([why, and where it doesn't](../decisions.md#the-product)):

- A button that's only a picture gets `.named("Close Tile")`: its tooltip and what VoiceOver says. Use a
  `Button`, not `onTapGesture`, or the keyboard can't reach it.
- What's in the toolbar or the player is also in the menu bar (`Root/Windows.swift`), dimmed when it can't be used
  rather than missing. Don't use a shortcut macOS has already (⌥⌘D, ⌥⌘M). The smoke test checks for that and
  for doubles.
- Soft shapes get `.outlined(shape)`, which draws an edge with Increase Contrast. In AppKit drawing, ask
  `effectiveAppearance.isHighContrast`.
- Color never says something alone, and orange, red and green go on icons, not on words (`ProblemLabel`). The
  star is `Color.favorite`: plain yellow can't be seen on a pale room.
- Things that slide only fade with Reduce Motion.

Also: `IPTV_TRACE_LAUNCH=1 IPTV_DEV_DATABASE=launch IPTV_DEV_SEED=1 "<app>/Contents/MacOS/Lumio"`
prints launch timings (any build; a throwaway library with 300 synthetic channels), and
`IPTV_PERF_PROGRAMMES=700000 swift test --package-path Shared/LumioCore --filter largeGuideImportsWithFlatMemory`
runs the big guide-import benchmark.

## Performance

Measured on this Mac against the harness (so network quality isn't included):

| Target | Result |
|---|---|
| Launch to a usable window < 1 s | 0.57–0.60 s (Release); about 1 s on the first launch after a new build |
| Channel switch to first frame < ~2 s | 0.3–1.9 s (H.264 720p, HEVC 1080p/AC-3, H.264 50 fps/E-AC-3) |
| Picture keeps moving on a resize or full screen | Still for 0.02–0.07 s (2026-12-31; it was 1.8–3.7 s). The smoke test fails above 1 s, `resizingKeepsThePictureMoving` above 0.5 s |
| Smooth guide with 1,000+ channels × 7 days | 1,500 channels × 8 days (576,000 programmes): frame draw median 0.5 ms, p95 9 ms |
| Stable memory, 4 h of live playback | Flat after the first 30 min (+4 MB over 2.5 h); survived sleep |
| Stable memory, 4-tile multiview | Not flat: +0.7 MB a minute in a 14-minute run (2026-12-21); `leaks` finds nothing. Not measured over hours since live stopped keeping shown video |
| No dropped frames, 4-tile multiview | Met while the window can be seen: 7 of about 50,000, also with the graphics chip kept busy (2026-12-23, short runs, not full screen). Hidden, it drops many, which is fine |
| Large guide import | 700,000 programmes (~150 MB XML) in 44 s, peak memory growth 13 MB |

Four simultaneous mpv players (H.264 + HEVC 1080p) all decode on VideoToolbox with 0 dropped
frames. Joining a running channel starts between keyframes; `HardwareDecoding.failuresAllowed` keeps
mpv on VideoToolbox until the next one (`joiningARunningChannelKeepsHardwareDecoding`). On an M1 Pro,
software decoding of 1080p60 H.264 costs about 0.5 W more CPU, and mpv's default enlarging about 1 W
more GPU than bilinear. mpv decodes interlaced H.264 in software. Search across everything returns in about 60 ms.

## App icon

Built from `Mac/Tools/AppIcon/source.jpg` by `swift Mac/Tools/AppIcon/make_icon.swift`, which writes every
size into `Mac/App/IPTVMac/Assets.xcassets/AppIcon.appiconset`. If the Dock keeps the old icon, run
`killall Dock`.

## Releasing

Lumio is published at https://github.com/jacksonf-netizen/lumio. Friends install it from the
Releases page, and their copies update themselves from there.

Once per Mac: add your Apple ID in Xcode and make its Apple Development certificate (Settings →
Accounts → Manage Certificates → + → Apple Development; see "Signing" above), and put the update
signing key in your Keychain (below).

1. Test the changes (`swift test`, a smoke run, `Mac/Tools/install.sh` to use it yourself).
2. In `version.properties` (top of the repository), bump
   `MARKETING_VERSION` (`0.1.0` → `0.2.0`, or `0.1.1` for small fixes) and `CURRENT_PROJECT_VERSION` (+1).
3. In `CHANGELOG.md`, move the notes under `## Unreleased` into a new `## 0.2.0 — <date>` section.
   Update the version in `AGENTS.md` ("Where things stand") too.
   Start the section with a one- or two-sentence summary paragraph, then the list. The summary
   is all Lumio shows when it offers the update; the list is on the release page.
4. Commit, then run `Tools/Release/publish.sh`.

`publish.sh` refuses to run with uncommitted changes, an existing tag, no changelog section, or
when the Mac app's code hasn't changed since the last release. It runs the secrets check, builds
and signs the app (`Mac/Tools/Release/make_release.sh`), tags `vX.Y.Z`, pushes, and creates the
GitHub release with the `.dmg` (new installs), the `.zip` and `.zip.sig` (updates) and a
`SHA256SUMS.txt`. The release notes it writes include the install steps, the "no content, bring
your own login" notice, and a hidden marker of the version in which the app last changed, so it
only offers the update when there's something new. Then it downloads the release and checks every
file (checksums and the signature), and deletes the previous release, keeping its git tag so its
source stays available.

5. Check the update works: let an older copy (or a Debug copy built with an older
   `MARKETING_VERSION`, kept outside Applications) update itself, and download the new `.dmg`.

**The signing keys.** Both live only in your login Keychain, never in the repository.

- The update key (Ed25519, made by `swift Tools/Release/sign_update.swift generate`; item "Lumio
  update signing key", account `release`). Its public half is `UPDATE_PUBLIC_KEY` in
  `Mac/project.yml`, built into every copy, and `make_release.sh` refuses to sign if they don't match.
  Without it, existing copies won't accept new updates and everyone has to reinstall by hand.
  Back it up from Keychain Access (the item → Show password → your password manager); on a new
  Mac, add the item back with the same name and account.
- The Apple Development certificate. Xcode can make a new one for the same team at any time,
  so it needs no backup; what must stay the same is the team.

The Keychain also still holds "Lumio Android signing key", for the discontinued Android TV app.
Nothing uses it now; keep its offline backup if the app might ever come back (installed TVs only
accept updates signed with it).

`make_release.sh` won't make a release it couldn't sign for the team unless you set
`ALLOW_ADHOC=1` (for test builds only).

**Trying the install path locally**, without publishing: serve `Mac/build/release` with
`python3 -m http.server 8123`, then run a Debug copy built with `MARKETING_VERSION=0.0.9` (copied
outside Applications, since it replaces itself) with
`-databaseName updtest -updateTestVersion 0.1.0 -updateTestArchive http://127.0.0.1:8123/Lumio-0.1.0.zip -updateTestSignature http://127.0.0.1:8123/Lumio-0.1.0.zip.sig`.
`-checkUpdatesAtLaunch YES -updateTestAutoInstall YES` instead tries the real GitHub release.
Debug builds don't check for updates otherwise.

**Signing without the first-launch warning** needs a paid Apple Developer account. Set
`DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)"` and `NOTARY_PROFILE=<profile>` when
running the scripts; the top of `make_release.sh` shows how to create the profile.

**Secrets.** `python3 Tools/check_secrets.py` looks through every file git would publish for your
providers' addresses (read from the app's database), anything in `LocalSecrets.json`, and keys or
tokens. `publish.sh` and CI run it. To run it before every commit:
`printf '#!/bin/sh\npython3 Tools/check_secrets.py\n' > .git/hooks/pre-commit && chmod +x .git/hooks/pre-commit`.

**CI** runs on every push to `main` (the repository's Actions tab). GitHub's runners use Xcode
26.6, whose compiler crashes on one Swift pattern: a function passed straight to `Binding(set:)`.
Write `set: { update($0) }` instead of `set: update`.
