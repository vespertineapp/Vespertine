# Last.fm scrobbling

Vespertine can send what you play to Last.fm (Settings › Online › Last.fm): the song that is playing now, and each song once it counts as a listen. This page is for building it, and for how it behaves.

## Building with the Last.fm key

Last.fm identifies an application by an API key and a shared secret, which belong to whoever publishes the build. They are never in the source. A build without them has no Last.fm: the section is not in Settings and nothing is sent.

1. Create an API account at <https://www.last.fm/api/account/create> (the callback URL can stay empty: Vespertine uses the desktop flow). It gives you an API key and a shared secret.
2. Copy the template and fill it in. The copy is ignored by git:

   ```bash
   cp App/Config/LastFMKeys.xcconfig.example App/Config/LastFMKeys.xcconfig
   $EDITOR App/Config/LastFMKeys.xcconfig       # LASTFM_API_KEY = …   LASTFM_API_SECRET = …
   ```

3. Generate and build as usual (`scripts/generate-project.sh`, then Xcode or `xcodebuild`). `scripts/release.sh` picks the file up the same way, since the file is ignored and the tree stays clean.

Instead of the file, the two values can be given to the build: `xcodebuild … LASTFM_API_KEY=… LASTFM_API_SECRET=…`. They end up in the app's `Info.plist` (`VespertineLastFMAPIKey`, `VespertineLastFMSharedSecret`). A desktop app cannot keep a secret from the person who owns the copy; Last.fm's design accepts that, and the secret only signs requests. Do not commit either value, and never put them in a pull request or an issue.

An empty value, the `YOUR_…` placeholder in the template and an unexpanded `$(LASTFM_API_KEY)` all mean "no key".

## What happens

- **Sign-in** is Last.fm's desktop flow: `auth.getToken`, the browser opens `https://www.last.fm/api/auth/?api_key=…&token=…`, you approve, `auth.getSession`. Vespertine asks every two seconds for up to ten minutes while the page is open; Cancel stops it. It never sees your password. The session key is kept in the macOS Keychain (accounts `lastfm-session-key` and `lastfm-user`, service `org.szeremeta.vespertine.player`), next to the ListenBrainz token.
- **Now playing** (`track.updateNowPlaying`) is sent when a song starts, if "Show what’s playing now" is on. Nothing is queued for it.
- **A listen** (`track.scrobble`) counts when the song is longer than 30 seconds and has been listened to for half its length or four minutes, whichever is first, as Last.fm's [scrobbling rules](https://www.last.fm/api/scrobbling) say. Only listening adds up: a pause adds nothing, a seek neither adds nor takes away, a stalled poll (the Mac asleep) is not a listen, and a song that comes round again (repeat, or chosen again) is a new play with its own time. Each song of a gapless run and each track cut from a CUE sheet's file is a play of its own, with its own length and track number. The time sent is when the song started. A song without an artist or a title (or with "Unknown Artist") is not sent. Songs a control app sends to Vespertine are not sent.
- **What is sent:** artist, title, album, album artist, track number, duration and the MusicBrainz recording ID, each only when the library knows it, and `chosenByUser`.
- **The queue** is a file in the library folder (`LastFM/queue.json`, written atomically). A listen is saved before anything is sent, sent in batches of up to 50 oldest first, and kept until Last.fm answers for it. It survives a quit, a crash and days without a network, and is sent at the next launch. Last.fm ignores listens older than 14 days, so the queue lets go of those and logs it. A failed call waits 30 s, then doubles, up to an hour; "too many calls" waits 5 minutes first.
- **Errors** (https://www.last.fm/api/errorcodes): 9 (invalid session) signs out and Settings asks to connect again; what is waiting is kept for the same account. 11, 16 and 8, and no answer at all, are retried with the wait above. 29 backs off. 10, 13 and 26 (the application's key is refused) keep everything and try again every hour. A batch Last.fm rejects as a whole (6, 7…) is sent play by play, so one bad play cannot hold back the others; a play that is refused alone is dropped and logged. Listens Last.fm accepts but ignores (an artist it filters, a time out of range) are logged with its reason and not retried. The log is the unified log, category `lastfm` of `org.szeremeta.vespertine.player`.
- **Sign Out** removes the session and the queue. If the same account connects again after Last.fm refused the session, the queue is sent; plays queued for another account are dropped, never sent to it.

## Tests and checking it

```bash
swift test --package-path Packages/VespertineRemoteKit --filter VespertineLastFMTests
```

The tests use a pretend Last.fm (`Tests/VespertineLastFMTests/MockLastFM.swift`): scripted answers, every request kept, a clock that moves when told. They cover MD5 and `api_sig` against reference values, the thresholds, pause, seek, repeat and CUE tracks, the sign-in, batching, the queue file and its recovery, backoff and every error code.

To look at Settings without an account, a debug build on a test library takes `-VespertineLastFMPreview signedOut|waiting|connected|queued|unreachable|slow|rejected|expired|failed` and shows the section in a window of its own (`-VespertineQALight YES` for the light appearance). It sends nothing.

The code is `Packages/VespertineRemoteKit/Sources/VespertineLastFM` (shared, plain Foundation) and, in the Mac app, `LastFMModel.swift` and `LastFMViews.swift`. The iPhone and iPad app does not send to Last.fm. Its own player (songs it plays itself from a Mac, a share or a folder) could use the same shared code, but its About text promises "no accounts … and connects only to the Macs you pair it with and the shares you add", so adding Last.fm there is a decision about that promise and the App Store's privacy details, not only about code. Songs the phone plays are not scrobbled by the Mac either: the Mac only counts what it plays.
