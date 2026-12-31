# Last.fm scrobbling

Vespertine can send what you play to Last.fm (Settings › Online › Last.fm): the song that is playing now, and each song once it counts as a listen. You need a Last.fm API key of your own: one you already have, or a new one, which Last.fm makes only for Last.fm Pro subscribers (since 1 December 2026). This page covers the key, how it behaves, and how to check it.

## The API key

Last.fm identifies an application by an API key and a shared secret. Vespertine ships none: **each listener enters their own** in Settings › Online › Last.fm, so Last.fm works in every build and nobody's key rides in a published app.

1. In Settings › Online › Last.fm the section is always there. Without a key it shows the how-to line, a link to the keys the listener already has (<https://www.last.fm/api/accounts>), a link to <https://www.last.fm/api/account/create>, and two fields.
2. Use a key you already have: that page lists each with its shared secret. A key made before 1 December 2026 keeps scrobbling without Pro. Or create the API account on the create page (any name; the callback URL can stay empty: Vespertine uses the desktop flow). Since 1 December 2026 that needs Last.fm Pro at the moment the key is made; the key keeps scrobbling after Pro ends ([Last.fm's announcement](https://support.last.fm/t/api-update-pro-will-not-be-required-to-use-scrobbling-methods/121188)). The calls Vespertine makes (`auth.getToken`, `auth.getSession`, `track.updateNowPlaying`, `track.scrobble`) need no Pro. Last.fm shows an API key and a shared secret.
3. Paste both and choose Save & Verify. Vespertine asks Last.fm for a token with them (`auth.getToken`, a signed call that changes nothing on the account). Only a key Last.fm accepts is kept, in the macOS Keychain (accounts `lastfm-api-key` and `lastfm-api-secret`, service `org.szeremeta.vespertine.player`). It never goes anywhere but Last.fm.
4. Then Connect to Last.fm… appears, and the sign-in below works as before.

What Save & Verify says when it does not work: an empty field or a space inside one (nothing is sent); error 10, "Last.fm doesn’t know this API key" (usually half a key); error 13, the secret isn't the key's; error 26, a suspended key; error 29, too busy; no answer at all, "Couldn’t reach Last.fm" (the key is not blamed and not kept); or Last.fm's own words for anything else. The same key messages appear if a key that was saved is refused later, at Connect.

A session belongs to the key that made it, so **changing or removing the key signs the account out** (the songs waiting in the queue are kept, and go out when the same Last.fm account connects again). Change Key… and Use My Own Key… show while not connected; Remove Key forgets the listener's key.

### A build with a key of its own (optional)

A build can carry a key too, for a fork that wants Last.fm to work without the listener typing one. It is never in the source:

```bash
cp App/Config/LastFMKeys.xcconfig.example App/Config/LastFMKeys.xcconfig   # git ignores the copy
$EDITOR App/Config/LastFMKeys.xcconfig                                      # LASTFM_API_KEY = …   LASTFM_API_SECRET = …
```

or `xcodebuild … LASTFM_API_KEY=… LASTFM_API_SECRET=…`. The values end up in the app's `Info.plist` (`VespertineLastFMAPIKey`, `VespertineLastFMSharedSecret`). A desktop app cannot keep a secret from whoever owns the copy; Last.fm's design accepts that, and the secret only signs requests. Do not commit either value, and never put them in a pull request or an issue. An empty value, the `YOUR_…` placeholder in the template and an unexpanded `$(LASTFM_API_KEY)` all mean "no key".

The listener's own key always wins over the build's. The build's key is not verified when the app starts; a refusal shows at Connect.

## What happens

- **Sign-in** is Last.fm's desktop flow: `auth.getToken`, the browser opens `https://www.last.fm/api/auth/?api_key=…&token=…`, you approve, `auth.getSession`. Vespertine asks every two seconds for up to ten minutes while the page is open; Cancel stops it. It never sees your password. The session key is kept in the macOS Keychain (accounts `lastfm-session-key` and `lastfm-user`, service `org.szeremeta.vespertine.player`), next to the ListenBrainz token and the API key.
- **Now playing** (`track.updateNowPlaying`) is sent when a song starts, if "Show what’s playing now" is on. Nothing is queued for it.
- **A listen** (`track.scrobble`) counts when the song is longer than 30 seconds and has been listened to for half its length or four minutes, whichever is first, as Last.fm's [scrobbling rules](https://www.last.fm/api/scrobbling) say. Only listening adds up: a pause adds nothing, a seek neither adds nor takes away, a stalled poll (the Mac asleep) is not a listen, and a song that comes round again (repeat, or chosen again) is a new play with its own time. Each song of a gapless run and each track cut from a CUE sheet's file is a play of its own, with its own length and track number. The time sent is when the song started. A song without an artist or a title (or with "Unknown Artist") is not sent. Songs a control app sends to Vespertine are not sent.
- **What is sent:** artist, title, album, album artist, track number, duration and the MusicBrainz recording ID, each only when the library knows it, and `chosenByUser`.
- **The queue** is a file in the library folder (`LastFM/queue.json`, written atomically). A listen is saved before anything is sent, sent in batches of up to 50 oldest first, and kept until Last.fm answers for it. It survives a quit, a crash and days without a network, and is sent at the next launch. Last.fm ignores listens older than 14 days, so the queue lets go of those and logs it. A failed call waits 30 s, then doubles, up to an hour; "too many calls" waits 5 minutes first.
- **Errors** (https://www.last.fm/api/errorcodes): 9 (invalid session) signs out and Settings asks to connect again; what is waiting is kept for the same account. 11, 16 and 8, and no answer at all, are retried with the wait above. 29 backs off. 10, 13 and 26 (the application's key is refused) keep everything and try again every hour, and so does 33 (Last.fm wants Pro for the method; none of Vespertine's calls should need it, so nothing is dropped and the key is not blamed). A batch Last.fm rejects as a whole (6, 7…) is sent play by play, so one bad play cannot hold back the others; a play that is refused alone is dropped and logged. Listens Last.fm accepts but ignores (an artist it filters, a time out of range) are logged with its reason and not retried. The log is the unified log, category `lastfm` of `org.szeremeta.vespertine.player`.
- **Sign Out** removes the session and the queue. If the same account connects again after Last.fm refused the session, the queue is sent; plays queued for another account are dropped, never sent to it.

## Tests and checking it

```bash
swift test --package-path Packages/VespertineRemoteKit --filter VespertineLastFMTests
```

The tests use a pretend Last.fm (`Tests/VespertineLastFMTests/MockLastFM.swift`): scripted answers, every request kept, a clock that moves when told. They cover MD5 and `api_sig` against reference values, the typed key (tidying, override, what each Last.fm error says about it), the thresholds, pause, seek, repeat and CUE tracks, the sign-in, batching, the queue file and its recovery, backoff and every error code.

To look at Settings without an account, a debug build on a test library takes `-VespertineLastFMPreview noKey|keyChecking|keyInvalid|keySecret|keyOffline|keyIncomplete|buildKey|signedOut|waiting|connected|queued|unreachable|slow|rejected|expired|failed|badKey` and shows the section in a window of its own (`-VespertineQALight YES` for the light appearance). It sends nothing.

The code is `Packages/VespertineRemoteKit/Sources/VespertineLastFM` (shared, plain Foundation) and, in the Mac app, `LastFMModel.swift` and `LastFMViews.swift`. The iPhone and iPad app does not send to Last.fm. Its own player (songs it plays itself from a Mac, a share or a folder) could use the same shared code, but its About text promises "no accounts … and connects only to the Macs you pair it with and the shares you add", so adding Last.fm there is a decision about that promise and the App Store's privacy details, not only about code. Songs the phone plays are not scrobbled by the Mac either: the Mac only counts what it plays.
