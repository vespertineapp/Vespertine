# Tested devices

See [receiver and USB results by file](RECEIVERS.md) for the 1.5 test builds. Those runs preceded the final output fixes. A **reported** result is one the developer observed in the app. It is not a measurement of the samples at the device unless the row says a capture was made. Reports for other hardware are welcome through the [device report form](https://github.com/vespertineapp/Vespertine/issues/new?template=dac_report.yml).

| Device | Connection | What was tested | Result | Status |
|---|---|---|---|---|
| FiiO K11 | USB | PCM at every rate to 384 kHz, DSD to DSD128 over DoP, 32-bit integer mode. **DoP by carrier rate on 2026-11-18** (DSD test tones from the Mac, `vespertine-probe doptest`, one pass, heard by a microphone at its speakers) | BIT-PERFECT badge shown (app readback). DoP on 2026-11-18: the tones played at the 176.4 and 352.8 kHz carriers (DSD64, DSD128) and the DAC did not play them at 192 and 384 kHz (DSD at 3.072 and 6.144 MHz, the 48 kHz family; the recording of the 384 kHz run holds no tone and three bursts of noise about 10 dB under the tone's level), so DSD at those two rates is converted to PCM for it (`noDoPCarriers` in [`dop-dacs.json`](../Packages/VespertineKit/Sources/VespertineAudio/Resources/dop-dacs.json)). In the same pass the owner heard loud static. Which run it was in is not established: the recording of the 352.8 kHz run has a voice over it and the tone under the voice is clean (though 9 dB quieter after a pause long enough to let the DAC go and a resume, cause not known), and the noise that is on record is in the 384 kHz run, which is no longer sent as DoP. The pass has not been repeated | Reported |
| FiiO KA15 | USB | PCM from 44.1 to 768 kHz. DSD64, DSD128 and DSD256 over DoP | [Core Audio readback](RECEIVERS.md#fiio-ka15) matched all ten PCM rates and showed the 176.4, 352.8 and 705.6 kHz DoP carriers running. An earlier listening report confirmed native playback after the DoP test. The DoP choice follows this DAC between USB ports. | Verified rates and carriers in a 1.5 test build, listening reported 2026-11-21 |
| Fosi Audio ZD3 | USB (XMOS XU316) | **Output formats read from Core Audio on 2026-10-28:** PCM 44.1 kHz to 768 kHz at 24 and 32 bit, so the DoP carriers for DSD64, DSD128 and DSD256 (176.4, 352.8, 705.6 kHz) exist. Planning for those is unit-tested. DSD512 would need a 1411.2 kHz carrier and is converted to PCM | DSD played over DoP on 2026-10-28. The ZD3's display showed DSD (owner report, Vespertine 0.13.2). PCM playback tested up to 768 kHz and DSD up to DSD256, natively over DoP (owner report, 2026-10-28). DoP is on by default for it, see [DoPDefaults](../Packages/VespertineKit/Sources/VespertineAudio/DoPDefaults.swift). On 2026-11-18 DSD test tones from the Mac played at the 176.4, 192, 352.8 and 384 kHz carriers (`vespertine-probe doptest`, one pass, heard by a microphone at its speakers) | Tested (owner report), 2026-10-28 |
| iBasso DC07 Pro | USB-C | DSD64 (DSDIFF) with DoP switched on, Vespertine 1.0.1 on macOS 27.2.1 | Played as native DSD over DoP; with DoP off it was converted to PCM (user report, [#247](https://github.com/vespertineapp/Vespertine/issues/247)). DoP is on by default for it, see [`dop-dacs.json`](../Packages/VespertineKit/Sources/VespertineAudio/Resources/dop-dacs.json) | Reported (user), 2026-11-11 |
| AirPods Max | USB-C and Bluetooth | 48 kHz lossless over USB-C; AAC reported over Bluetooth | As documented in [FEATURES](FEATURES.md) | Tested |
| MacBook Pro speakers | Built in | Stereo playback | Plays | Tested |
| Pioneer SC-81 | HDMI, headphones | Three passes through 18 files, random changes, stereo order and packed 5.1 | [18/18 per pass, 60/60 changes with packing](RECEIVERS.md#pioneer-sc-81). No swaps in 36 packed stereo starts. | Receiver input and earcup checks, 1.5 test builds |
| Onkyo TX-NR717 | HDMI, 5.1 speakers | Dolby Digital, Dolby Digital Plus, TrueHD and decoded AC-4 | [Format lights and listening](RECEIVERS.md#onkyo-tx-nr717). PCM speaker order varied across starts. The earlier capture below measured HDMI slots. | 1.5 test builds and 2026-11-23 capture |
| **Sony TV (HDMI)** | HDMI, exclusive (hog) mode | **Six-channel 5.1 FLAC, 7.1 FLAC folded to 5.1, and 5.1 DSD64 converted to PCM, and Dolby Atmos rendered by macOS (tentative)** | **Each of the six channels went to its matching speaker position; BIT-PERFECT shown** | **Reported, 2026-10-19** |

DACs known to decode DoP, with the source for each entry, are listed in [`dop-dacs.json`](../Packages/VespertineKit/Sources/VespertineAudio/Resources/dop-dacs.json); [DOP-AUTO-SETUP.md](DOP-AUTO-SETUP.md) explains the list, the one-tap DoP test for DACs that aren't on it, and how to add one.

## Onkyo TX-NR717

**Earlier capture.** MacBook Pro (Apple M5 Pro) on HDMI to an Onkyo TX-NR717 with 5.1 speakers (left, center, right, two surrounds and a subwoofer). Exclusive (hog) mode on, volume in Vespertine off unless a row says otherwise. Test files were generated for the purpose: a different tone or a spoken speaker name on each channel.

**How it was checked.** A macOS process tap recorded exactly what Vespertine sent on each of the eight HDMI channels, and the channel each tone arrived on was identified. Separately, a voice was played straight onto each raw HDMI channel and the developer noted which speaker it came from: 1 front left, 2 front right, 3 subwoofer, 4 center, 5 surround left, 6 surround right (7 and 8 are the surround back pair, which this setup doesn't have). That is the order macOS names (L R LFE C Ls Rs Lrs Rrs). The capture establishes the Mac’s output order for those runs. It cannot establish the receiver’s mix or the physical speaker on every start.

**What the receiver advertises.** Linear PCM up to 8 channels, 16, 20 and 24 bit, at 32, 44.1, 48, 88.2, 96, 176.4 and 192 kHz. The list of sample rates macOS shows also says 768 kHz. That is the rate of its one TrueHD format (`mtat`, not PCM), so in 1.5 Vespertine will list 192 kHz as the highest.

| Test | Result |
|---|---|
| 5.1 FLAC, 32 to 192 kHz | The output switched to each rate; every channel on its own HDMI channel with its samples unchanged, the back pair silent; BIT-PERFECT |
| 7.1 FLAC, 48 kHz | Side pair on 5 and 6, back pair on 7 and 8; BIT-PERFECT |
| 5.1 at 384 kHz, stereo at 768 kHz | Converted to 192 kHz, badged RESAMPLED |
| 5.1 DSD64 (DSF) | Converted to 176.4 kHz PCM, every channel in place; the receiver does not take DoP |
| Three files played back to back | No discontinuity at either boundary |
| Volume in Vespertine at -10 dB | Every channel exactly 10 dB lower, badged DIGITAL GAIN |
| Spatialize stereo | Stereo upmixed to 5.1. A centered voice went to the center channel, side sounds stayed on the fronts and ambience went to the surrounds. |
| Dolby Digital, Dolby Digital Plus | The display showed Dolby D and Dolby D+ for IEC 61937 words in a 16-bit stereo PCM stream. The receiver advertised no dedicated link for these codecs. |
| DTS in WAV (DTS CD format, 14-bit, and 16-bit) | Sent as stored; the receiver's display showed DTS for both |
| Dolby TrueHD (Matroska) | With `mtat` support coming in 1.5, the original stream traveled in MAT frames. The display and light showed TrueHD and every speaker played its own channel. |
| Speaker group: the receiver plus the MacBook Pro speakers | Played as one 10-channel group; rates put back afterwards |

**7.1 music with 5.1 speakers.** On this eight-channel HDMI layout, decoded 7.1 stays eight-channel PCM even with the upcoming 1.5 **Keep speakers in place** option enabled. Slots 1–8 are left, right, LFE, center, left surround, right surround, left back and right back. For a standard 7.1 WAV, those are file channels 1, 2, 4, 3, 7, 8, 5 and 6. A different explicitly named eight-channel layout follows its labels.

The Mac sees the link capacity. Check that the receiver has surrounds enabled, surround backs set to None and the speakers wired to the surround terminals. In a multichannel mode that folds 7.1 to 5.1, the receiver should combine each back channel with the surround on the same side. The exact mix depends on the receiver and listening mode. Neither surround pair belongs in the center. A six-channel setting in Audio MIDI Setup alone may still be treated as eight on this link.

Check the receiver’s own speaker test first. Then compare isolated channel IDs at low volume in multichannel PCM, with upmixing off, over several starts. A different speaker on different starts suggests link rotation. A consistent error calls for checking the file labels, Mac speaker order, wiring and receiver mode. For a comparison, use a known 5.1 mix, which can also use TrueHD packing on a compatible link.

**Things to know about receivers.**

- macOS reports an HDMI output's speakers for the channel count the link is at now. Before November 2026, a receiver left at 2 or 6 channels by another app read as a stereo or 5.1 setup and surround was folded down; Vespertine now always uses an 8-channel receiver's 8-channel layout.
- With the receiver's Audio TV Out, HDMI CEC or HDMI Through switched on, it sometimes renegotiated the HDMI link by itself and offered the Mac only 2 channels, and 8-channel audio was silent until it offered 8 again. With all three off it stayed at 8 channels.
- The TrueHD link runs at 768 kHz on this receiver. It lacks the 705.6 kHz link used by the 44.1 kHz family. The upcoming 1.5 release adds support for its `mtat` format.
- **Keep speakers in place** arrives in 1.5. The [5.1 microphone checks](RECEIVERS.md#onkyo-tx-nr717) used Vespertine to play plain PCM (5 of 12 starts correct) and TrueHD encoded in advance (13 of 13). A separate Core Audio tool measured five swaps in 18 PCM stereo starts and none in 14 TrueHD starts. The option itself was tested on the Pioneer.
- To check packing, turn it on and play a stereo tone file followed by a 5.1 file with a different tone on each channel. Confirm the display says Dolby TrueHD 2.0 or 5.1 and each speaker gets its own tone. In Stereo mode, listen for the center on both sides, each surround on its own side, and silence during the LFE-only tone. Pause, seek and skip between stereo and 5.1. Listen for clicks, gaps or a switch to PCM, then check for dropouts over half an hour.
- The Onkyo took a second or two to lock onto a new stream. Format changes can cut off the opening of a song.
- Speakers wired to the wrong terminals (surrounds on the surround back terminals) sound like a channel-mapping fault. The receiver's own level calibration test tone tells them apart.

**What this does not show.** One receiver, one Mac. The Speakers sheet, Fill the Room, Mac Sound Output, the equalizer and room correction were not exercised on it, and the measured timing between the receiver and another output in a group was not obtained.

## Pioneer SC-81 over HDMI

[Build 105](RECEIVERS.md#pioneer-sc-81) used the links below. With packing on, 176.4 and 192 kHz 5.1 PCM became 88.2 and 96 kHz TrueHD. The SC-81 identified an original 192 kHz TrueHD file at 192 kHz. An earlier test showed stereo PCM when Dolby Digital Plus traveled in PCM words at 192 kHz. With `cec3` the same receiver reported Dolby Digital Plus.

| Link | Rates in kHz | Frames per packet |
|---|---|---|
| `cac3` | 48, 44.1, 32 | 1,536 |
| `cec3` | 192, 176.4 | 6,144 |
| `mtat` | 768, 705.6 | 15,360 |

In 1.5, passthrough uses the listed link for the codec. Dolby Digital and DTS share `cac3`. A refused link or a missing rate leads to local decoding. If a link is absent, a compatible stereo stream at the exact clock can carry IEC words, as on the Onkyo. An eight-channel PCM link cannot substitute for that pair.

Shared HDMI and DisplayPort playback deliberately keeps the current link width when switching rates. Only an exclusively held output can request a narrower stereo link.

In 1.5, if macOS assigns a new output identifier, passthrough and **Keep speakers in place** deliberately stay off until you enable them for the new output.

## Sony TV over HDMI

**Setup.** A MacBook Pro running macOS 27.0 and Vespertine 0.13.0 connected to a 2018 Sony TV over DisplayPort to HDMI. Exclusive access was on, with volume at unity.

**What the TV advertises** (read from its EDID, the data the TV sends the Mac):

- Linear PCM: up to 6 channels, 32, 44.1, 48, 88.2, 96, 176.4 and 192 kHz, 16, 20 and 24 bit.
- Dolby Digital and DTS: 6 channels, up to 48 kHz. Dolby Digital Plus: up to 8 channels, 44.1 and 48 kHz.
- Speaker allocation: front left/right, centre, LFE and rear left/right, so a 5.1 layout. It does not advertise 7.1.

Vespertine's output device panel showed the same facts: 6 channels, speakers L R LFE C Ls Rs, sample rates 32 to 192 kHz, bit depths 16 / 20 / 24 integer, DoP off.

**5.1 FLAC.** A 16-bit 44.1 kHz file played with the **BIT-PERFECT** badge. The signal path read: sample rate switched to match the source (44.1 kHz native), channels 5.1 discrete with every channel to its speaker, volume unity, device output 24-bit / 44.1 kHz integer over HDMI exclusive. A 24-bit / 88.2 kHz 5.1 FLAC (Fleetwood Mac, "Dreams") did the same at 88.2 kHz.

![Vespertine playing a 5.1 FLAC to a Sony TV over HDMI: BIT-PERFECT, exclusive, 5.1 discrete, six channels each on its matching speaker](screenshots/multichannel-sony-tv-hdmi-5-1.png)

**7.1 on a 5.1 device.** A 24-bit 44.1 kHz 7.1 FLAC played with a **7.1 → 5.1** badge instead of BIT-PERFECT, because the TV has no 7.1 layout. The signal path showed a standard channel-layout downmix, "7.1 folded into 5.1 by speaker position". Vespertine did not claim bit-perfect for it, which is the intended behavior.

![A 7.1 FLAC folded into 5.1 for the Sony TV, badged 7.1 to 5.1, with the downmix named in the signal path](screenshots/multichannel-sony-tv-hdmi-7-1-to-5-1.png)

**5.1 DSD.** A DSD64 file played as 176.4 kHz, 24-bit PCM. Each channel reached its matching speaker.

![5.1 DSD64 played to the Sony TV as DSD to PCM, with the decimation and sample-rate conversion named in the signal path and a six-channel readout](screenshots/multichannel-sony-tv-hdmi-dsd-to-pcm.png)

**Dolby Atmos.** For a Dolby Digital Plus file with a 5.1 bed, the signal path reported **OBJECTS RENDERED BY MACOS**. There was no listening check or Atmos bitstream test on this TV.

![Dolby Atmos played to the Sony TV with objects rendered by macOS, the output's own speaker layout, and frames passed to macOS untouched](screenshots/multichannel-sony-tv-hdmi-atmos-macos-rendered.png)

**What this does not show.**

- No loopback or HDMI capture is recorded for this test, so it is the developer's report and the app's own signal-path readout, not a measurement of the samples at the TV. What the TV does after HDMI (speakers, processing, room correction) is outside Vespertine.
- [HDMI receiver checks](RECEIVERS.md) verified decoded AC-4 5.1 and TrueHD input. Receiver decoding of AC-4 or Atmos objects and multichannel USB DAC output remain unverified.
- One TV, one Mac, one macOS version.

## Capturing a receiver or DAC for a compatibility test

A Mac can see different formats on a direct HDMI connection, through a TV or dock, and after the receiver switches inputs. Keep one report per connection. For a Denon, Marantz, Yamaha, Pioneer or another receiver, record the exact model, input, firmware, intervening devices and macOS version separately. A report describes what Core Audio offered on that path. Only playback can confirm what the receiver accepted.

From the checkout on a Mac, with the receiver on and the desired input selected, run

```sh
swift run --package-path Packages/VespertineKit vespertine-probe list
swift run --package-path Packages/VespertineKit vespertine-probe capabilities "HDMI" > receiver.json
```

Replace `HDMI` with a unique name or the UID from the first command. Both commands only read the device. Keep the listing private if it contains identifying names or UIDs. The JSON contains rates, physical formats, channel counts, speaker labels and encoded formats where available, without the device name or UID. The probe uses default preferences, so `supportsDoP: false` says nothing about whether a DAC understands DoP.

To reproduce a decision in a test, decode the JSON with `JSONDecoder().decode(DeviceCapabilities.self, from: data)` and pass the result to `FormatPlanner.plan`. Compare the clock, channel count, word length and encoded format ID. The two channels in a compressed link describe the carrier, not the number of speakers. The probe lists these IDs as four-character codes and stores them as numbers in JSON.

For a playback report, start with low receiver volume and ordinary stereo PCM. Check a quiet channel-identification file before trying 5.1 or 7.1. Record the receiver's **input** format and rate alongside Vespertine's signal path. Only enable passthrough or DoP on equipment known to support it. Check switching back to PCM, seeking and reconnecting. Stop immediately on noise. An HDMI or optical path carrying compressed data as stereo PCM can sound like full-scale noise on a device that treats it as audio.
