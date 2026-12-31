# Decisions, and why

Choices that could look like mistakes, or that someone might want to undo. Newest first in each part. Add to
it when you make or reverse one: what was chosen, why, and what would change the answer.

## The product

- **Lumio follows Apple's Human Interface Guidelines, except where Jackson chose otherwise (2026-12-25).** Kept on
  purpose: Settings is a page at the foot of the sidebar, not a window of its own (⌘, opens it); the sidebar is
  buttons, not a list; selections use the room's color, not the accent color. ⌘P plays and pauses, as Lumio
  can't print.
- **Picture quality isn't traded for battery (2026-12-21).** Enlarging the picture with a simpler method
  would save 0.5 to 1 W on an M1 Pro. Jackson said no, on battery too.
- **The screen stays on while something plays, but not for Live TV's silent preview (2026-12-13).** Otherwise
  Live TV left open would keep it on all night. `ScreenKeeper` does it; check with `pmset -g assertions`.
- **Refresh All says what it's doing and what changed (2026-12-13).** It used to look as if nothing happened.
  Some channels are named after the current match, so new names matter.
- **The sidebar is buttons, with search and favorite channels in it, and Lumio opens on Recents (2026-12-13).**
  Jackson picked it from three drawings.
- **The window takes its color from what's selected, and is Lumio's blue when nothing is (2026-12-12 and 13).**
  Rules: [development.md, "The look"](Mac/development.md#the-look).
- **The Android TV app was discontinued (2026-12-12)** to focus on the Mac. Its code is in git history up to
  commit d2336fa. TVs that have it keep working without updates. Release markers now say only `mac=`, and
  `UpdateChecker` ignores the `android=` of older ones.
- **A provider without a guide isn't a "Problem" (2026-11-11).** Many have none. `RefreshProblems` keeps
  guide failures apart from the rest.
- **Lumio includes no content, and no provider or guide link is ever suggested.** This is what makes it a
  player and nothing else.

## How it's built

- **mpv first, AVPlayer second.** IPTV is mostly raw MPEG-TS with AC-3 sound, which AVPlayer can't play.
  AVPlayer is the fallback for HLS, and the only one with Picture in Picture.
- **Live channels keep nothing that's been shown, and mpv may not lend unused buffer to it (2026-12-21).**
  Live can't be skipped back, yet mpv kept up to 64 MB a stream. Four tiles went from 680 to 299 MB after four
  minutes. Films keep 16 MB, for skipping back.
- **A resize changes the picture's `alpha` mark instead of recreating mpv's output (2026-12-31).** mpv only looks
  at the size again when the picture's format changes, and TV has no transparency, so nobody sees it: every
  pixel is the same, also in HDR. Recreating the output restarts the decoder, which froze live channels for
  2–4 s, and longer since live keeps nothing that's been shown. `MPVEngine.matchOutputToDrawable`.
- **Frames dropped while the window is hidden are left alone (2026-12-23).** Covered, or on another desktop,
  mpv skips frames: up to a second in every tile as the window goes out of view, and some later if the graphics
  chip is busy. (Probably macOS is slow to hand it surfaces to draw on; not proven.) Visible, four tiles dropped 7 of about 50,000.
  Look again only if frames drop in a window you can see.
- **The core is separate from the app.** It began as code shared with the TV app. It stays separate because it
  can be tested in seconds without opening a window.
- **Two empty lists in a row are needed before a refresh empties the library.** Servers sometimes answer with
  nothing. One stray empty answer used to wipe every channel.
- **Favorites are moved only when a match is certain.** When a provider renumbers, `CatalogRelinker`
  leaves alone what it can't match, rather than guess.
- **Server links are checked one at a time.** Checking them together looked like an attack to some servers.
- **Property tests use a small kit of our own**, not a library, to avoid a dependency
  ([invariants.md](Shared/invariants.md)).
- **The search index is rebuilt once per big store, not row by row (2026-12-12).** With 55,000 channels and
  favorites, a refresh went from 40.7 s to 0.44 s.
- **The Xcode project isn't committed.** XcodeGen makes it from `Mac/project.yml`.
- **The bundle ID is still `com.jackson.iptvstreamer`**, the app's first name. Changing it would lose everyone's
  library and logins.

## Releases

- **Release builds carry no function names (2026-12-21).** That's 14 MB of the app. `make_release.sh` keeps
  them in `Mac/build/symbols/`; a crash report from that version needs them (`atos -o …dSYM`).
- **Signed with a free Apple ID's certificate, always the same team.** macOS ties the saved logins to the team.
  The cost is a warning the first time someone opens Lumio; removing it needs a paid account.
- **Updates also need Lumio's own signature** (`UpdateSignature`), so a stolen GitHub account alone can't
  push a bad update to anyone.
- **Only the latest release is kept on GitHub.** `publish.sh` deletes the previous one and keeps its tag.
