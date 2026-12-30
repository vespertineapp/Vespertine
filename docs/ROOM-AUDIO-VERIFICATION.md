# Room correction and speaker groups

## Findings from the December 2026 audit

The highest priority for the next listening session is **repeatable physical timing after the aggregate restarts**. The [earlier hardware notes](../verification/hardware/SPEAKER-GROUPS.md) report three late starts in 49 attempts with drift correction. Those measurements came from a probe on one pair of DACs. The wizard waits 15 seconds for clocks to settle. The available evidence cannot establish that every device has settled by then.

| Area | Failure addressed | Regression coverage |
|---|---|---|
| Multi-DAC timing | Timing each follower independently could overwrite the leader's offset. Successful measurements now share one time origin, keyed by device UID. A missed measurement retains a previously measured difference when its clock context still matches. A new measurement clears an obsolete drift trim. | Earlier and later followers, reversed order, duplicate names, partial and cancelled runs in `GroupSkewMeasurementTests` |
| Routing | A wider device could shift later output slots. A changed speaker map could apply filters to another speaker. Resolution checks member widths. Group correction includes silent ports and bypasses the wrong map or width. An explicitly selected missing output fails closed. | `GroupOutputTests`, `GroupMeasuredProfileTests`, member loss and remapping suites |
| Lifecycle | An unsuccessful group open could leave the system relay waiting. Measurement takes its own format snapshots and attempts restoration on release or failure. Playback retains its usual quit policy. Built-in outputs follow shared-access policy. | Software lifecycle tests and private virtual aggregate creation/readback/removal. Physical restore and handoff still require the bench check below. |
| Microphones | A matching name could select the wrong input. Selection now uses device UID and channel. The real-time recorder skips preceding streams and channels and retains only the selected signal. Missing earlier planes cannot shift the input. Format changes are read back. | `RoomCaptureInputTests`, `RoomLibraryTests` and the mixed-plane C capture test in `tests/rt-audit.c` |
| Calibration | The original file could change between parsing and archiving. One byte snapshot supplies both. Calibration paths are remembered per input. BOM, line endings, comments, REW comma-space rows and an optional validated phase column are supported. | `MicCalibrationTests`, app tests and the archive check below |
| Subwoofer | High-frequency reference chirps could fail through a low-pass crossover. Full-range speaker timing now covers the LFE route check and sweep. The fitter references 35–80 Hz, limits filter centres to 120 Hz, and permits cuts only on LFE. Level matching ignores the sub's midrange. | A simulated low-pass sub and an unplugged sub, plus a crossover-shaped response in `RoomMeasurementTests` and `RoomFilterDesignTests` |
| Gain and tuning | The room bank has 24 sections. Reusing the EQ limit omitted late filters from graph and headroom calculations. The estimate includes narrow peaks, the band edges and channel trims. The room profile readout warns when the estimate still exceeds full scale at the preamp floor. The app uses the selected strength once for imported curves. Fractional APO values survive export. | `GroupHeadroomTests`, `RoomImportTests`, EQ, impulse-response and preview suites |
| Spatial audio | Invalid channel counts or short buffers could reach native rendering. The Swift renderer validates the input layout, frame range and rate. | Apple Spatial Mixer bed creation, binaural left/right and centre, head-tracked mode, discrete routing and multichannel export in `SpatialTests.swift` |
| App | Long EQ names were clipped. Height and rear speakers could obscure labels. The editor places labels after drawing cabinets and links displaced names to their speaker. | Native window snapshots of EQ, 7.1.4, output mapping, playback policies, English and German setup, and a simulated result. Layout regression in `RoomLibraryTests`. |

## What ran locally

* Four inputs and five eligible outputs gave 20 of 20 single-output and 40 of 40 paired rate plans. These counts include virtual devices and shared interfaces. They cover the advertised formats on this host.
* Five Core Audio aggregate tests passed with Vespertine Loopback and Microsoft Teams Audio. A different virtual candidate was absent from the app's output inventory. The successful run checked the clock leader, drift flags, quality, visibility and teardown. It sent no audio.
* The desktop wizard completed a simulated stereo run at one position. The archive checker accepted both original sweeps, rejected the simulation in physical mode and caught independent changes to a recording, the calibration file, an output index and a CSV level.
* The C real-time harness passed under AddressSanitizer with UndefinedBehaviorSanitizer, and separately under ThreadSanitizer. Clang static analysis returned no diagnostics for the real-time C source. The localization checker covered English plus 44 translations.
* The full release suite ran during the audit. Later edits to handling a disabled capture plane, partial timing, the renderer's property type and the preamp warning received targeted tests. The app tests and visual checks used a development build. No installed app, listening profile or real-room calibration was replaced.

## Reproduce without playing sound

Run these from the repository root on macOS. The first test inspects device capabilities. It counts usable rate plans across the inputs and stereo-or-wider outputs it can see. It never requests microphone permission, opens an aggregate or writes a format. A candidate plan can still fail when a device is busy or its driver refuses a format.

```sh
VESPERTINE_ROOM_PREFLIGHT=1 swift test --package-path Packages/VespertineKit --filter connectedRatePlans
swift test --package-path Packages/VespertineKit --filter 'Group|Room|Spatial|Speaker|MicCalibration|Equalizer|Channel|Headroom|Limiter'
```

For a Core Audio lifecycle check, use two **idle virtual devices**. The test expects Vespertine Loopback plus BlackHole 2ch by default. Substitute the exact name of a second virtual device as needed. No signal is sent. The test creates a private aggregate and removes it again.

```sh
VESPERTINE_GROUP_LOOPBACK=1 VESPERTINE_GROUP_FOLLOWER='BlackHole 2ch' \
  swift test --package-path Packages/VespertineKit --no-parallel --filter GroupAggregateLoopbackTests
```

For the complete wizard, choose **Use a simulated room**, one position, then **Start measurement**. In the result, choose **Show files** and give that folder to the checker. For an original run with a real microphone, add `--physical` to reject simulations.

```sh
python3 verification/hardware/check_room.py "/path/to/measurement-folder"
python3 verification/hardware/check_room.py --physical "/path/to/physical-measurement-folder"
```

The checker verifies the session and original profile agree, recomputes calibration and recording checksums, compares output channels to capture sidecars, checks accepted sweeps for each position, and checks the CSV calibration arithmetic and curve dimensions. Run this on the original folder before editing a profile. A pass establishes internal consistency. It cannot tell which physical speaker was wired to a cable, prove microphone orientation or authenticate a recording. Keep raw recordings, serials and device identifiers private.

## Equipment and acceptance checks

| Equipment | What to verify |
|---|---|
| Calibrated USB measurement mic, including a fixed-rate UMIK-1 or multi-rate UMIK-2 | Use the individual calibration file for the pointing angle. Repeat with a 44.1 or 48 kHz input and a higher-rate output. Check the recorded rate, microphone restoration and the saved checksum. |
| Omnidirectional XLR mic through an interface | Verify the actual input number, gain and calibration. Swapping an analog mic on the same port is invisible to the Mac. Replace its calibration file. Check a non-first input, a planar device and a shared duplex interface. |
| Two or more DACs | Start at low monitor level. Identify one output at a time. Verify every speaker and every unused port. Check the clock leader in both orders, member loss, reconnect, and changed channel count. Compare nominal rates, stream formats, exclusive holds and the system relay before and after stop, cancel and failure. |
| Independent clocks or USB extender | Use the [group hardware procedure](../verification/hardware/SPEAKER-GROUPS.md). Keep all offsets, including outliers, across cold and warm restarts. Compare the follower against the leader through at least five minutes and beyond the configured rate-trim interval. Record underruns and discontinuities. |
| HDMI multichannel or a group with height channels | Check channel order by physical position. Confirm the subwoofer receives its sweep and a full-range speaker supplies timing. Compare polarity, level and arrival before and after correction through the actual playback chain. Do not infer bass management from the presence of an LFE channel. |
| Spatial headphones and receiver | Check left, right, centre, surround and height identification. Verify live tracking by turning the listener's head with a supported headset. Check personalized HRTF on the listener's account. Confirm discrete receiver playback and passthrough show the correct bypass state. |

A measurement sweep bypasses playback correction. Verify the audible result with an independent measurement of the same reference through playback at fixed gain, seat and microphone orientation. Compare both the seat and nearby positions. Listen for image shifts and examine residual peaks, channel balance, clipping and decay. Check the saved folder even when the graph looks right.

## Limits

* Input selection exposes the first 64 channels. The preferred capture format is native Float32. Float64, signed 16-bit, packed 24-bit, high-aligned 24-in-32 and signed 32-bit PCM have conversion paths. Unsupported layouts require a readable format from Core Audio. Independent recording uses 44.1–96 kHz. A group needs a common measurement rate. A single duplex device stays at its own rate.
* A sub-only member cannot independently reproduce the high-frequency timing chirp. Choose a full-range clock leader. The LFE fit is conservative and does not determine subwoofer gain, crossover phase or absolute SPL. The calibration parser uses magnitude only. Its decimal separator is a point.
* The predicted response is a model. The headroom estimate has a −30 dB preamp floor. It does not guarantee transient or true-peak clearance, account for all FIR gain or bound arbitrary combinations of processors. Use JSON to retain custom speaker maps and convolution filters.
* The interface can separate projected labels only where space permits. Test extreme zoom, very dense layouts and long translations on the target display. Automated rendering cannot establish personal listening quality.

## Technical references

The format checks follow Apple's [PCM packing flag definition](https://developer.apple.com/documentation/coreaudiotypes/kaudioformatflagispacked?language=objc). See REW on [calibration file conventions](https://www.roomeqwizard.com/betahelp/help/html/calfiles.html) and [timing references](https://www.roomeqwizard.com/help/help_en-GB/html/gettingstarted.html), and miniDSP's [UMIK-2 documentation](https://www.minidsp.com/products/acoustic-measurement/umik-2/). The bass fitting limits above are Vespertine design choices.
