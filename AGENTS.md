# Lumio: the project guide

Read this first if you're about to change Lumio, whether you're an AI model or a person. It says what
the app is, what it's for, how it's built, the rules, and where everything is. The details are in the
documents it links to: open the one for the part you're changing. (`CLAUDE.md` loads this file, so there's
only one guide.)

## What Lumio is

Lumio is a Mac app for watching live TV, movies and series from an IPTV subscription you already have.
You give it the login your provider gave you (a server address, username and password, for the *Xtream
Codes* system), and it fetches the channel list and the TV guide and plays the streams. It includes no
content and points to none.

It's a native macOS app: Swift and SwiftUI, the mpv player, and a SQLite database. It needs Apple silicon
and macOS 14. Jackson makes it for himself and friends. The repository is public, the releases are on
GitHub, and every installed copy updates itself from there. The [README](README.md) describes the features
for the people who use it.

## What it's trying to be

When two of these conflict, the earlier one wins.

1. **Safe with logins and private.** A login never leaves the Mac except to its own provider. No analytics.
2. **Reliable.** IPTV servers stall, drop, move and lie. Lumio recovers by itself: it reconnects, tries the
   other format, the other server link, the other provider. An error is the last resort, and says what's wrong.
3. **The user's things are never lost.** Favorites, history, names and groups survive refreshes, renumbered
   channels, new logins and updates.
4. **Live TV first.** Fast channel changes, a good guide, one entry per channel however many providers have it.
5. **Fast at real sizes.** A real provider has 55,000 channels and 200,000 movies. Lists open at once.
6. **Good to look at, and obvious.** The app shows what it's doing: a button that seems to do nothing is a bug.
   It follows Apple's Human Interface Guidelines ([how](Docs/Mac/development.md#the-look)).
7. **Light on battery**, but never by lowering picture quality or removing features. Jackson decided this.

Out of scope unless Jackson asks: other platforms, M3U and Stalker playlists, recording and catch-up,
accounts or cloud services, anything that provides or finds content.

## Rules

Breaking one of these does real harm, so they hold whatever the task is.

**Logins and privacy**
- Never commit real credentials. Test fixtures live in test folders; secrets for manual testing go in the
  git-ignored `LocalSecrets.json`. Run `python3 Tools/check_secrets.py` before pushing. The repository is
  public: provider names and addresses don't belong in code, docs, commits or pull requests either.
- Never use Jackson's real provider login. Test against `Tools/StreamHarness/harness.py` (test/test).
- Logins are stored only in the macOS Keychain, never in plain files, settings or logs. Never log
  credentials (`CredentialRedactor`).
- Network calls only to the user's own providers, their logo and poster hosts, guide links the user adds
  (optional, never preset), and GitHub (update checks). No analytics, telemetry or third-party services.

**The user's data**
- Database migrations are append-only: never edit one that has shipped. Add a new one, and describe it in
  [schema.md](Docs/Shared/schema.md).
- Removing a provider deletes its library, so never suggest or do that to "fix" something.
- Never open more streams than a provider's connection limit. Providers cut off accounts that do.

**Signing and releases**
- Never change the Mac signing team (`RELEASE_TEAM_ID` in `Mac/project.yml`) or the update key: every
  installed copy would lose its logins or stop updating.
- A release needs Jackson's go-ahead each time. It's public, and every copy is offered it.

**Code**
- Ask before adding any dependency. Approved: GRDB, MPVKit (the LGPL product, never `MPVKit-GPL`), and
  swift-crypto (only linked on Linux, for the tests).
- Logic that isn't interface goes in the shared core, with tests.

## Working with Jackson

- Jackson knows Python and is new to Swift. Explain in plain words what changed for the person using the
  app, and compare with Python where it helps.
- Show ideas for a new look before building it (drawings, two or three options). Jackson picks.
- Say what you tested and what you didn't. Measure before claiming that something is faster or lighter.
- Don't touch the copy of Lumio Jackson is using. Test with a Debug build and `-databaseName`, which has
  its own throwaway library.

## How it fits together

```
Mac/App/                 the app itself: windows, menus, the update installer
   │ uses
Mac/LumioMac/            IPTVUI (screens) and IPTVPlayback (the mpv and AVPlayer engines)
   │ uses
Shared/LumioCore/        IPTVCore: everything that isn't interface. LumioUpdate: signed updates
```

The core knows nothing about the screens or the player. It has no SwiftUI, AppKit or AVFoundation code, and its
tests also run on Linux. What differs by platform is passed in: `SecretStore` (Keychain),
`HTTPTransport` (network), `PlaybackEngine` (player), `SystemEventSource` (sleep and network).

- `AppEnvironment` (core) builds every service once, at launch. There are no singletons in the core.
- `AppState` (Mac) is the one object all windows share: what's selected, what's playing, the screen models.
- `PlayerHub` (Mac) owns the main player and the preview. `MultiviewSession` (core) owns the tiles.

**What happens when…**

- **Lumio opens.** `LumioApp` opens the database and shows the window from what's stored, without waiting
  for the network. `startBackgroundWork()` then checks server links and refreshes any provider
  whose channels or guide are over 12 hours old, looking again every 30 minutes.
- **A provider refreshes.** `CatalogSyncService` asks `XtreamClient` for the account, channels, movies and
  series; `CatalogRepository` writes only what changed; `CatalogRelinker` moves favorites and history to
  channels that were renumbered; `EPGImporter` reads the downloaded guide in pieces; `LogicalChannelStore`
  merges the same channel across providers (`ChannelMatcher` holds the rules).
- **You click a channel.** `AppState.watch` → `PlaybackItemBuilder` lists every way to play it →
  `PlaybackController` gets a connection slot from `ConnectionManager`, builds the address (the only place
  logins and stream addresses meet) and gives it to `MPVEngine`.
- **The stream fails.** `PlaybackController` retries, then goes down its list of fallbacks, while
  `ServerFailover` looks for a server link that works. This is the heart of the app: read
  [reconnect-state-machine.md](Docs/Shared/reconnect-state-machine.md) before changing it.

**Words used in the code**

| Word | Means |
|---|---|
| provider | One IPTV subscription. It can have several *server links* (addresses for the same login) |
| logical channel | One channel as the user sees it, merged from every provider that has it |
| source | One provider's copy of a channel |
| EPG, programme | The TV guide, and one entry in it. XMLTV is its file format |
| VOD | Movies and series |
| zap | Change channel up or down |
| slot | One of the streams a provider allows at once |
| region | The country at the start of a group's name ("UK \| News") |
| room | The color the window is lit in, taken from what's selected |
| harness | The fake provider used for testing |

## Where things are

| To change… | Look in |
|---|---|
| Talking to a provider, odd data it sends | `IPTVCore/Xtream/`, `IPTVCore/Sources/` |
| Refreshing, renumbered channels | `IPTVCore/Sync/`, `IPTVCore/Repositories/` |
| Server links, adding and editing providers | `IPTVCore/Services/`, `IPTVCore/App/`, `IPTVUI/Providers/` |
| The guide's data | `IPTVCore/EPG/`, `IPTVCore/Live/` |
| The guide on screen | `IPTVUI/Guide/` |
| Merging channels across providers | `IPTVCore/Matching/` |
| Channel lists, groups, favorites, regions | `IPTVCore/Live/`, `IPTVUI/Live/` |
| Playing, reconnecting, fallbacks, multiview's rules | `IPTVCore/Playback/`, `IPTVCore/Connections/` |
| mpv and AVPlayer themselves | `IPTVPlayback/MPV/`, `IPTVPlayback/AVPlayer/` |
| The player and multiview on screen | `IPTVUI/Player/`, `IPTVUI/Multiview/` |
| Movies and series | `IPTVCore/VOD/`, `IPTVUI/VOD/` |
| Search | `IPTVCore/Search/`, `IPTVUI/Search/` |
| The sidebar, Settings, windows, the update prompt | `IPTVUI/Root/` |
| Colors, buttons, logos | `IPTVCore/Look/`, `IPTVUI/Common/` |
| The database | `IPTVCore/Database/`, `IPTVCore/Models/` |
| Keychain, masking logins, which links are safe | `IPTVCore/Security/` |
| Backups | `IPTVCore/Backup/` |
| Updates | `IPTVCore/Updates/`, `LumioUpdate/`, `Mac/App/LumioInstaller/` |
| Clocks and logging | `IPTVCore/Support/` |

`IPTVCore/` and `LumioUpdate/` are in `Shared/LumioCore/Sources/`; `IPTVUI/` and `IPTVPlayback/` are in
`Mac/LumioMac/Sources/`.

| Read | Before |
|---|---|
| [development.md](Docs/Mac/development.md) | Building, testing, debugging, changing the look, releasing |
| [core-api.md](Docs/Shared/core-api.md) | Using or adding a type in the core |
| [schema.md](Docs/Shared/schema.md) | Touching the database |
| [reconnect-state-machine.md](Docs/Shared/reconnect-state-machine.md) | Touching playback |
| [invariants.md](Docs/Shared/invariants.md) | Fixing a bug in the core (it lists the rules that must always hold) |
| [decisions.md](Docs/decisions.md) | Undoing something that looks odd: it may be deliberate |

## Making a change

1. Branch from `main`, one branch per piece of work.
2. Make the change. For a bug, write the test first and see it fail.
3. Check it:
   ```bash
   swift test --package-path Shared/LumioCore
   swift test --package-path Mac/LumioMac
   python3 Tools/check_secrets.py
   python3 Tools/check_docs.py
   ```
   If it touches the Mac app, also build it and run the smoke test
   ([how](Docs/Mac/development.md#testing-against-the-stream-harness)). A `FAIL` line is a problem.
   Look at the screen you changed, in light and dark, at 900×560 and larger.
4. Add a line under `## Unreleased` in `CHANGELOG.md` if the person using Lumio would notice it, and update
   the documents (see "Keeping this guide true").
5. Push and open a pull request to `main`, saying what you tested. GitHub builds and tests it.
6. Merge by hand (squash) once the checks pass and Jackson has asked for it. Auto-merge is off.

Commit and push freely; never force-push. For pull requests that build on each other: retarget the second to
`main` before merging the first and deleting its branch, or GitHub closes it. Then check that `main`'s tree
equals the merged branch's and run `git merge -s ours origin/main` in the second.

Releases: [development.md](Docs/Mac/development.md#releasing). They, the Mac app's build and the smoke test need Jackson's
Mac (Xcode, the signing keys). Without it you can still edit, run the core's tests on Linux and push.

## Easy to get wrong

- GitHub builds with an older Xcode (26.6) than Jackson's (27). Write long expressions out in steps, and
  `set: { update($0) }` rather than `set: update`.
- The test hooks (`-smokeTest`, `-visit` and so on) exist only in Debug builds. A Release build ignores them.
- `-databaseName` and `IPTV_DEV_DATABASE` libraries are deleted at every launch, so they can't show whether
  an upgrade keeps data. Compare the two versions' cores on one database file instead.
- Start the harness and wait until it answers before the tests that need it: they're skipped without it.
- Joining a real channel starts in the middle of its stream. Test with a stream that's already running too.
- Time speed changes in a Release build, on `--scale` data, with favorites in the library.
- mpv runs without its config, scripts and keys on purpose (the hardened runtime kills its Lua scripts).
- Every page says what lights the room with `.lights(room, by:)`, or it keeps the last page's color.

## Where things stand

- Version in the code: **0.8.0**. What's published is on the
  [releases page](https://github.com/jacksonf-netizen/lumio/releases); what's new is in the
  [changelog](CHANGELOG.md).
- In the core with no Mac screen yet: guide links (`GuideLinkStore`) and `ShortGuideFiller`, which
  asks the provider what's on when it has no guide file.
- Known gaps: with four multiview tiles, memory still creeps up (under 1 MB a minute); Picture in Picture
  only works with AVPlayer; movies and series aren't merged across providers; no automatic next episode.
- Not a bug: multiview counts dropped frames while its window is hidden. Nobody sees them; leave it
  ([why](Docs/decisions.md#how-its-built)).

## Keeping this guide true

The guide is only useful if it's right, so updating it is part of the change, in the same pull request:

| If you… | Update |
|---|---|
| Add, move or rename a source folder | "Where things are" |
| Change the database | [schema.md](Docs/Shared/schema.md) |
| Add or change a service or other main type in the core | [core-api.md](Docs/Shared/core-api.md) |
| Change how playback recovers | [reconnect-state-machine.md](Docs/Shared/reconnect-state-machine.md) |
| Change building, testing, the look or releasing | [development.md](Docs/Mac/development.md) |
| Make or reverse a choice someone might later question | [decisions.md](Docs/decisions.md) |
| Get told by Jackson how something should be | "What it's trying to be", "Rules" or "Working with Jackson" |
| Lose time to a trap | "Easy to get wrong" |
| Release | The version above |

`python3 Tools/check_docs.py` runs on every pull request. It fails when a document names a file, type or link that no longer
exists, a source folder, database migration or main type
of the core isn't described, or the version is wrong. It can't tell whether
the words are still true: that's up to you. Keep this file short (it's read at the start of every session):
details go in the linked documents, and what changed in each version goes in the changelog.
