# Developing Vespertine

How to build Vespertine, run its tests, try it without your own music, and check playback on your own hardware. Commands run from the repository root unless they `cd` first. [CONTRIBUTING.md](../CONTRIBUTING.md) covers reports and pull requests.

## Building

```bash
brew install xcodegen
```

```bash
scripts/generate-project.sh && open Vespertine.xcodeproj
```

Or build from the command line:

```bash
scripts/generate-project.sh && xcodebuild -project Vespertine.xcodeproj -scheme Vespertine -configuration Release \
  -derivedDataPath build/DD -onlyUsePackageVersionsFromResolvedFile build
```

Last.fm scrobbling (Settings › Online › Last.fm) works in any build: the listener enters their own Last.fm API key and shared secret in Settings (one they already have; Last.fm makes new keys only for Pro subscribers since 1 December 2026). A build can also carry a key of its own in `App/Config/LastFMKeys.xcconfig`, which the listener's key overrides: [LASTFM.md](LASTFM.md).

Either way the app is signed ad-hoc ("Sign to Run Locally") with the hardened runtime on. Ad-hoc code has no Team ID, so these builds are signed with `App/VespertineLocal.entitlements` (and the helper with `Helper/VespertineSoundHelperLocal.entitlements`), which switch library validation off; otherwise the app stops at launch with "Library not loaded: @rpath/wavpack.framework … different Team IDs". A release never carries that: `scripts/release.sh` signs every framework, the driver, the helper and the app again with the Developer ID and the entitlements files without it, and checks each one.

Run the engine and library tests, and the analysis core's (it also builds on Linux):

```bash
cd Packages/VespertineKit && swift test
```

```bash
cd Packages/VespertineAnalysis && swift test
```

`scripts/audit.sh` runs everything above plus the app tests, sanitizer builds of the real-time C code and a release build.

The golden PCM tests (`GoldenPCMTests.swift`) render a fixed set of files (gapless pairs, 44.1/48/96 kHz, mono to 5.1, 16/24/32-bit and float, DoP, Dolby and DTS bitstream, a CUE sheet, a silent tail) through the engine's decode, convert, ring and render steps with no device, and compare SHA-256 hashes of the exact output with `Tests/VespertineAudioTests/Fixtures/golden-pcm.json`. A change that is meant to alter the output is re-recorded with `VESPERTINE_GOLDEN_RECORD=1 swift test --filter GoldenPCM`, and the pull request says why.

The FFmpeg decoders for disc and transport streams, Windows Media, DTS, TrueHD, DSD, TAK and Matroska/WebM audio ship prebuilt in `Packages/VespertineKit/Vendor/FFmpegDCA.xcframework`. With them is FFmpeg's TrueHD encoder, for packing PCM as Dolby TrueHD for receivers. To rebuild them from FFmpeg's release tarball (checksum-verified, only those decoders and that encoder enabled, with the small encoder patch in `scripts/patches` applied):

```bash
scripts/build-dts-decoder.sh
```

The AC-4 static library ships in `Vendor/VespertineAC4.xcframework`. Rebuild with `scripts/build-ac4-decoder.sh` from the repository root using Xcode, Python 3.12+ and Rust 1.101 with both Apple desktop targets. The script pins MacinDecode and verifies its ETSI table inputs. Normal Swift builds need no Rust installation. `scripts/publish.sh` attaches the MacinDecode and oadec source archives and the OpenJOC crate files to each release. `scripts/decoder-sources.sh <commit> <folder>` collects and checks them on its own; if an upstream is gone, put the file from an earlier release in the folder first.

From `Packages/VespertineKit`, run `swift test --filter 'ExpandedPlaybackTests|ContainerLibraryTests|ac4Renderer|AC4DeliveryTests'`. Set `VESPERTINE_AC4_DIR` to a local directory of playable raw or MP4 AC-4 files for full-track decode, level, seek and network metadata checks. Keep listening material outside the repo. The transport fixtures use 120 ms of 500/1500 Hz test tones at 96 kHz (Blu-ray LPCM) and the first 320 ms of the existing Dolby Digital and Digital Plus test signals remuxed into separate MPEG-TS streams.

The WavPack with DSD support (SFBAudioEngine's has none) ships prebuilt in `Vendor/WavPackDSD.xcframework`; `scripts/build-wavpack-dsd.sh` rebuilds it from WavPack's release tarball the same way. The new-format fixtures in `Tests/VespertineAudioTests/Fixtures/Formats` are described in the README beside them and made by the scripts in `docs/fixtures`.

### Stageweft

[Stageweft](https://github.com/vespertineapp/ac4-decoder) is Vespertine’s
own AC-4 decoder and speaker renderer. Place a trusted checkout of the
Stageweft sources at `../ac4-decoder` beside this repository before
opening the project. VespertineKit looks for its SwiftPM header there.
The package remains buildable without the sibling. If adding or removing
it in an open project, resolve packages again.

For playback, install Poppler (`brew install poppler`) and use Python
3.10 or newer to generate the private numeric data once on the Mac.
Run this from the Vespertine root.

```sh
python3 ../ac4-decoder/tools/books.py --fetch --output "$HOME/Library/Application Support/Vespertine/Stageweft"
```

The generator checks all four publications by digest. To use local copies,
replace `--fetch` with `--offline /path/to/publications`. The
[decoder build guide](https://github.com/vespertineapp/ac4-decoder/blob/main/docs/build.md)
lists the exact editions. The app never downloads the tables. Set
`VESPERTINE_STAGEWEFT_TABLES` in the process environment to use an
alternate directory, or set it to an empty string to disable this backend.
Keep the data out of the app bundle and source archives.

The presentation list can read language and associated audio flags
before the numeric tables are installed. The signal path names Stageweft
after a successful preflight of up to
4,096 sample frames. The decoder uses the existing local, cached network
or transport reader. It follows an unambiguous presentation ID, routes
active speakers by name and stores up to four exact seek states for
channels or two for a scene. It leaves level processing off. If setup,
selection, layout or priming fails, the existing decoder gets a chance
to open the track. If both fail and no version was requested, the worker
tries the remaining enabled presentations within the listing limit.
An explicit choice never falls through to another language. Estimated
IMS and HDMI keep their existing paths.
During playback an error stops the read. It never swaps decoders mid-song.

The portable integration check builds the actual worker and the decoder
together on macOS or Linux. It tests cancellation and compares every
output column with the original order on generated signals. Give it the
complete output of `tools/books.py`, including `tables.json`, to encode
those signals with the ETSI tables. It also follows the bundled A-JOC signal
from centre to top back right in 7.1.4 and 9.1.6. It checks levels,
silent speakers, the first sample of the move and an exact seek across
the transition on every output. Relative paths start in the directory
where you run the script.
The macOS run below additionally exercises Core Audio and requires the
signal path to identify Stageweft on that fixture.

```sh
python3 scripts/check-stageweft.py
export VESPERTINE_STAGEWEFT_TABLES="$HOME/Library/Application Support/Vespertine/Stageweft"
python3 scripts/check-stageweft.py
swift test --package-path Packages/VespertineKit --filter 'AC4OutputTests|AC4PresentationTests|AC4TransportTests'
```

A release that links Stageweft needs the exact corresponding decoder
source. See [the notices](../THIRD-PARTY-NOTICES.md#ac-4-and-e-ac-3-joc).

## Try it without your own music

`vespertine-demo` synthesizes an original demo library of 13 fictional albums in every supported container, including DSD64, a CUE-split album and a 24-bit album with one track that is really 16-bit:

```bash
cd Packages/VespertineKit && swift run -c release vespertine-demo ~/Desktop/VespertineDemo
```

To launch against an isolated test library, so your real one is untouched:

```bash
build/DD/Build/Products/Release/Vespertine.app/Contents/MacOS/Vespertine -VespertineDataDirectory /tmp/vespertine-test -VespertineAddSource ~/Desktop/VespertineDemo
```

For Dolby, DTS and TrueHD samples, [FFmpeg's FATE suite](https://fate-suite.ffmpeg.org/) has short clips of each (`ac3/`, `eac3/`, `dts/`, `dca/`, `truehd/`), and `Packages/VespertineKit/Tests/VespertineAudioTests/Fixtures` has tone files made with FFmpeg's encoders.

## Hardware verification

[VERIFICATION.md](VERIFICATION.md) explains how to check bit-perfect playback on your own hardware. `vespertine-probe` drives the real engine against a device and reads back what Core Audio actually did (nominal rate, physical format, hog owner):

```bash
cd Packages/VespertineKit && swift build -c release --product vespertine-probe
```

```bash
.build/release/vespertine-probe list
```

```bash
.build/release/vespertine-probe play "FiiO K11" 3 ~/Music/a.flac ~/Music/b.flac
```

Phase 0 of multi-DAC "speaker groups" (research only; nothing here is in the app or ships, the code is the `VespertineGroupProbe` target, which is not a package product) adds three read-only or dev-only probe commands:
- `group-info <leader> [<follower> …] [--json]` reads, for each output device, its clock domain, rates, reported latency and safety offset, and who holds it exclusively, and says which followers a private aggregate would have to drift-correct. It plays nothing.
- `group-play <leader> <follower>[,…] <file>…` builds a private aggregate of the devices, sets and reads back each member's own rate, plays through the real engine and compares what the engine claims with what each member reports. It needs `VESPERTINE_GROUP_PROBE=1`, takes only virtual devices unless `--real-hardware` is given, and puts everything back on exit.
- `group-skew <leader> <follower> --mic <UMIK>` plays a timing chirp from each device, records it with one microphone N times and reports the follower's arrival against the leader's and its spread from start to start. `--control` plays every chirp from the leader, to show the method's own zero. The follower's chirp is played 11 dB louder (cut to the channel's headroom), is accepted by how far it stands over its window's floor rather than the normalised score, and a run 100 frames or more from the median of its lead-in is listed as EXCLUDED and left out of the figures and the verdict.

The opt-in loopback tests (`VESPERTINE_GROUP_LOOPBACK=1 swift test --filter GroupPlayLoopback`; `--filter GroupAdvanceLoopback` plays a queue on a group and checks that it moves on by itself, `VESPERTINE_GROUP_EXCLUSIVE=1` holding the devices) need "Vespertine Loopback" and "BlackHole 2ch" (or the device named by `VESPERTINE_GROUP_FOLLOWER`), both unused by other apps.

`vespertine-library` runs the same library code from the command line:
- `find` lists folders with music;
- `hires` lists every hi-res file;
- `search <term>` searches tags;
- `import --library <dir> --into <dir> <files…>` imports;
- `enrich --library <dir> [--apply high|all]` enriches;
- `import-server-analysis --library <dir>` imports a share's server analysis results.

`gapless <device> <files…>` plays a queue and reports hand-offs and underruns. `analyze <files…>` runs the analysis (`analyze-json` prints it as JSON, for comparing with `vespertine-analyze file`); `forensics <files…>` prints its raw measurements as a table; `restore-test <device>` checks the quit options that hand a device back.

`scripts/qa-run.sh` and `App/Sources/App/DeveloperHooks.swift` hold the launch arguments used for visual QA. They can open albums, artists and genres, start playback or a shuffle, set any page's filters, select inspector tabs and render windows to PNG, which works even while the screen is locked.

## The web remote

The page a paired browser gets (Settings › Remote › web browsers) is three files in `App/Resources/Remote`: `RemoteWeb.html`, `RemoteWeb.css` and `RemoteWeb.js`. `RemoteWebPage.swift` puts the style and the script into the markup and sends them as one page, with its words taken from the String Catalog in the Mac's language (the page has no words of its own: add a key to `RemoteWebPage.strings` and use it as `L.key`). `RemoteWebServer.swift` serves it, the manifest and the home-screen icons, and answers `/session`, `/pair`, `/events`, `/command` and `/artwork`. Commands are the remote protocol's own (`Packages/VespertineRemoteKit`), so anything the page can ask, the iPhone app can too.

To work on the page without the app, `tests/web-remote/mock-mac.mjs` is a pretend Mac with a small made-up library. It builds the page from the same three files and listens on this computer only:

```bash
node tests/web-remote/mock-mac.mjs --port 47821            # add --lang de, or --unpaired to see the pairing screen (code 123456)
```

Two more scripts drive it in a headless browser with Playwright (the website's copy is used: `cd site && npm ci && npx playwright-core install chromium webkit`, or set `PLAYWRIGHT_CORE` to another copy's folder):

```bash
node tests/web-remote/check.mjs                            # pairing, transport, sliders, queue, library, playlists, search, in Chromium and WebKit
```

```bash
node tests/web-remote/shoot.mjs shots                      # screenshots at phone sizes, dark and light, and in German, Arabic and Japanese
```

## The iPhone and iPad remote

`RemoteApp/` is the remote that controls Vespertine on a Mac (Settings › Remote); `Packages/VespertineRemoteKit` holds the protocol and the phone's side of it.

```bash
swift test --package-path Packages/VespertineRemoteKit        # protocol, pairing, sessions and routes, on the loopback
xcodegen generate --spec RemoteApp/project.yml
xcodebuild -project RemoteApp/VespertineRemote.xcodeproj -scheme VespertineRemote \
  -destination 'platform=iOS Simulator,id=<UDID>' CODE_SIGNING_ALLOWED=NO test   # the app's own tests
scripts/shoot-ios.sh <UDID> build/ios-shots                    # every screen, from the built-in demo
```

- **Reaching a Mac.** Bonjour finds a Mac on the same network. A paired Mac can also have a typed address (its Tailscale name, say), and the phone remembers where the Mac last answered. A session tries all of them, each a little after the one before, and uses the first that answers (`RemoteSession`, `SavedPairing.routes`). The Mac listens on a fixed port, 47821 (`RemotePort`; the web remote has 47820): it saves the port it got in `Remote/port` beside `server-id` and tries that one first on every start, so a saved address keeps working across restarts of Vespertine. When something else has it, the Mac takes the next free one of the 20 from 47821 up (then any port the system gives) and says which in the Bonjour TXT record (`port`). The phone keeps an announced port against its saved addresses (`SavedPairing.noting(advertisedPort:)`), tries each saved host at 47821 as well, and a typed address without a port borrows the port from the last connection. A pairing made before the port was fixed gets through at 47821 after one reconnect, with or without Bonjour.
- **Cover Flow** (`CoverFlowLayout`, `CoverFlowView`) shifts its perspective with the device's tilt, read from Core Motion only while it's on screen (`TiltSensor`, `TiltFilter`). With Reduce Motion on it lies flat and doesn't follow the device.
- **The record in Now Playing** (`VinylView`, `VinylGeometry`) turns with the playback position the Mac reports. It isn't drawn from the sound: the phone hears none of it.
- **Screenshots and trying screens** in the Simulator use the debug-only launch arguments in `RemoteApp/Sources/LaunchOptions.swift` (`-VTDemo YES -VTScreen coverFlow -VTTilt "0.9,0.6"`): the Simulator has no gyroscope, so `-VTTilt` stands in for one.
- `docs/design/ios-icon-proposals/` holds icon proposals drawn by `scripts/make-ios-icon-proposals.swift`. They aren't the app's icon until one is chosen.

## Website

The website (vespertineapp.com) is an Astro site in `site/`: `cd site && npm ci && npm run dev`. Its version, download link and "What's new" come from the GitHub releases at build time, and publishing a release rebuilds it, so a release needs no website edit. Feature, format and FAQ wording lives in `site/src/data/content.ts`; keep it in step with this folder's docs. [site/README.md](../site/README.md) has the rest.


### Native AC-4 file delivery

Set `VESPERTINE_AC4_NETWORK_FILE` to an unprotected AC-4 M4A or MP4 to compare its bytes through the loopback UPnP player. The checked-in MP4 stub verifies only delivery, including the case where the local decoder cannot open a presentation. The player must advertise `audio/mp4;codecs=ac-4` or an exact first-presentation codec string, parsed from the `dac4` box following [ETSI TS 103 190-2 Annex E](https://www.etsi.org/deliver/etsi_ts/103100_103199/10319002/01.03.01_60/ts_10319002v010301p.pdf). Raw streams require a matching raw audio type. A generic MP4 declaration or wildcard does not enable AC-4. Receiver limits and requested processing still apply. This path serves files over HTTP. It does not send IEC 61937 bursts to Mac audio devices.

### AC-4 rendering and HDMI

Run `swift test --package-path Packages/VespertineKit --filter 'AC4OutputTests|AC4DeliveryTests'`. The synthetic A-JOC stream has eight independently positioned tones and one LFE. Its centre object moves to top rear right. Tests cover the timed move, seeking, the decoded 7.1.4 mask, FLAC delivery in stereo, 5.1 and 7.1, the original file over UPnP and both carrier rates through the output converter. The decoder rebuild also runs the Rust tests.

**Local playback.** The [pinned scene decoder](https://github.com/SakuzyPeng/MacinDecode-AC4-Core/tree/v0.3.0) reconstructs the first supported A-JOC presentation at index zero. The speaker renderer uses normalized Cartesian positions, equal-power distribution, gain, object size, snap, elevation and zone constraints. Updates apply at their sample offsets and ramps retain their state across frames. The LFE is routed separately. The labelled 7.1.4 mix then follows the existing speaker or spatial output path. The speaker model is experimental. It has no Dolby reference match. Screen and depth compensation, per-object binaural metadata, direct objects, mixed presentations and some A-JOC modes including static downmix remain unsupported. IMS plays as compatible stereo unless Spatialize stereo is on for the output, which enables the experimental IMS estimate described in [VERIFICATION](VERIFICATION.md#immersive-playback-on-mac). This renderer does not process TrueHD or E-AC-3 objects.

**Receiver mode.** Only a whole file on a single HDMI stream explicitly enabled for receiver output can use this path. The experimental driver contract is a fixed-width `ac-4` stream with two interleaved 16-bit little-endian words per frame, both physical and virtual, with exclusive access and confirmed rate. There is no known compatible Mac driver in the test set. An MP4 codec identifier, a generic IEC format or a PCM-capable display alone cannot enable it. If the driver declines the format, a supported presentation plays locally. A file that needs the receiver fails explicitly.

**Framing.** The reader checks timing, frame sizes, sync and any CRC before choosing a rate. It keeps raw sync frames or wraps MP4 access units in AC40 headers. The payload includes the sync frame. Normal mode uses the base rate and Pd in bits. HBR4 uses four times the rate and Pd in bytes. The data types are 0x18 and 0x38 with the frame rate code in Pc. Fractional rates round burst boundaries to the nearest carrier frame, using the sequence counter for phase and continuing it across resets. See [IEC 61937-14](https://standards.iteh.ai/catalog/standards/iec/a8aa949a-77a7-4a7f-98ac-b122ddee5928/iec-61937-14-2017), [ETSI TS 103 190-2](https://www.etsi.org/deliver/etsi_ts/103100_103199/10319002/01.03.01_60/ts_10319002v010301p.pdf) and [ICL Forge's notes on the two interpretations](https://iainchesworthlabs.github.io/iclforge/verification/). HBR16 and low-delay modes are outside this implementation. Seeking starts at an independent frame. The carrier preserves complete frames, so it may include a final fraction of a millisecond rounded away in the movie timeline.

**Hardware verification remains open.** Check the advertised formats first. Use an isolated HDMI analyser before monitoring with speakers. Confirm the non-audio flag, payload, receiver lock, sample clock, channel identification, seek and recovery after a cable change. Keep ordinary PCM outputs out of this test. A byte match alone cannot demonstrate a physical link or a particular receiver's object rendering.

### Comparing objects and channels

For a local scene with two working presentations, the signal path offers **Automatic**, **Objects** and **Channel mix**. Automatic is `SceneMix.off`: no comparison, ordinary playback and recovery. Call `PlaybackEngine.setSceneMix(_:)` to select one. `SignalPath.sceneMix` is the requested selection, or nil when unavailable. The selection belongs to the playback engine and carries across tracks and output changes. A damaged scene falls back automatically. A receiver, system renderer or network read-ahead decoder has no comparison control.

Both alternatives use the same packets and speaker layout. On the decode worker, compare their K-weighted power over aligned 50 ms blocks at 48 kHz, excluding LFE. Scale all channel samples together between half and twice unity. Hold the estimate during silence. Gain changes and switches take 240 frames. Reversing during a switch continues from the current blend. With the comparison off the engine queues output as for any other file, up to the whole ring (about 21.8 s at 48 kHz). While a mix is chosen it keeps 350 ms or four device buffers, whichever is longer. For a choice made with a deep queue, the decoder returns a second decoder of the same file that has decoded up to the playhead plus that short lead with the comparison on (`SceneMixDecoding.continuation(at:)`). The engine then takes back what is queued past that frame (`nrt_ring_rewind`) and swaps the decoders. The JOC decoder does this for raw streams with no damage so far: a fresh renderer started two packets early gives the uninterrupted decode's samples from the switch on, so nothing is repeated, lost or moved. Dolby Digital Plus output passes through `PeakGuardDecoder`; around a decoder that can compare it is `SceneGuardDecoder`, which compares as that decoder does. Its continuation starts the inner decoder at the same phase of the limiter's look-ahead ring: a look-ahead before the latest point, up to the frame, where the limiter was at rest, or else about 200 ms plus four look-aheads before the frame. It then runs a limiter of its own up to the frame: from there the samples are the running guard's bit for bit, and the frames turned down before the frame are counted once. The level matching runs on the mixes before the guard. If the decoder can't, or preparing took so long that the playhead came within 0.1 s of the frame, nothing is taken back. The same applies during a transition and once the song has been decoded to its end: the queue plays out before it, without a gap, and `SignalPath.sceneMixPending` stays true until the output reaches the choice. In simulated output choices made with a deep queue were heard after about 0.35–0.45 s, and later switches within 0.41 s (`SceneMixLatencyTests`). The meter runs before output folding and room processing. This match cannot guarantee equal loudness after those stages.

Off uses ordinary recovery. Comparison adds no packet decoder. Seeking with comparison active can replay a long history. Run `SceneMixTests` with the scene fixture described below for both codecs. `SceneLongTests` repeats the fixtures into three-minute inputs and measures loudness in 10 s windows, switches, decode time, memory and damage at several places; it takes minutes, so it runs only with `VESPERTINE_LONG_SCENES=1` (and writes its figures to the folder named by `VESPERTINE_LONG_OUT`). The tests compare against separate channel decodes and the packet renderers, include rapid changes, and use simulated output for transport checks.

### Recovery during object playback

Run `swift test --filter 'SceneRecoveryTests|SceneRegressionTests|TrueHDObjectTests|TrueHDSeekTests|JOCPlaybackTests'` in the engine package. Set `VESPERTINE_TRUEHD_SCENE` to the local scene described in `TrueHDScene.swift`. The tests work on temporary copies. Keep the original out of version control.

The decode worker feeds the selected access unit to both decoders. It aligns their output by sample count before trimming an MP4 edit. A 240-frame holdback allows a five-millisecond linear crossfade over the last valid object samples. The channel mix uses the speaker mask, the app’s bed router and a fixed gain measured on overlapping audio, limited to half through twice unity. During the first tenth of a second the mix uses unity gain to avoid matching a startup ramp. Receiver output still uses the original packets.

An all-zero field the size of a previous update can leave stale object positions behind. This also triggers the handoff. After a failure the channel mix continues while a fresh renderer starts on intact packets after the fault. A lossless major sync can restore audio configuration without carrying object metadata. Keep supplying checked units until a later sync produces a complete object block. JOC candidates need complete six-block units with valid CRCs. A missing packet, concealed audio or an incomplete clock keeps the fallback in place.

Require at least 6,144 consecutive object frames before considering a return. For the lossless stream, wait for another major sync. Before committing, buffer and check the 240-frame reverse fade, at least 6,144 frames of object playback and 240 frames for another possible handoff. An interrupted check releases the corresponding channel samples. Before fading back, compare the level of the held window with the channel mix at the frozen gain, without LFE. Return only within 1.5 dB; on the test scenes exact returns differed by up to 1 dB. A window whose channel mix is below −70 dBFS cannot be judged: it plays as channels and a later window is judged. Allow up to three charged attempts per track timeline, of at most two seconds each. A later attempt needs a second on channels and a stricter comparison. [BEDHOLD.md](BEDHOLD.md) gives the rules and the measurements. Once the attempts are spent, further damage stays on the channel mix until the track ends. These checks establish continuity and packet integrity within the decoder's limits. They cannot detect every corruption or prove agreement with unavailable object metadata. A wrong position or trim that keeps the overall level within 1.5 dB passes.

A seek is heard at once however far into the file it goes. The renderer starts only at the start of the stream: trims and programme state may come once, before any later point. A fresh renderer started at a major sync of the test scene matched the render from the start within 0.15 s, but a real stream need not repeat them, so the renderer is never started mid-stream. For a seek more than four seconds ahead of the render, or back past it, the engine keeps the decoder and seeks it in place. The decoder plays the stream's own channel mix from the new place (`TrueHDChannelLead`), routed as after damage. It is placed with the demuxer index of the first reader and decoded from the major sync before the frame. Its level is the one measured on this song before the seek. Without one, it is the level the catching-up render measures, unity until then, changed only at 50 ms block starts with a 5 ms ramp. Meanwhile one render from the start decodes on a background thread (`TrueHDCatchUp`). It runs one at a time on a serial queue, stops one second past the channel mix and is cancelled within a quarter second of song when replaced or when the song closes. A later seek reuses it if it hasn't passed the new place. Where it reaches the playhead it takes over with the 5 ms fade and its comparison state. From there the samples are those of playing through. While the channel mix plays, the engine keeps the short queue it uses for a chosen mix, so the objects are heard within about half a second of their return. The signal path names the channel mix (`channelMixHeard`) and the handoff is not counted as damage, so it does not use one of the track's attempts. During a slow seek the engine reports the target position. A seek up to four seconds ahead decodes on in the render that plays. Exports and analysis still decode the render up to the frame before a seek returns. If audio itself is missing, neither decoder can recover the original samples. A short whole-unit jump in the TrueHD restart clock can restore timing from that restart onward. Very short gaps use interpolation when both neighbours are available. Resynchronising over whole erased constant-size raw JOC frames preserves their duration as silence. An actual deletion with no clock or surviving bytes cannot be timed reliably. AC-4 A-JOC currently exposes only an LFE bed alongside the objects. It has no standalone full mix for this handoff.

### Dolby E in PCM

The experimental switch in Surround formats defaults to off. The local player checks a PCM pair for SMPTE 337M and uses the bundled FFmpeg Dolby E decoder. It checks the burst type, error flag, word count, sync, configuration, sample rate and decoded frame shape. It checks the track before playback and keeps one decoded video frame at a time. This adds startup time. The generic file decoder cannot bypass the switch.

The supported subset is a seekable 48 kHz carrier up to twelve hours, with at least two bursts, 16, 20 or 24-bit payloads and fixed 24 or 25 fps timing. Each burst represents 1,792 native samples at 43,008 or 44,800 Hz respectively. The normal output converter handles the device rate. Programme configuration 11 has one 5.1 mix. Configuration 0 defaults to the main 5.1 mix and uses audio stream index 1 for the stereo pair. The first preamble must fall within the first video frame. The decoder refuses longer lead-ins, other configurations and fractional video rates.

Run `swift test --filter 'DolbyETests|DolbyEProgrammeTests'` in the engine package. Generated bursts exercise framing, timing and refusal. Other test bursts carry a single nonzero transform coefficient in each segment of one coded channel. They check that programme selection isolates the expected plane and that seeking preserves the samples. The generated checksums are placeholders. Real programme audio, inter-programme channel order and level have no reference check here. FFmpeg skips the segment CRC words even when CRC checking is requested. Do not rely on it to catch a changed checksum. Keep this feature experimental pending independent integrity checks and comparison with identified programme recordings.
