# HDMI receiver and USB DAC tests

**The Onkyo TX-NR717 and Pioneer SC-81 both recognized Dolby Digital, Dolby Digital Plus and TrueHD over HDMI.** The Pioneer also identified DTS from raw and Matroska files. On USB, the FiiO KA15 matched every PCM rate tested, from 44.1 to 768 kHz, and ran at all three DoP carrier rates for DSD64 through DSD256.

These runs used **Vespertine 1.5 test builds**. The Onkyo results are from December 31. The Pioneer and the KA15 were tested again on January 1, 2027, with the later output fixes. The [device notes](DEVICES.md) also record earlier tests.

**Passthrough** sends the file’s compressed audio to the receiver. **Keep speakers in place** arrives in 1.5 and is off by default. It packs eligible PCM into a new TrueHD stream with a speaker map. The encoder preserves the rendered 24-bit samples after processing and any rate conversion. We tested this option on the Pioneer. The Onkyo trials used TrueHD files encoded ahead of time.

## Onkyo TX-NR717

The receiver advertised PCM and one compressed link to macOS, `mtat` at 768 kHz for TrueHD. Dolby Digital and Dolby Digital Plus traveled as IEC 61937 data in a stereo PCM stream. The format lights showed what the receiver decoded. A listener checked the spoken AC-4 channel names, and a microphone measured speaker order across repeated starts.

| File or test signal | Sent over HDMI | Display or speaker check |
|---|---|---|
| Dolby Digital 5.1 (.ac3) | Dolby Digital | Dolby Digital light |
| Dolby Digital Plus 5.1 (.ec3) | Dolby Digital Plus | Dolby Digital Plus light |
| TrueHD 5.1 (.mka) | Original TrueHD in MAT frames | TrueHD display and light. Each channel reached its speaker. |
| DTS in WAV | DTS as stored | DTS for both 14-bit and 16-bit sources in the [earlier check](DEVICES.md#onkyo-tx-nr717) |
| AC-4 5.1 channel voices (.mp4) | PCM from the decoder in the public download | The listener heard each voice at the named speaker. |
| 5.1 channel test | Vespertine, plain PCM | Correct on 5 of 12 starts |
| 5.1 channel test encoded in advance | Vespertine, TrueHD | Correct on 13 of 13 starts |
| Stereo test | Core Audio tool, 24-bit PCM | Swapped on 5 of 18 starts |
| Stereo test encoded in advance | Core Audio tool, TrueHD | Correct on 14 of 14 starts |

[Speaker counts](receiver-tests/onkyo.csv) separate Vespertine’s 5.1 runs from the stereo tool. After an HDMI link change, PCM sometimes reached the wrong speakers. No TrueHD start in these runs did. An earlier [capture at the Mac](DEVICES.md#onkyo-tx-nr717) checked sample values and HDMI slots. A capture at that point cannot tell which speaker played a sample.

## Pioneer SC-81

**Build 1.5.0 (105) matched the expected input on 18 of 18 files in each of three passes.** The receiver reported the format, sample rate and input channels. These readings do not establish where a sound was heard. **Build 110 repeated all 54 readings on January 1 and every one was the same** ([data](receiver-tests/sc81-110.csv)).

Each cell shows **what Vespertine sent → what the receiver reported**, in kHz. “Original” means passthrough of the file’s named codec. “Packed” means PCM encoded as TrueHD. PCM used eight HDMI slots, including for 5.1. File labels are shortened. The [54 readings](receiver-tests/sc81-105.csv) include link clocks, word sizes and channel labels. In the CSV, `on` means passthrough on and packing off, `pack` means both on, and `off` means passthrough and packing off.

| File | Passthrough | Passthrough + packing | Both off |
|---|---|---|---|
| Calibration 5.1 48.flac | PCM → PCM 48 | Packed → TrueHD 48 | PCM → PCM 48 |
| Dolby Digital 5.1.ac3 | Original → Dolby Digital 48 | Original → Dolby Digital 48 | PCM → PCM 48 |
| Dolby Digital Plus 5.1.ec3 | Original → Dolby Digital Plus 48 | Original → Dolby Digital Plus 48 | PCM → PCM 48 |
| DTS 5.1.dts | Original → DTS 48 | Original → DTS 48 | PCM → PCM 48 |
| DTS 5.1.mka | Original → DTS 48 | Original → DTS 48 | PCM → PCM 48 |
| TrueHD 5.1 48.mka | Original → TrueHD 48 | Original → TrueHD 48 | PCM → PCM 48 |
| TrueHD 5.1 96.mka | Original → TrueHD 96 | Original → TrueHD 96 | PCM → PCM 96 |
| thd-192000.mka | Original → TrueHD 192 | Original → TrueHD 192 | PCM → PCM 192 |
| thd-44100.mka | Original → TrueHD 44.1 | Original → TrueHD 44.1 | PCM → PCM 44.1 |
| TrueHD Atmos damaged objects.thd | Original → TrueHD 48 | Original → TrueHD 48 | PCM → PCM 48 |
| AC-4 5.1 voices.mp4 | PCM → PCM 48 | Packed → TrueHD 48 | PCM → PCM 48 |
| FLAC 5.1 44.1.flac | PCM → PCM 44.1 | Packed → TrueHD 44.1 | PCM → PCM 44.1 |
| FLAC 5.1 96.flac | PCM → PCM 96 | Packed → TrueHD 96 | PCM → PCM 96 |
| FLAC 7.1 48.flac | PCM → PCM 48 | PCM → PCM 48 | PCM → PCM 48 |
| pcm-88200.flac | PCM → PCM 88.2 | Packed → TrueHD 88.2 | PCM → PCM 88.2 |
| pcm-176400.flac | PCM → PCM 176.4 | Packed → TrueHD 88.2 | PCM → PCM 176.4 |
| pcm-192000.flac | PCM → PCM 192 | Packed → TrueHD 96 | PCM → PCM 192 |
| DSD64 5.1.dsf | PCM → PCM 176.4 | Packed → TrueHD 88.2 | PCM → PCM 176.4 |

**High rates.** The Pioneer reported 88.2 kHz for packed 176.4 kHz 5.1 PCM and 96 kHz for packed 192 kHz 5.1 PCM. The [packing rate calculation](../Packages/VespertineKit/Sources/VespertineAudio/TrueHDPacking.swift) caps 5.1 at 96 kHz. Stereo can go to 192 kHz. An existing 192 kHz TrueHD stream stayed at 192 kHz. The 7.1 FLAC stayed PCM. The damaged-object file registered as TrueHD 7.1, which does not establish Atmos object playback or Bedhold recovery.

**DSD over HDMI.** macOS cannot send native DSD over HDMI. Vespertine converts it to PCM. The DSD64 5.1 file produced 176.4 kHz PCM, or 88.2 kHz TrueHD after packing that PCM.

### Switching tracks and seeking

- **60 of 60** random track-change cycles with packing enabled ended with the expected Mac link and receiver input. Each cycle switched rapidly between files before settling on one. The [settled readings](receiver-tests/sc81-changes.csv) matched the packing pass above. Median lock time was 0.8 seconds and the longest was 6.7 seconds. On January 1 the same test passed **60 of 60** with packing enabled (build 111) and **60 of 60** with packing disabled (build 110), again with the receiver muted. In those runs the longest lock took 1.7 seconds ([both runs](receiver-tests/sc81-changes-jan1.csv)).
- **Surround after an encoded song.** The rerun found a fault in the 1.5 test builds. While an encoded format plays, macOS can report the HDMI speakers without names. Build 109 then sent the next 5.1 song in six slots in the file’s order, which put the center and subwoofer channels in each other’s slots. From build 110 the song goes out in the receiver’s own eight-slot order: **12 of 12** 5.1 songs, each started after a Dolby Digital, Dolby Digital Plus or TrueHD song ([layouts on the Mac](receiver-tests/sc81-after-encoded.csv)).
- **A receiver with a new identity.** macOS identified the Pioneer differently on January 1 because the picture size it passes on from its TV had changed. Build 110 kept the passthrough switch set for it the day before, and Dolby Digital, Dolby Digital Plus, DTS and TrueHD still went out encoded.
- The [timing test](receiver-tests/sc81-soak.csv) measured 105 sweeps spaced 3.0000 seconds apart, with 0.0 ms of measured drift over 312 seconds.
- With **Stageweft** built into a separate test build, [22 AC-4 IMS stereo tracks](receiver-tests/sc81-stageweft.csv) played at 48 kHz. The app logged zero underruns and zero concealed frames at startup and after all 44 seeks, to 75 and 20 seconds on each track. The receiver was muted. The counters measure playback continuity. Nobody listened during this run.

### Earlier receiver checks

The [format survey and repeats](receiver-tests/formats.csv) explain the choice of HDMI link. The Pioneer read Dolby Digital Plus sent in 192 kHz PCM words as stereo PCM on six starts. Build 104 used the advertised `cec3` link and got Dolby Digital Plus on 12 of 12 starts. Dolby Digital and raw DTS each registered correctly on 12 of 12 starts over `cac3`. These runs are separate from build 105.

![Stereo swaps in the Core Audio tool on the Onkyo and Vespertine on the Pioneer](receiver-tests/stereo.svg)

**Vespertine on the Pioneer.** A microphone at the left earcup caught swapped channels on 10 of 36 starts with 24-bit PCM and 0 of 36 with **Keep speakers in place**. Each of six rates ran six times per mode. [Both sweeps per start](receiver-tests/stereo.csv) agreed in all 72 cases. L means left stayed left and X means swapped. The [preliminary checks](receiver-tests/packing.csv) are separate. In 1.5 an eligible 16-bit stereo request bypasses packing.

**Core Audio tool on the Pioneer.** In [fixed-depth rate changes](receiver-tests/core-audio.csv) the tool measured one swap in 273 readable 16-bit starts, five in 20 at 20 bits and eight in 59 at 24 bits. The totals exclude 11 unclear 16-bit readings and five unclear 24-bit readings marked `?`. The 16-bit swap coincided with receiver button presses. The cause is unknown.

**Stereo mix of packed 5.1.** The [left-earcup readings](receiver-tests/headphones.csv) show the center and surround sweeps in the revised headphone mix at 48 and 96 kHz. The right surround plays on the opposite side from the microphone. [Software tests](../Packages/VespertineKit/Tests/VespertineAudioTests/TrueHDPackingTests.swift) compare the decoded six-channel samples with the encoder input.

## FiiO KA15

The [USB readback](receiver-tests/ka15.csv) shows the stereo carrier running under exclusive access. Core Audio describes DoP as PCM because its words carry the DSD data. The log records the Mac’s side of the link. It contains no DAC display readings. The [earlier listening report](DEVICES.md) covers native DSD playback. The [output planner](../Packages/VespertineKit/Sources/VespertineAudio/FormatPlanner.swift) calculates the DoP carrier by dividing the DSD bit rate by 16.

| File | Sent over USB | Core Audio readback at 1 second |
|---|---|---|
| dsd64.dsf | DSD64 over DoP | Running at 176.4 kHz, 32-bit |
| dsd128.dsf | DSD128 over DoP | Running at 352.8 kHz, 32-bit |
| dsd256.dsf | DSD256 over DoP | Running at 705.6 kHz, 32-bit |
| pcm-44100-16.flac | 16-bit PCM | Running at 44.1 kHz, 16-bit |
| pcm-48000-24.flac | 24-bit PCM | Running at 48 kHz, 32-bit |
| pcm-88200-24.flac | 24-bit PCM | Running at 88.2 kHz, 32-bit |
| pcm-96000-24.flac | 24-bit PCM | Running at 96 kHz, 32-bit |
| pcm-176400-24.flac | 24-bit PCM | Running at 176.4 kHz, 32-bit |
| pcm-192000-24.flac | 24-bit PCM | Running at 192 kHz, 32-bit |
| pcm-352800-24.flac | 24-bit PCM | Running at 352.8 kHz, 32-bit |
| pcm-384000-24.flac | 24-bit PCM | Running at 384 kHz, 32-bit |
| pcm-705600-32.wav | 32-bit PCM | Running at 705.6 kHz, 32-bit |
| pcm-768000-32.wav | 32-bit PCM | Running at 768 kHz, 32-bit |
| pcm-96000-32f.wav | 32-bit float PCM | Running at 96 kHz, 32-bit |

All ten sample rates from 44.1 to 768 kHz matched their files. In a separate run, **20 of 20** random changes among 13 PCM and DSD files ended at the right rate. Build 109 repeated the test on January 1 with [17 files](receiver-tests/ka15-109.csv) and **40 of 40** random changes ended at the right rate. Pausing, resuming and seeking in DSD64, DSD128 and PCM logged no underruns.

## Scope and repeat checks

These tests did not cover Atmos objects decoded by a receiver, Dolby Digital Plus with Atmos or AC-4 passthrough on hardware, soundbars or multichannel USB DACs.

1. Connect a compatible HDMI receiver directly and start at low volume. Enable passthrough for a format the receiver decodes. An incompatible output can play loud noise.
2. Play a channel-identification file. Compare the signal path with the receiver’s input display, then listen at each speaker. Repeat with passthrough off.
3. Alternate rates with distinct left and right sweeps. Repeat the sequence with packing off and on. Count each start once and record unclear readings separately.
4. Check packed 5.1 on speakers and in the receiver’s headphone mix. Listen for the center on both sides and each surround on its own side.
