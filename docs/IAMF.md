# Eclipsa Audio playback on Mac

Open an `.iamf` stream or a self-contained MP4 with one IAMF audio track. Label the output channels or configure a speaker group to hear surround. With no usable labels the player chooses stereo. The other destinations are 5.1, 7.1, 5.1.4, 7.1.4 and 9.1.6. The signal path names the mix and speaker layout. Even when the coded input is lossless the result is a render, so the bit-perfect badge stays off.

## Presentations and speakers

`SourceInspector.iamfPresentations(url)` returns presentation IDs, labels, tags and loudness by submix and layout. The levels are integrated loudness in LUFS, digital peak in dBFS and optional true peak in dBTP. This is descriptive metadata. It does not automatically change volume. Pass an ID to `PlayableItem(url: url, iamfMixID: id)` to request that mix. An unavailable ID fails. There is no mix picker in the app yet.

With no ID the decoder prefers the first available presentation that declares the destination and otherwise takes the first available presentation in file order. The scanner uses the widest declared layout among the six supported outputs, with stereo as fallback. The actual playback layout follows the output. The scanner reads mix tags and common MP4 item list tags, preferring the container when both supply a value.

The renderer combines the elements of each submix after their individual gains, applies the submix output gain, then sums the submixes. It applies step, linear and quadratic Bézier mix gains, channel output gain, demixing and reconstruction gain. A matching scalable layer can be used directly. Scene elements use mono channel maps or projection matrices through fourth order. The decoder converts IAMF channel order to the player's labelled speaker order, including the distinction between front and wide speakers in 9.1.6.

IAMF 2.0 mono and dual objects accept polar or 8-bit or 16-bit Cartesian positions. Cartesian room coordinates are mapped to polar sectors. Each elevation layer uses a blend of vector-base and distance-based amplitude panning. The renderer samples the position at each frame boundary and interpolates speaker gains over the frame. A gap returns to the declared default. The current implementation accepts step or inter-linear position blocks spanning one complete audio frame. It refuses other position curves and update intervals.

## Implementation limits

- A Swift reader and renderer use the existing native FFmpeg packet decoders for Opus, FLAC and AAC-LC. The Swift reader unpacks LPCM. There is no linked IAMF reference decoder or additional AAC library. See the [speaker data notices](../THIRD-PARTY-NOTICES.md#iamf-speaker-matrices).
- The reader takes a snapshot up to 256 MiB. It indexes at most 1,000,000 OBUs, 300,000 temporal units, 64 substreams and 500,000 automation segments including carried segments. A coded frame is limited to 8,192 samples per channel. The index and a demultiplexed MP4 stream require additional memory. A large album may exceed these limits.
- One sequence, one sampling grid and one sample description are supported. MP4 can be flat or fragmented, with media in order. The reader checks sample boundaries, timescale, durations, fragment continuity and a single unit-rate edit against the trims. It discards priming and trailing samples once. There is no encrypted, multi-track or multi-sequence playback. Dedicated binaural rendering is outside the speaker path.
- Seeking to a PCM frame in a stateless stream uses the unit index. For predictive coding, objects and reconstruction, backward seeks reset and replay history. Long seeks can be slow. Decoding, panning and indexing run outside the output callback. Compatible items join through the existing PCM ring.
- The reader can discard presentations referencing reserved elements, layouts or codecs. Some unsupported definitions still reject an entire sequence. A decode error stops that path. The player does not reinterpret the first substream as a standalone stereo track.

## Offline verification

From the repository root, set `VESPERTINE_IAMF_TESTS` to a local copy of the reference decoder's tests directory and `work` to an empty scratch directory. The standalone harness uses the package's existing universal codec archive.

```sh
export VESPERTINE_CI_NO_AUDIO=1
nice -n 10 bash scripts/iamf/check.sh "$VESPERTINE_IAMF_TESTS" "$work"
nice -n 10 swift test --package-path Packages/VespertineKit -j 2 --filter IAMFPlaybackTests
```

The standalone check covers malformed input, exact seeks and the supplied raw, flat and fragmented inputs. It writes `references.tsv` with one row per reference and container. It checks rate, length, channel count, end of stream, PSNR and a seek against continuous decoding. The suite averages channel PSNR, with 80 dB required for lossless and 30 dB for streams including Opus or AAC. An exact channel can make the mean infinite. The harness also checks the weakest channel. Unsupported outputs have a reason and no score. The package tests exercise the library scanner and simulated output. Neither check measures a physical device or establishes listening quality.
