# Rules the core must always keep

The rules Lumio's core relies on, and how each is checked. They're written as *property tests*: a rule
that must hold for every input, tried on many random ones, with a failing input cut down to a small
one. In Python terms this is what `hypothesis` does; here it's a small kit of our own
(`PropertyKit.swift`), so there's no extra dependency.

The tests are in `Shared/LumioCore/Tests/IPTVCoreTests/CorePropertyTests.swift` (plain functions) and
`StatefulPropertyTests.swift` (the database and the player, under random sequences of events). Every run
tries the same inputs. To search harder, with other inputs:

```bash
LUMIO_PROPERTY_RUNS=12 LUMIO_PROPERTY_SEED=7 swift test --package-path Shared/LumioCore --filter PropertyTests
```

When you fix a bug, write the rule it broke as a property first, and see it fail.

**How sure is it?** *Every case* means all inputs in the stated range were tried, so within that range
it's proved. *Random* means nothing was found in the inputs tried: strong evidence, not a proof.

## The rules

| Rule | Checked | Broken before 2026-12-12? |
|---|---|---|
| Guide dates match the calendar; impossible ones are refused | Every case, each day 1900–2100 | Yes: 31 February was read as 3 March |
| Text is readable (contrast 7, or 4.5 on colored blocks) in every room color | Every whole-degree hue at four strengths, and random pictures | New rule |
| Only GitHub's own https pages count as updates | Every case in a table of look-alikes | No |
| A merged channel never holds one provider twice (unless you linked it) | Random | Yes: a guide ID like `bbc1#2` hid a channel |
| Every channel is in exactly one group, whatever order they come in | Random | No |
| A name's quality mark reads the same each launch | Table of names | Yes: "SportᵁᴴᴰX" was UHD or HD by luck |
| An unchanged channel list moves nothing in the library | Random | Yes: lists full of names like "HD" or "#####" moved favorites |
| After renumbering, every uniquely named channel keeps its favorites | Random | No |
| Where a guide file is cut into blocks doesn't change what's read | Random | No |
| A guide title is read as written, escaped or in CDATA | Random | Yes: "Tom & Jerry" in CDATA showed as "Tom &amp;amp; Jerry" |
| A cut-off guide never loses programmes | Random | No |
| What's stored is the last list or guide received, and search agrees with it | Random, with SQLite's own integrity check | No |
| Merging only what changed gives the same as starting over | Random | No |
| A cleaned server address stays the same when cleaned again; every pasted link is kept | Random | Yes: `/get.php/` was left on |
| Logins never survive masking | Random | Yes: an address inside another one wasn't masked |
| One odd field never loses a channel | Random | No |
| No stream opens over a provider's connection limit | Random | Yes: after the limit was lowered |
| Multiview fills every tile it can, and never stops a playing tile for a new one | Random, against trying every assignment | No |
| The last play or stop wins, however they overlap; streams never overlap | Random | Yes: playing just after closing the player could be lost |
| A film that drops, or is interrupted by sleep, goes on where it was | Random | Yes: it went back to where you'd opened it |
| Typed text is searched for as it is | Random | Yes: `%` and `_` in the Movies search matched anything |
| Restoring your own backup changes nothing | Random | No |
| Two accounts on one server stay two when a backup is restored, and go to the ones with their names | Examples | Yes: both went to one |
| Channels stored by a refresh that's then stopped are still merged | Example | No |
| Edits and refreshes never undo each other; only two empty lists in a row empty the catalog | Random | No |
| A full check picks the first server link that works; being offline marks none | Random | No |

Also: names, guide IDs, headers, versions, retry waits, zapping, the fallback ladder and refresh messages.

## Bugs fixed before, and where they're guarded

| Bug | Property |
|---|---|
| Multiview stopped a playing tile for a new one (0.2.0) | `aPlayingTileIsNeverStoppedForANewOne` |
| Only the first link on a line was kept (0.3.0) | `everyPastedLinkIsKept` |
| A refresh put an old name or address back (0.1.1) | `editsAndRefreshesNeverUndoEachOther` |
| A stray empty list wiped the channels | `onlyTwoEmptyAnswersInARowEmptyTheCatalog` |
| Favorites lost when a provider renumbers | `everyChannelFollowsItsNewNumber`, `movesOnlyLeadToItemsThatExist` |
| "Too many connections" | `noStreamOpensOverTheProvidersLimit`, `connectionsStayWithinLimitsForEveryPlayer` |
| Guides dropping halfway | `aCutOffGuideNeverLosesProgrammes` |
| A guide-only failure shown as "Problem" | `refreshProblemsReadBackAsWritten` |
| Links that aren't web links; odd user-agents; non-GitHub updates | `oddFieldsDontLoseChannels`, `headersNeverCarryControlCharacters`, `onlyGitHubsOwnPagesCountAsUpdates` |
| Playback at awkward moments (0.7.2): paused through sleep, a closed tile left playing, one connection, paused before the first picture | ordinary tests: `PlaybackEdgeCaseTests` |
| Faster filter, year, guide ID and search index code giving other results | `theChannelFilterFindsWhatWasTyped`, `yearsAreReadAsThePatternDid`, `guideIDsNormaliseTheSameEitherWay`, `theCatalogIsAlwaysTheLastListSent` |

Not properties, because there's no useful range of inputs or they need the real app, the network or
macOS. Ordinary tests or the smoke test cover some of them:

- Flood protection and link checks one at a time, guide download retries, restarting a refresh after a
  new login, and provider removal clearing the login (ordinary tests).
- Blurry posters, the guide drawing outside its area, the Dock icon, toolbar and Settings layout,
  signing and Keychain prompts, the hardware decoder that hangs (checked by hand or in the smoke test).
- Android TV fixes: the app is gone.
