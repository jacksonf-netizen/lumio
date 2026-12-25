# Lumio

Lumio is an IPTV player for the Mac. It plays live TV, movies and series from Xtream Codes
providers, and it's built for live TV first.

- Live TV with logos, what's on now and next, and a guide of what's on later.
- Several providers at once. Channels they share are merged, and when one provider's stream fails,
  Lumio switches to another's.
- Backup server links: paste every link your seller sent, and Lumio moves to the next when one goes
  down. A dropped stream reconnects by itself.
- Movies and series, with posters and details, that resume where you stopped.
- Multiview: up to four channels at once, spread across your providers' connections.
- Search across channels, programmes, movies and series.
- Favorites, recents, your own groups, and hiding the regions and groups you don't watch.
- Signed updates from this page, with no analytics or tracking.

> [!IMPORTANT]
> **Lumio doesn't provide any content.** It includes no channels, streams, playlists or logins, and
> it doesn't sell or point you to any. You need your own subscription from an IPTV provider and the
> Xtream Codes login they give you (a server address, username and password). You're responsible
> for using Lumio only with services you're entitled to.

## Install on a Mac

You need a Mac with Apple silicon (M1 or later) and macOS 14 or later.

1. Download `Lumio-x.y.z.dmg` from the
   [latest release](https://github.com/jacksonf-netizen/lumio/releases/latest), open it and drag
   Lumio to Applications.
2. Open Lumio. The first time, macOS says it can't check the app for malicious software, because
   Lumio isn't signed with a paid Apple developer certificate. Click Done, open System Settings →
   Privacy & Security, scroll down, click Open Anyway next to Lumio and confirm. You only do this
   once.
3. Add your provider in Settings → Providers.

## Updates

Lumio checks this page for a new version when it opens, shows what's new and asks before
installing anything. It installs an update only if it's signed with the developer's key. You can
turn the check off in Settings → About.

There used to be an Android TV app too. It's discontinued: copies already installed keep working
but get no more updates.

## Using the player

| Key | Does |
|---|---|
| ↑ ↓ or Page Up / Page Down | Previous or next channel |
| 0–9 | Go to a channel number |
| ⌫ or L | Last channel |
| G | Guide over the video |
| M | Multiview (1–4 pick the tile you hear) |
| D, or the ⓘ button | Stream info |
| I | Channel banner |
| F | Full screen |
| Space | Pause |
| ← → | Back 10 s, forward 30 s (movies and episodes) |
| Esc | Closes the top-most thing, then the player |

Anywhere in Lumio:

| Key | Does |
|---|---|
| ⌘1 to ⌘5 | Recents, Live TV, Movies, Series, Favorites |
| ⌘F | Search |
| ⌘, | Settings |
| ⌘P | Play or pause |
| ⌘↑ ⌘↓ | Previous or next channel |
| ⌥⌘↑ ⌥⌘↓ | Volume |
| ⌃⌘M | Multiview |
| ⇧⌘R | Refresh all providers |

Right-click a channel to favorite, rename or hide it, add it to a group, fix its guide match, or
choose which provider's copy it uses. The Window menu opens the guide or the player in a window of
its own.

## Changing accounts or servers

When your subscription ends or your seller gives you a new login, edit the provider in Settings →
Providers instead of removing it: removing a provider deletes its favorites, recents and watch
history. If the seller moves you to a different panel, Lumio matches the old channels, movies and
series to the new ones at the next refresh and moves your library over, leaving alone anything it
can't match with certainty.

## Privacy and security

Your provider logins are kept only in the macOS Keychain, never in Lumio's database, backups or
logs. Lumio talks to your providers, the logo and poster hosts they list, and GitHub (to check for
updates, with nothing about you or your providers in the request). It runs in the App Sandbox.

Most Xtream providers use plain HTTP, and the Xtream protocol puts your username and password in
every stream address, so anyone who can watch your network traffic can see them. Only a provider
that offers HTTPS fixes that.

## Known limitations

- Catch-up, timeshift, recording, and M3U or Stalker playlists aren't supported.
- Movies and series aren't merged across providers the way live channels are, and there's no
  automatic "next episode".
- Picture in Picture works only for streams playing through AVPlayer (HLS), and with four
  multiview tiles playing for hours, memory use slowly grows (under 1 MB a minute).

## Licence and credits

Lumio's own code is released under the [MIT licence](LICENSE). It plays video with
[MPVKit](https://github.com/mpvkit/MPVKit) ([mpv](https://mpv.io) and [FFmpeg](https://ffmpeg.org))
and stores its data with [GRDB.swift](https://github.com/groue/GRDB.swift). These and every other
bundled component keep their own licences. [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) lists
each one and explains how to get the source of the LGPL libraries. Lumio also shows them under
Settings → About.

Lumio isn't affiliated with Xtream Codes or with any IPTV provider.

## Building it yourself

Lumio is written in Swift and SwiftUI. You need Xcode 27 (26.6 also works) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
brew install xcodegen
xcodegen --spec Mac/project.yml
open Mac/Lumio.xcodeproj
```

Then choose the IPTVMac scheme and press ⌘R. [Docs/Mac/development.md](Docs/Mac/development.md)
covers testing, the stream test harness, debugging and releases, and [AGENTS.md](AGENTS.md) is the guide to
the project for anyone (or any AI model) changing it.
[CHANGELOG.md](CHANGELOG.md) lists what changed in each version.

| Folder | What it is |
|---|---|
| `Shared/` | The app's core, apart from its interface: providers, sync, the guide, the database, server links, the reconnect logic, and their tests |
| `Mac/` | The Mac app |
| `Tools/` | The test servers, publishing releases, the secrets check |
| `Docs/` | `Shared/` and `Mac/` docs, matching the folders above |
