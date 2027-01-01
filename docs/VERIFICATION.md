# Checking that Vespertine is bit-perfect on your hardware

“Bit-perfect” is a claim you can check, not something to take on trust. This page covers:

- what Vespertine means by it,
- what the app reads back from macOS to decide it,
- the automated tests behind it,
- and three ways to confirm it on your own DAC, the last of which needs no software from us at all.

## Tested hardware and experimental paths

PCM playback has been tested up to 768 kHz and DSD256 on a Fosi Audio ZD3, and up to 384 kHz and DSD128 on a FiiO K11 (developer reports; see docs/DEVICES.md). Integer mode has been checked on the FiiO K11. Playback has also been checked on AirPods Max over USB-C and Bluetooth and on MacBook Pro speakers. The Intel build has run under Rosetta, not on an Intel Mac. DSD512 over DoP has not been tested on hardware. DSD64–512 file decoding is not proof of native DSD output at every rate.

[Tests with prerelease 1.5 builds](RECEIVERS.md) verified receiver input on the Onkyo TX-NR717 and Pioneer SC-81. The Onkyo played TrueHD encoded in advance. The Pioneer tests also covered **Keep speakers in place**, coming in 1.5. A microphone checked stereo order at the left earcup. The [earlier process tap](DEVICES.md#onkyo-tx-nr717) checked samples at the Mac. The FiiO KA15 log shows USB carrier rates. Multichannel USB DACs remain untested.

Automated routing tests include a six-channel aggregate device. FFmpeg checks the IEC 61937 carriers. The [TrueHD packing tests](../Packages/VespertineKit/Tests/VespertineAudioTests/TrueHDPackingTests.swift) compare decoded samples with the PCM input. Those checks do not establish receiver or interface compatibility. Use the receiver display to check format recognition and the speakers to check placement.

## What the claim covers

Vespertine shows **BIT-PERFECT** only when every sample of the file reaches the device's input unaltered. That requires all of the following, checked on each track (`SignalPath.isBitPerfect` in `Packages/VespertineKit/Sources/VespertineAudio/SignalPath.swift`):

- **The source is PCM** and plays at its own sample rate. Nothing is resampled and no DSD is converted to PCM.
- **The device runs at that rate.** Vespertine switches the device's nominal rate and reads it back from Core Audio. It doesn't trust its own request.
- **The device's physical format holds the whole sample.**
  - An integer DAC needs at least the file's bit depth.
  - A float device needs a full 32-bit float.
  - In the normal float pipeline, up to 24 bits pass through exactly. 32-bit integer files need **integer mode**, which sends 32-bit integers to DACs that offer an integer format.
- **No gain is applied anywhere in software.**
  - Volume is either the DAC's own hardware control or fixed.
  - Digital volume must be off or at exactly 0 dB.
  - ReplayGain must be off or at 0 dB.
- **No spatial or channel processing is applied.** Every channel of the file goes out unmixed (a 5.1 file may go to eight outputs, the two it has nothing for silent), and the device has at least as many channels as the file.
- **Nothing else is mixed in.**
  - Either Vespertine has the device to itself (exclusive "hog" mode),
  - or no other app is playing to it at the same moment.
- **The device class can be bit-perfect at all.**
  - Bluetooth devices never can, because macOS re-encodes the audio for the radio link. AirPlay can't either. For these, Vespertine says what it does instead: resampled, spatialised, and so on.
  - The one exception is AirPods Max with the USB-C cable connected. macOS keeps listing them as a Bluetooth device, but the audio runs over the cable as lossless 24-bit / 48 kHz. Vespertine detects the cable through the IORegistry (`DeviceProfile.swift`) and treats 48 kHz files as bit-perfect on that device. This is the one claim on this page that a loopback test can't confirm, because AirPods have no digital output: it rests on Apple's description of the USB-C path, and on what the app reads back.

If any condition fails, the badge says what changed instead of BIT-PERFECT. DSD over DoP and the Dolby/DTS bitstream path have their own badges and their own conditions (`NATIVE DSD · DoP`, `BITSTREAM · …`).

## 1. What the app reads back

Open the inspector's **Now Playing** panel. Its **Signal Path** section lists each step from file to device. The device values are read from Core Audio after playback starts:

- **Nominal rate.** The device's current sample rate (`kAudioDevicePropertyNominalSampleRate`).
- **Physical format.** What the device's output stream is really running: integer or float, bit depth, channel count and rate (`kAudioStreamPropertyPhysicalFormat`).
- **Exclusive or shared.** Exclusive means Vespertine holds the device in hog mode (`kAudioDevicePropertyHogMode`). The probe prints the owning process ID, which should be Vespertine's own.
- **Volume stage.** Hardware, fixed, or digital. Digital shows its dB.

The same readback is printed by the command-line probe (see below). You can also compare it with **Audio MIDI Setup** while a track plays: the device's format there should match the file's rate.

## 2. The automated tests

Run `swift test` in `Packages/VespertineKit`. The tests that bear on bit-perfection play generated signals through the real engine code and compare the output sample for sample. They don't compare levels or spectra.

| Test | What it proves |
|---|---|
| `RingBufferTests` “Unity gain is bit-transparent for every 24-bit value pattern” | the float path carries every possible 24-bit sample unchanged at unity gain |
| `RingBufferTests` “Integer mode copies every 32-bit word untouched…” | integer mode passes each 32-bit word through, including patterns that would be NaN as floats |
| `IntegerModeTests` “A 32-bit integer source reaches the output word for word”, “A 24-bit source arrives as its samples in the top 24 bits, nothing added” | the integer path end to end, from decoder to output buffer |
| `DSDTests` “DoP from the raw stream carries the DSD bits exactly, with alternating markers” | DSF and DSDIFF DSD bits survive DoP packing exactly, and the markers a DAC looks for alternate correctly |
| `BitstreamTests` “The carrier for a file holds its frames exactly, at the right rate” | Dolby frames go out byte for byte inside the IEC 61937 carrier; DTS CDs go out as stored |
| `StreamingTests` “Moving to the local copy mid-track continues sample for sample” | switching from the network share to the cached copy mid-track doesn't drop or repeat a sample |
| `RingBufferTests` “Muted, the output is silent at once…” and “Rebuffering holds in silence without consuming…” | mute and rebuffering never alter or skip music; they only insert silence where playback is actually held |

Tests that use real hardware are opt-in, because they open your audio devices (`HardwareAuditTests`):

```sh
VESPERTINE_HARDWARE_TESTS=1 swift test --filter HardwareAuditTests
VESPERTINE_HARDWARE_TESTS=1 VESPERTINE_INTEGER_DEVICE="<part of your DAC's name>" swift test --filter HardwareAuditTests
```

The integer-device test plays a 32-bit source to your DAC. It passes only if the device's physical format reads back as 32-bit integer and the signal path reports BIT-PERFECT. The rate-change test plays a 96 kHz file in shared mode, switches the device to 48 kHz behind the engine's back (as Audio MIDI Setup does), and passes only if the song keeps its speed and the signal path names the rate the device really runs at; it uses the DAC named in `VESPERTINE_INTEGER_DEVICE`, or the built-in output. The hardware tests play silence or near-silence, so they're safe to run with speakers connected; quit Vespertine first, since a device it holds exclusively can't be opened or switched by the tests.

## 3. The probe

`vespertine-probe` builds with the package (`swift run vespertine-probe …` in `Packages/VespertineKit`).

```sh
vespertine-probe list
vespertine-probe play "<device name or UID>" 20 <file> [file…]
vespertine-probe watch 30
vespertine-probe doptest "<DoP DAC name>"
vespertine-probe loopback --full --json loopback.json
```

- **`list`** shows every output device with:
  - transport (USB, built-in, Bluetooth…),
  - whether its class can be bit-perfect,
  - the sample rates and physical formats it offers.
- **`play`** plays the files on the device for the given number of seconds. It then prints the signal path Vespertine computed, next to an independent Core Audio readback of nominal rate, physical format and hog owner, so you can check that the two agree.
- **`watch`** prints every device's volume and the system output whenever they change. Use it to catch another app or macOS changing the device mid-play.
- **`doptest`** plays DSD over DoP on the device (it turns DoP on for it, and writes two DSD64 test files of soft pings if you give it none). It pauses, seeks and skips on a schedule, prints what to listen for at each step, and checks that the device keeps running through them. The DAC should stay in DSD the whole time: no click, no missing ping. Only the resume after the last, long pause (the device is let go after `VESPERTINE_RELEASE_AFTER` seconds, 15 by default) and the stop may click.
- **`loopback`** runs the [loopback test](LOOPBACK.md) unattended through a virtual loopback device and writes JSON. It is a software-path check: it shows that the decoder, the engine and Core Audio deliver every sample, not what a DAC receives.

## 4. Checking it outside Vespertine

These methods don't depend on anything Vespertine reports.

**DTS-CD or DoP indicator test (no extra hardware beyond what you own).**

The [Onkyo display](DEVICES.md#onkyo-tx-nr717) identified both 14-bit and 16-bit DTS in WAV. The [Pioneer input report](RECEIVERS.md#pioneer-sc-81) identified raw and Matroska DTS.

- A DTS-encoded audio CD rip (a `.wav` that is really a DTS stream) only turns into surround on an AV receiver if the stream arrives unprocessed. Any gain change, dither, resampling or mixing scrambles it, and the receiver plays white noise or refuses the stream.
- Use a receiver that supports DTS and start at low volume. Enable **Send Dolby and DTS to a receiver** for that output. Play a DTS CD rip and check for DTS on the receiver. With the switch off Vespertine decodes the rip. Recognition checks the route. Use the null test below to compare samples.
- The same principle works with DSD: a DAC lights its DSD indicator for DoP only when the DoP marker bytes arrive untouched. Any gain or resampling destroys them, so a lit indicator rules out processing (the DAC checks the markers, not every DSD bit).

**Digital loopback null test (the rigorous one).**

1. Connect a digital output (S/PDIF optical or coaxial, or an audio interface's digital out) to a digital input. That can be a second interface or the same interface's own input.
2. Play a test file from Vespertine to the output while recording the input at the same sample rate and bit depth, for example in Audacity or with `sox`.
3. Trim the recording to the start of the file and subtract it from the original: invert one and mix, or use `sox -m -v -1`.

A bit-perfect path nulls to digital silence, every sample exactly zero. Any residual means something in the chain changed the audio. Remember the S/PDIF link itself carries at most 24 bits.

**Hash comparison (same setup).**

1. Record the loopback to a WAV at the file's format.
2. Cut both to the same sample range.
3. Compare checksums of the raw sample data (for example with `ffmpeg -i x.wav -f s24le - | shasum`). Equal hashes mean identical samples.

## What bit-perfect doesn't cover

- **It is a statement about the samples, not the sound.** It says nothing about the DAC's analogue output quality.
- **macOS limits.**
  - Bluetooth links, AirPlay and spatial audio are never bit-perfect, and Vespertine says so. (AirPods Max on the USB-C cable are not on the Bluetooth link; see above.)
  - In shared mode, another app playing to the same device gets mixed in. Vespertine looks for this about once a second, through Core Audio's list of processes that are playing to the device (`DeviceControl.otherProcessesPlaying`), and drops the badge when it finds one. A sound shorter than that can slip past, and so can anything Core Audio doesn't list. Exclusive mode prevents mixing altogether.
- **Network outputs (beta).** A network player (UPnP) or an AirPlay receiver that Vespertine sends to is never `BIT-PERFECT`: its badge says what was *sent* (`BIT-PERFECT · 24/192 SENT`, `BIT-PERFECT · 16/44.1 SENT`, `CONVERTED · 16/44.1 SENT`), and the last step of the signal path says "not verified". An AirPlay receiver also follows this Mac's clock by adding or dropping samples, and may apply its own volume, so even a stream sent unchanged isn't promised unchanged at its DAC. On shairport-sync, the pipe backend (no interpolation) and the `sdsc`/`odsc` metadata are the way to check.
- **What happens inside the device.** macOS tells an app the format it sends to a device, not what the device does with it. A DAC's own hardware volume is not counted as changing the samples (that is the point of using it), and any DSP in the DAC, the headphones or the speakers is invisible to Vespertine.
- **The float path.** Files wider than 24 bits are rounded unless integer mode is on and the DAC offers a 32-bit integer format.

If your measurement disagrees with what Vespertine shows, please open an issue with:

- the `vespertine-probe play` output,
- your device,
- the file's format.

## Disc streams and AC-4 on Mac

The automated transport stream fixtures check 24-bit 96 kHz stereo LPCM, channel order, seeking and the selected Dolby Digital or Dolby Digital Plus stream's carrier against the same elementary stream. In a separate local comparison, all 18 excerpts (six M2TS, five AOB and seven VOB) yielded identical interleaved Float32 samples to the FFmpeg CLI for the selected stream, with Dolby dynamic range compression disabled on both sides. This checks demuxing and sample conversion against the same decoder family. It cannot establish full-disc continuity or receiver lock.

For AC-4, set `VESPERTINE_AC4_DIR` to a local folder of unprotected test tracks and run `swift test --filter 'ExpandedPlaybackTests|ContainerLibraryTests'` in `Packages/VespertineKit`. The opt-in checks cover library metadata, duration, level, end of stream and a midpoint seek compared with sequential playback. The seek check compares 4096 frames on every channel: sample by sample below 4 kHz (within 0.00001) and by energy above it (within 0.5 dB). A-SPX rebuilds the top band with noise and tone phases that carry on from frame to frame, so a decode started at a later I-frame has other noise there. In two local tracks the difference above 4 kHz stayed the same with 0 to 10 seconds of preroll; below 4 kHz the outputs matched. With `VESPERTINE_AC4_REPORT` set to a file as well, `swift test --filter AC4CorpusTests` appends one JSON line per track (or only `VESPERTINE_AC4_FILE`): whether it opens and the message if not, the speaker layout, length, peak and RMS per channel, NaN and clipped samples, speed and peak memory, and five seeks checked the same way, for the normal output and the 7.1.4 estimate. `VESPERTINE_AC4_REFERENCE` (a folder) also saves the first 30 seconds as Float32 with a JSON note. Each row also has the guarded peak and `limitedFrames` (output frames turned down so they would not clip), and the same decode without the guard (`unguarded`). With `VESPERTINE_AC4_EXTRACTS` set to a folder of AC-4 streams extracted from transport streams by another tool (named `<stream file>.pid<PID>.ac4`), `AC4TransportCorpusTests` plays each one and the same stream inside its transport stream and requires the same samples, or the same message. `AC4PresentationTests` lists the presentations of each track with several: every listed version must decode, the default must be the first version, and the versions must differ and be named apart. Without local files, `AC4VersionLibraryTests` makes a stream with two presentations from the test fixture and checks that the library keeps the file's own track, with its rating, play count and playlist, both on a fresh scan and when a library made before the versions existed reads the file again. `AC4TransportTests` also checks that listing a long transport stream reads only its start, that opening it reads it once and can be given up, and that opening a long transport stream or raw `.ac4` file doesn't keep what it read in memory. The IMS tracks tested played through as stereo PCM. This is a playback and seek check, without a Dolby reference decode or an immersive rendering comparison. AC-4 is lossy and the output does not qualify for the bit-perfect badge.

## Immersive playback on Mac

Run `swift test -c release --filter 'SceneRegressionTests|TrueHDObjectTests|TrueHDSeekTests|JOCPlaybackTests|IMSSpatialTests|AC4OutputTests|AC4DeliveryTests'` in `Packages/VespertineKit`. The tests include generated tones and simulated devices. On hardware, check the signal path and the receiver's own input display separately.

- **TrueHD Atmos.** The [synthetic scene](https://github.com/blast1see/oadec/tree/8f47ba17708561dd12dd1b47a92db77ca38af2b2/crates/oadec-cli/tests/fixtures) is the unmodified `authored-scene.mlp` (SHA-256 `d782d604093578e8c73a190e37ef7a6f7a4b5b7421cfaa274f9bfd406b026061`). It was made with Dolby Encoding Engine and is not kept in this repository. Run `scripts/fetch-truehd-scene.sh` and export the `VESPERTINE_TRUEHD_SCENE` it prints. Without it these tests are skipped. Packet timing, damage and Matroska stream selection use the FFmpeg-encoded `truehd-tones.thd` and always run. The test checks front, rear and overhead placement, left-to-right movement, centre impulse timing, unaligned seeks and selection of the original MAT path. This is one 48 kHz presentation with point objects. It cannot establish coverage of other authoring tools or speaker layouts.
- **Dolby Digital Plus.** The [fixture generator](../scripts/make-joc-fixture.py) encodes a sequence of centre, height, rear, side and LFE probes. Pass `--wide` to generate the second fixture with isolated wide and top middle signals. Tests measure their 7.1.4 and 9.1.6 destinations, seek through the scene and recover original compressed frames from the receiver route. Set `VESPERTINE_JOC_FILE` to a supported local JOC file to compare all twelve channels at a midpoint seek with sequential playback. The speaker path uses OpenJOC with neutral dialnorm and DRC disabled. It retains the speaker stage's linked gain and drains its delay. An unsupported initial scene falls back to normal decoder selection. A subsequent broken or unsupported packet can still stop playback.
- **Dolby Digital Plus dependent substreams (7.1 and up), receiver route.** `BitstreamTests` builds header-level frames: an independent frame followed by a dependent one. Each burst must carry the same set of substreams after every independent frame as the rest of the stream. A burst whose independent frame lost its dependent one, or that would start with a dependent frame of no independent frame, goes out as silence and is counted as concealed. A set that changes for good is followed after one silent burst. A seek in a raw `.ec3` drops frames until an independent one, so an earlier incomplete set cannot shift the next burst onto an orphan dependent frame. A group is let go once it holds more than one burst can carry (24,568 bytes), so a stream that never starts audio again is not collected to the end of the file. These tests check framing only. Decoding of the extra channels and a receiver's reaction were not tested.
- **IMS.** Point `VESPERTINE_IMS_DIR` at a folder of 48 kHz IMS M4As. Tests compare the two-channel decode against the experimental 7.1.4 and 9.1.6 estimates. Each front receives the centre and every surround, height and wide on its side at 1/√2 for this comparison. This checks the complementary signal paths inside the estimate. Device downmixes can use other matrices. It does not measure agreement with a Dolby renderer.
- **IMS diagnostics.** With the decoder build prerequisites, `scripts/build-ac4-decoder.sh --ims-tool` builds a local inspection tool. `build/vespertine-ims track.m4a` reports the 48 kHz clock, EMDF ID 18 packets, known headers, independent and dependent markers, the largest interval between known controls in samples and additional parameter flags for presentation zero. To inspect control timing, append two new output paths for the original sync frames and a CSV. Keep both local. The tool requires a continuous timeline with no leading trim. The [core's IMS notes](https://github.com/SakuzyPeng/MacinDecode-AC4-Core/blob/v0.3.0/docs/IMS_PCM.md) describe the known fields.
- **Carrier integrity.** With FFmpeg installed, run `scripts/check-ac4-carrier.sh track.m4a` on untrimmed 48 kHz IMS files with 2048 samples per access unit that fit both carrier rates. The script compares each burst at 48 and 192 kHz against the original audio packet at the offset reported by ffprobe. It checks the preamble, size, payload, zero padding and total duration without opening a device.
- **HDMI.** Run `swift scripts/check-ac4-hdmi.swift` before and during playback. It reads Core Audio properties. One exclusive HDMI stream must list a fixed-width AC-4 format and report matching 16-bit physical and virtual words. If the normal link is refused, the engine can preflight HBR4 when explicitly offered. An output listing PCM alone gets decoded audio where available. Never send encoded bursts to an output that expects PCM audio. The [AC-4 speaker check](RECEIVERS.md#onkyo-tx-nr717) used decoded PCM.

The [IMS estimator](../scripts/ac4/src/ims.rs) measures phase and level across 24 frequency bands with a 512-sample sine window and a 256-sample hop at 48 kHz. It leaves the lowest bins in the front pair, sends shared in-phase energy to the centre and uses stereo covariance to estimate ambient energy for the other speakers. It generates no LFE. A recognized independent control enables steering. Dependent controls extend it until a gap of 200 ms requires a new independent marker. Empty payload lists can fade out. Losing the entire metadata view changes the format and can stop the decode. The extended parameter flag is diagnostic. The renderer does not decode the original binaural coefficients. In the IMS channel-identification test track, the compatible stereo carries each speaker name after left, centre and right in one channel only (the other at least 44 dB lower), with no phase or decorrelation cue, so the estimate keeps those voices in front.

A seek far into or back in an object-rendered TrueHD track reconstructs persistent metadata from the start. That render runs on a background thread while the stream's own channel mix plays from the new place, and the objects come back once it gets there. `TrueHDSeekTests` checks that the mix is the stream's bed at one level, that the objects then give the samples of playing through, and the render's lifetime. The IMS estimate also starts from the presentation origin to retain independent control history. Long IMS seeks can take time. Test interruption by a new seek or stop on a slow share. Matroska tests count access units on the selected stream, including a nonzero origin and millisecond timestamps. Channel impulses measure the converter, independently of the speaker hardware.

For speaker tests, assign a 9.1.6 group, verify the signal path and repeat after removing one wide speaker. The second run should use 7.1.4 internally. Both layouts start with left, right, centre, LFE, rear pair, side pair, top front and top rear. The 16-channel layout adds the wide pair and top middle pair in that order. The device router maps these labels to physical outputs.

### DirectSpeakers, sound fields and clear DTS cores

`ADMTrackTests` writes CHNA after the audio, reverses the record order and exchanges speaker positions. It checks both track reference conventions, signed impulses, seek and duplicate, partial or XML-dependent descriptions. This is a static, single-pack route. The player does not interpret a Dolby Atmos master or a general ADM programme graph.

Run `swift test --filter 'ADMTrackTests|SurroundFormatTests|DTSTests|LargeWAVTests'` in `Packages/VespertineKit`. The FuMa tests write their own W, X, Y and Z impulses and check the output signs and silent subwoofer. The DTS tests compare every payload byte and every padding word with small output buffers. To regenerate the six-packet fixtures, run these commands in a scratch directory and copy the two files named `core-*` to the format fixtures.

```sh
ffmpeg -f lavfi -i anullsrc=r=48000:cl=5.1 -frames:a 6 -strict -2 -c:a dca -threads 1 -b:a 768k -f dts core-51.dts
ffmpeg -f lavfi -i anullsrc=r=48000:cl=stereo -frames:a 6 -strict -2 -c:a dca -threads 1 -b:a 384k -f dts stereo.dts
ffmpeg -f dts -i stereo.dts -f dts -i core-51.dts -map 0:a -map 1:a -c copy -fflags +bitexact -f matroska core-pair.mka
```
