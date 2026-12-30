# Eclipsa Audio playback on Mac

Open an `.iamf` stream or a self-contained MP4 with one IAMF audio track. Label the output channels or configure a speaker group to hear surround. With no usable labels the player chooses stereo. The other destinations are 5.1, 7.1, 5.1.4, 7.1.4 and 9.1.6. The signal path names the mix and speaker layout. Even when the coded input is lossless the result is a render, so the bit-perfect badge stays off.

## Presentations and speakers

`SourceInspector.iamfPresentations(url)` returns presentation IDs, labels, tags and loudness by submix and layout. The levels are integrated loudness in LUFS, digital peak in dBFS and optional true peak in dBTP. This is descriptive metadata. It does not automatically change volume. Pass an ID to `PlayableItem(url: url, iamfMixID: id)` to request that mix. An unavailable ID fails. There is no mix picker in the app yet.

With no ID the decoder prefers the first available presentation that declares the destination and otherwise takes the first available presentation in file order. The scanner uses the widest declared layout among the six supported outputs, with stereo as fallback. The actual playback layout follows the output. The scanner reads mix tags and common MP4 item list tags, preferring the container when both supply a value.

The renderer combines the elements of each submix after their individual gains, applies the submix output gain, then sums the submixes. It applies step, linear and quadratic Bézier mix gains, channel output gain, demixing and reconstruction gain. A matching scalable layer can be used directly. Scene elements use mono channel maps or projection matrices through fourth order. The decoder converts IAMF channel order to the player's labelled speaker order, including the distinction between front and wide speakers in 9.1.6.

IAMF 2.0 mono and dual objects accept polar or 8-bit or 16-bit Cartesian positions. Cartesian room coordinates are mapped to polar sectors. Each elevation layer uses a blend of vector-base and distance-based amplitude panning. The renderer samples the position at each frame boundary and interpolates speaker gains over the frame. A gap returns to the declared default. The current implementation accepts step or inter-linear position blocks spanning one complete audio frame. It refuses other position curves and update intervals.

## Implementation limits

- A Swift reader and renderer use the existing native FFmpeg packet decoders for Opus, FLAC and AAC-LC. The Swift reader unpacks LPCM. There is no linked IAMF reference decoder or additional AAC library. See the [speaker data notices](../THIRD-PARTY-NOTICES.md#iamf-speaker-matrices).
- The reader goes through the player's normal file access in ranges of at most 1 MiB while indexing. It keeps one index entry per temporal unit (its trims, parameter blocks and byte range), reads the unit's packets again when it is decoded and checks them against the index. MP4 `moov` and `moof` boxes are read whole up to 64 MiB in total. Media data is never copied. Indexing reads the whole file once, so a network file starts after its copy has arrived. Reads made in the engine's cancellable section stop when the engine asks, for local files too. Limits: 1,048,576 temporal units or MP4 samples (about 5.8 hours at 20 ms frames), 25,165,824 OBUs, 64 substreams, 16 MiB per temporal unit and 500,000 automation segments including carried segments. A coded frame is limited to 8,192 samples per channel.
- One sequence, one sampling grid and one sample description are supported. MP4 can be flat or fragmented, with media in order. The reader checks sample boundaries, timescale, durations, fragment continuity and a single unit-rate edit against the trims. It discards priming and trailing samples once. There is no encrypted, multi-track or multi-sequence playback. Dedicated binaural rendering is outside the speaker path.
- Seeking uses the unit index. Demixing, reconstruction gain and object positions are advanced without decoding audio and kept every 256 units, so a seek restores them from the nearest checkpoint. LPCM and FLAC then decode only the target unit, and the samples equal playing through. Opus and AAC replay exactly from the start when the target is within 30 seconds of it, or within 30 seconds ahead. Otherwise they decode the larger of half a second and the codec's roll distance before the target with fresh codec state, and the first samples after the target can differ from playing through (measured below). Decoding, panning and indexing run outside the output callback. Compatible items join through the existing PCM ring.
- There is no headphone (binaural) rendering. A mix that declares only a binaural layout is rendered by the speaker path, in stereo on headphones, which is not what its author's binaural render sounds like. There is no mix picker in the app yet. Nobody has listened to the output. It has been compared with the reference decoder's rendered files offline only.
- The reader can discard presentations referencing reserved elements, layouts or codecs. Some unsupported definitions still reject an entire sequence. A decode error stops that path. The player does not reinterpret the first substream as a standalone stereo track.

## Offline verification

From the repository root, set `VESPERTINE_IAMF_TESTS` to a local copy of the reference decoder's tests directory and `work` to an empty scratch directory. The standalone harness uses the package's existing universal codec archive.

```sh
export VESPERTINE_CI_NO_AUDIO=1
nice -n 10 bash scripts/iamf/check.sh "$VESPERTINE_IAMF_TESTS" "$work"
nice -n 10 swift test --package-path Packages/VespertineKit -j 2 --filter IAMFPlaybackTests
"$work/check" "$VESPERTINE_IAMF_TESTS" long
"$work/check" "$VESPERTINE_IAMF_TESTS" gigabyte "$work"
```

The standalone check covers malformed input, exact seeks and the supplied raw, flat and fragmented inputs. It writes `references.tsv` with one row per reference and container. It checks rate, length, channel count, end of stream, PSNR and a seek against continuous decoding. The suite averages channel PSNR, with 80 dB required for lossless and 30 dB for streams including Opus or AAC. An exact channel can make the mean infinite. The harness also checks the weakest channel. Unsupported outputs have a reason and no score. The package tests exercise the library scanner and simulated output. Neither check measures a physical device or establishes listening quality.

Every measured row also seeks back to the middle through the checkpoint path, as a long file does, and records the largest difference from playing through in the `checkpoint seek` column. On the supplied streams all 1,191 lossless rows were identical. About 333 Opus rows and 9 AAC rows started their preroll after the first unit. All AAC rows were identical, and the largest Opus difference was −139.0 dBFS. The other lossy streams are under about a second long, so their preroll reached the first unit and they were identical.

`long` builds a 315 MB LPCM stream in memory (more than the old 256 MiB limit) and seeks in it, and makes a four-minute stateful stream from stream 36 (demixing and reconstruction gain) by repeating its units. A seek near the end took 0.003 s and returned the same samples as playing through. Before checkpoints it took 1.70 s. `gigabyte` writes 1.08 GB of 24-bit third-order ambisonics (16 LPCM substreams, 470 s) into the given folder, indexes it, seeks to 90%, 10% and 50%, plays it through to 7.1.4 and deletes it. On an Apple silicon Mac with the file in the page cache, indexing took 0.23 s, memory grew by 7.5 MiB after indexing and by at most 9.3 MiB while playing, each seek call took under 2 ms, and every seek matched playing through. The play-through ran at 32.8 times real time. The opt-in package test `IAMFLongFileTests` (set `VESPERTINE_IAMF_LONG_DIR`) opens the same kind of file through the player's file access.

