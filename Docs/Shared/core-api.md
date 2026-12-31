# IPTVCore public interfaces

`IPTVCore` is the portable heart of the app. It depends only on Foundation, GRDB (SQLite) and, for
two narrow things, Apple system libraries: `Security` (Keychain, behind `SecretStore`) and `os`
(logging). It contains no SwiftUI, AppKit or AVFoundation code. Everything below could be compiled
with Swift on another platform (with a different `SecretStore` and logger), or reimplemented by
following this document together with [schema.md](schema.md) and
[reconnect-state-machine.md](reconnect-state-machine.md).

Source: `Shared/LumioCore/Sources/IPTVCore/`.

## Conventions

- All model types are `Sendable` value types and carry a `providerID` when they belong to a provider.
- Repositories are structs wrapping an `AppDatabase`. Writes are transactions; reads are snapshots.
- Time is injected through `AppClock` wherever code waits or timestamps.
- Errors shown to users conform to `CustomStringConvertible` / `LocalizedError` and never contain
  credentials (see `CredentialRedactor`).

## Starting point

| Type | Purpose |
|---|---|
| `AppEnvironment` | Builds and holds every service below, once, at launch. Its extensions in `App/` are what the screens call: add, edit, refresh and remove providers, movie and series details, player setup. `preview()` is an in-memory one for tests. `startBackgroundWork()` starts the link checks and refreshes. |

## Storage and security

| Type | Purpose |
|---|---|
| `AppDatabase` | Opens the SQLite database (`open(at:)`, `inMemory()`), runs migrations, exposes `reader`/`writer`. |
| `SecretStore` | `save` / `load` / `delete` credentials per provider. `KeychainSecretStore` (macOS Keychain), `InMemorySecretStore` (tests, dev). |
| `GuideLinkStore` | Guide links the user added, kept in the Keychain because they often carry a login. No Mac screen for them yet. |
| `CredentialRedactor` | `redact(_:credentials:)` masks Xtream stream paths, `username=`/`password=` parameters, URL user-info and literal credentials. |
| `Log` | Named `os.Logger`s: app, database, network, sync, epg, connections, playback, security. |
| `AppClock` | `now()`, `sleep(for:)`. `SystemClock` in production. |

## Providers and sources

| Type | Purpose |
|---|---|
| `Provider`, `ProviderID`, `ProviderCredentials` | Account configuration (no secrets) and its id. |
| `ProviderService` | `addProvider`, `updateProvider`, `removeProvider` (row + Keychain kept consistent), `credentials(for:)`. |
| `ProviderRepository` | CRUD, `reorder`, `observeAll()` (async sequence of the provider list). |
| `ServerLink` | One of a provider's server addresses, with when it was last checked and since when it's down. |
| `ServerAliases` | Points logos and posters from a provider's dead link at the one in use. |
| `ServerURL.normalize(_:)` | Turns user input into a clean base URL; rejects embedded credentials. |
| `ServerFailover` (actor) | Keeps a provider on a server link that works: checks links one at a time, and moves to the highest in the user's order that answers. See "Server links" in [reconnect-state-machine.md](reconnect-state-machine.md). |
| `SourceProvider` (protocol) | What any source must offer: account, categories, channels, movies, series, details, short EPG, guide download, stream URLs. M3U or Stalker would be new conformances. |
| `XtreamSourceProvider`, `XtreamClient` | Xtream Codes implementation (`player_api.php`, `xmltv.php`), with defensive decoding. |
| `HTTPTransport` | The network seam (`data(for:)`, `download(for:)`); `URLSessionTransport` in production. |
| `XtreamError` | Typed, user-readable failures (unauthorized, expired, 403, 404, max connections, timeout, offline…). |

## Catalog, EPG and sync

| Type | Purpose |
|---|---|
| `CatalogRepository` | Diff-based `replaceCategories/Channels/Movies/Series`, details writes, counts. Only changed rows are written. |
| `CatalogSyncService` (actor) | `refresh(_:parts:checkLinks:)`, `refreshStale(force:checkLinks:)`, `cancel`, `events()` → `SyncEvent` stream. One refresh per provider at a time: a request is shared with the running one if that covers it, else it replaces it or waits. `RefreshSummary` says what the reports changed. |
| `CatalogRelinker` | When a provider renumbers its channels, movies or series, moves the library to the new IDs, only where the match is certain. |
| `RefreshProblems` | Splits `lastError` into what matters and what's only a note (a guide failure). |
| `EPGImporter` | `importGuide(file:providerID:window:progress:)`: streaming gzip/XML import in batches. |
| `XMLTVParser`, `XMLTVStaging` (internal) | SAX parsing; gzip inflate + repair of bare `&`, HTML entities and control characters. |
| `ShortGuideFiller` (actor) | Asks the provider what's on, channel by channel, where its guide file has nothing. Not used by the Mac app yet. |
| `GuideRepository` | Programme reads for a channel set and time window, applying each provider's time offset; `nowNext`. |
| `EPGKey.normalize` | The single normalisation for EPG ids (trim + lowercase). |

## Live TV model

| Type | Purpose |
|---|---|
| `ChannelMatcher` | Pure function: channels from all providers → logical channels (EPG id, normalised name, quality, overrides). |
| `LogicalChannelStore` | Rebuilds the derived tables; `sources(of:)`, `setOverride` (link/unlink). |
| `LiveCatalog` | Groups (merged by name across providers, or per provider) and channel rows with customisations applied. |
| `RegionPrefix` | Reads the region from a group's name ("UK \| News"), the way each provider writes them. |
| `ChannelNameFilter` | The filter box above a channel list, fast enough for 55,000 channels. |
| `LibraryRepository` | Favorites (ordered), recents (`recordPlayed`, `removeRecent`, `clearRecents`), hide/rename/reorder, custom groups, EPG matching, per-channel engine/format, watch progress. |
| `SettingsRepository`, `SettingKey`, `SettingScope` | Typed JSON settings at global / provider / channel scope, with `resolved(...)` fallback. |
| `SyncProvider` (protocol) | Hook for future cloud sync; `LocalOnlySyncProvider` does nothing. |

## Connections and playback

| Type | Purpose |
|---|---|
| `ConnectionManager` (actor) | Slot accounting per provider: `setLimit`, `acquire(_:purpose:onPreempt:)`, `release`, `usage`, `snapshot`. Previews are preemptible. |
| `SourceSelector` | `rank(_:capacity:)` and `assignTiles(_:capacity:pinned:)` (optimal multiview assignment), `updatedReliability`. |
| `PlaybackEngine` (protocol, main actor) | `load` → load id, `play`, `pause`, `stop` (closes the stream), `seek`, volume, mute, tracks, `metrics()`, `events`. |
| `EngineRequest`, `EngineEvent`, `EngineFailure`, `PlaybackMetrics`, `MediaTrack`, `BufferPreset` | Engine inputs and outputs. |
| `PlaybackItem`, `PlaybackSource`, `PlaybackPlan`, `FallbackLadder` | What to play, from which providers, and the ordered fallbacks. |
| `PlaybackController` (main actor, `@Observable`) | The reconnect state machine: `play(_:debounce:after:)` (`after` closes another player's stream first), `stop()`, `retry()`, `pause/resume/seek`, tracks; publishes `phase`, `position`, `plan`, `metrics`, `reconnectCount`, `notice`, `redactedURL`. |
| `MultiviewSession` (main actor) | Multiview's tiles: spreading them over providers, sound, layouts, capacity. |
| `PlaybackDependencies` | Everything the controller needs, injectable: connections, `StreamURLResolver`, `PlaybackHistoryStore`, `SystemEventSource`, clock, engine factory, jitter. |
| `PlaybackSettings` | Timeouts, attempts per rung, backoff, debounce. |
| `PlaybackItemBuilder` | Builds items from the database (live with all sources, movie, episode). |
| `StreamURLResolver` / `ProviderStreamResolver` | The only place credentials meet stream URLs. |
| `PlaybackHistoryStore` / `DatabasePlaybackHistory` | Remembers what worked per channel source. |
| `SystemEventSource` | Network availability and sleep/wake (macOS implementation lives in IPTVPlayback). |

## VOD, search, backup

| Type | Purpose |
|---|---|
| `VODCatalog` | Categories, items (search, recent, keys), `recentlyWatched` (one entry per series), Continue Watching, seasons, episodes, progress, `nextEpisode`. |
| `VODProgressTracker` (main actor) | Saves the position of a movie or episode as it plays. |
| `SearchRepository` | FTS5 prefix search over channels (including custom names), upcoming programmes, movies and series. `SearchResults.grouped(by:)` splits results by provider in priority order. |
| `BackupService` | `export()` / `importBackup(_:)`: versioned JSON, no credentials, providers matched one to one by server URL, those with the same name first. |

## Look

| Type | Purpose |
|---|---|
| `RoomLight` | Picks the window's color from a picture and makes every shade of it, keeping text readable. |
| `GuideGenre` | What kind of programme something is, for the guide's colors. |

## Updates

| Type | Purpose |
|---|---|
| `SemanticVersion` | Parses and orders versions ("v1.2", "1.3.0-beta.2"); pre-releases sort before the release. |
| `UpdateFeed` | Where releases are published (`.gitHub(owner:repository:)`), read from the `IPTVUpdateRepository` Info.plist value. |
| `UpdateChecker` | `check()` → `.upToDate` or `.available(AvailableUpdate)` from the latest GitHub release: the .dmg for manual download, and the signed .zip + .zip.sig for installing (`canInstall`). Never called unless a feed is configured. |

`SemanticVersion` and the following live in the **LumioUpdate** module (Foundation + CryptoKit), shared with the installer service; IPTVCore re-exports it.

| Type | Purpose |
|---|---|
| `UpdateSignature` | Ed25519 over "lumio-update-v1" + SHA-256 of the archive. `verify(fileAt:signature:publicKey:)`; the release tool (`Tools/Release/sign_update.swift`) signs. |
| `UpdateInstaller` | `install(archive:signature:)`: copies the archive, verifies it, unpacks it, checks bundle ID / newer version / code signature, clears quarantine and swaps the app in. Runs in `Mac/App/LumioInstaller` (XPC service). |
| `InstallerServiceProtocol`, `installerServiceName` | The XPC interface between the app and its installer service. |
