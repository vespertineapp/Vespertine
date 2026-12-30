`dts-cd-tones.wav`: 2.5 s of synthesized 5.1 test tones (L 440 Hz, R 550, C 660, LFE 60, Ls 770, Rs 880),
encoded to DTS at 768 kb/s with FFmpeg's `dca` encoder (the sines were joined without an explicit map, which
rotates the front three, so they were fed C, L, R; FFmpeg's decoder confirms L 440, R 550, C 660), each frame padded to the DTS-CD frame size
(1792 bytes) and packed into 14-bit words stored as 16-bit / 44.1 kHz stereo PCM, exactly like a DTS CD:
one 512-sample DTS frame per 512 WAV frames (216 frames, 110,592 WAV frames).

`dolby-digital-tones.ac3`, `dolby-digital-plus-tones.ec3`, `dolby-digital-plus-tones.m4a`: 1.5 s of the same
5.1 tones at 48 kHz (joined with an explicit map: FL 440, FR 550, FC 660, LFE 60, SL 770, SR 880), encoded with
FFmpeg's `ac3` / `eac3` encoders at 384 kb/s; the M4A holds the same E-AC-3 stream in MP4.

`dts-tones.dts` / `dts-tones.mka`: 1 s of the 5.1 tones (explicit map) as a raw DTS stream (FFmpeg `dca`, 768 kb/s)
and the same stream in Matroska with title/artist/album tags. `truehd-tones.thd` / `truehd-tones.mka`: the same
tones as 24-bit 48 kHz Dolby TrueHD (FFmpeg's experimental `truehd` encoder), raw and in Matroska;
`truehd-source.flac` is the 24-bit PCM they were encoded from (TrueHD is lossless, so decoding must match it exactly).

`truehd-noise-96k.mka`: 0.6 s of pink noise in 5.1 at 96 kHz as Dolby TrueHD in Matroska (access units of 80 samples and
of varying size, unlike the tones):
`ffmpeg -f lavfi -i "anoisesrc=d=0.6:c=pink:r=96000:a=0.3:s=7,aformat=sample_fmts=s32:channel_layouts=5.1" -c:a truehd -strict -2 -f truehd n.thd`,
then `ffmpeg -i n.thd -c copy truehd-noise-96k.mka`.

`truehd-tones.spdif.sha256`, `truehd-noise-96k.spdif.sha256`, `truehd-tones.first-burst.spdif`: what FFmpeg's S/PDIF
muxer (FFmpeg 9.0.2, `libavformat/spdifenc.c`) makes of the two TrueHD streams, which `TrueHDBitstreamTests` holds
Vespertine's MAT framer to: `ffmpeg -i truehd-tones.mka -c copy -f spdif truehd-tones.spdif` (IEC 61937-9: one
61,440-byte burst per MAT frame, 16-bit little-endian words). The whole output is 3 MB, so the fixtures are the SHA-256
of each 61,440-byte burst in order, one per line, and the first burst in full. FFmpeg warns about timestamps that
don't increase (a container's millisecond times are longer than an access unit); the packets are written all the same.
To check another file, a Dolby Atmos one included, against your own FFmpeg, set `VESPERTINE_TRUEHD_SAMPLE` to its
path and run `swift test --filter TrueHDBitstreamTests`: the test muxes it with `ffmpeg -f spdif` and compares every
byte. No commercial TrueHD or Atmos audio is in the repository.

`dts-channel-change.dts`: a raw DTS stream whose channel count changes partway: 0.1 s of a 440 Hz sine in stereo, then
0.1 s of a 550 Hz sine in 5.1 (on every channel), each encoded on its own with FFmpeg's `dca` encoder (`-strict -2`,
768 kb/s, 48 kHz) and the two files joined byte for byte (`cat`).

`umik-synthetic.txt` / `umik-synthetic_90deg.txt`: synthetic calibration files laid out like a miniDSP UMIK-1 download
(serial 0000001, made up), 0° and 90°: a quoted `Sens Factor` / `SERNO` header line (the 90° file adds a second quoted
comment line), CRLF line endings, a trailing blank line on the 0° file, and 615 tab-separated frequency (Hz) and level
(dB) rows from 10.054 Hz to 20016.816 Hz. The levels are a smooth made-up curve; the 90° file falls about 2 dB more at
15 kHz. No real microphone's data is in the repository.

`room-zd3-umik-impulse.wav`, `room-umik-noise.wav`, `room-umik-start-transient.wav`: 48 kHz mono float32, cut from the
first real room measurement (29 October 2026, Fosi Audio ZD3 USB DAC, UMIK-1, one speaker). The impulse response (8448
samples, 256 before its peak, last 2048 faded) was recovered from a route-check sweep at that run's volume by regularised
deconvolution over 40 Hz-20 kHz, using only the sweep and the second timing tone; the real arrival was 3859 samples
(80 ms) after playback started. The noise is 0.25 s of the microphone with nothing playing (about -63 dBFS rms, mostly
below 200 Hz); the start transient is the first 0.25 s of a capture, the thump the UMIK-1 records as its stream starts
(peak -31 dBFS). No speech or other room sound is audible in them.

`golden-pcm.json`: SHA-256 hashes of what the engine sends the device for each case in `GoldenPCMTests.swift`, with
the device formats each case ran in. The files those cases play are made by the test itself (integer arithmetic only,
so the same bytes on every Mac), apart from the Dolby and DTS fixtures above. Recorded with
`VESPERTINE_GOLDEN_RECORD=1 swift test --filter GoldenPCM`; `recordedOn` names the Mac the float-processing cases
(resampling, downmix, DSD to PCM, digital volume) were recorded on, the only kind of Mac they're compared on.

`Formats/`: 0.15.1 format fixtures, all synthesized tones (no recordings) except `tak-excerpt.tak`. Made with the
script in `docs/fixtures/make-format-fixtures.sh`.
- `stereo24.flac`, `surround16.flac`: 1 s of tones, 24-bit stereo (L 440 Hz, R 550) and 16-bit 5.1 (FL 440, FR 550, FC 660,
  LFE 60, SL 770, SR 880), the sources the lossless Matroska files must decode to exactly.
- `flac-stereo.mka`, `alac-stereo.mka`, `wavpack-stereo.mka`, `tta-stereo.mka`, `pcm-stereo.mka` (0.25 s): the stereo source as FLAC, ALAC, WavPack, TTA and PCM in Matroska (title, artist, album tags on the first).
  `two-streams.mka`: the stereo source (title "Stereo mix") and the 5.1 source (title "Surround mix") as two FLAC streams.
  `aac-stereo.mkv`, `mp3-stereo.mka`, `vorbis-stereo.webm`: the stereo source as AAC (FFmpeg), MP3 (LAME) and Vorbis (FFmpeg).
  `opus-51.mka` / `.webm` / `.opus`: the 5.1 source as Opus (libopus, channel mapping family 1, so the side pair is the rear pair).
- `gapless.mp3`, `gapless.m4a`, `gapless.opus`: exactly 2 s (96,000 samples at 48 kHz) of a 440 Hz cosine starting on its
  peak, encoded with LAME (Xing/LAME tag), Apple's AAC encoder (`afconvert`, priming and remainder in the MP4) and libopus
  (pre-skip). A decoder that keeps the encoder's delay or padding shows in the length and in the first samples.
- `cue-block.flac` (a FLAC CUESHEET block) and `cue-tag.flac` (a `CUESHEET=` Vorbis comment): the stereo source split into
  "First" (0:00) and "Second" (0:37), for the embedded-CUE import.
- `xhe-stereo.m4a`: the stereo source as real xHE-AAC (USAC), encoded with the xHE-AAC encoder in
  github.com/mstorsjo/fdk-aac (Apache-2.0 + Fraunhofer licence; a tool for making this file, not shipped) at 64 kb/s,
  then copied into MP4 with `afconvert`.
- `apac-51.caf`: the 5.1 source as Apple Positional Audio Codec (`afconvert -d apac`).
- `tak-excerpt.tak`: the first 1 s (4 whole frames, 44.1 kHz stereo 16-bit) of FFmpeg's FATE sample `tak/luckynight-partial.tak`,
  fetched from a GitHub mirror of the FATE suite (luke-cha/fate-suite; FFmpeg's samples server was unreachable). It is
  the only recorded music here, one second of it; its sample count in the TAK header is the original's (9.5 s). The
  expected PCM hash in the test comes from FFmpeg's own TAK decoder with every frame's CRC checked.

`Formats/*.wv`: DSD in WavPack, made with WavPack 5.8.1's `wavpack` from DSD synthesized by
`docs/fixtures/make-wavpack-dsd-fixtures.py` (a 2nd-order sigma-delta of one tone per channel, written as DSDIFF and as DSF):
`dsd64-stereo-from-dsdiff.wv` and `dsd64-stereo-from-dsf.wv` (the same DSD from a DSDIFF file and from a DSF file, which
stores bytes least significant bit first; 6 SACD frames, 0.08 s), `dsd128-stereo.wv` (3 frames at DSD128) and
`dsd64-5.1.wv` (3 frames, L R C LFE Ls Rs). The tests hold the SHA-256 of the DSD each was made from; `wvunpack --dff`
returns the DSDIFF files byte for byte. `pcm-stereo24.wv` is the 24-bit stereo source as ordinary WavPack, to check the
DSD reader leaves PCM files to the PCM decoder.

### Additional transport and disc fixtures

All four files in `Formats` use synthetic tones.

- `dolby-streams.ts` remuxes packets from the AC-3 and E-AC-3 tone fixtures above into separate MPEG transport streams in one file.
- `bluray-lpcm.m2ts` contains 500 Hz and 1500 Hz stereo tones encoded as 24-bit 96 kHz Blu-ray LPCM with FFmpeg.
- `mlp-stereo.aob` uses 0.3 s of 500 Hz and 1500 Hz stereo tones at 96 kHz. FFmpeg's experimental MLP encoder used planar 32-bit input. A test multiplexer placed whole access units into private stream 1 packets with substream ID 0xa1, 90 kHz timestamps and 2048-byte DVD sectors. The tests build the ISO files in memory.
- `unclocked.ra` uses FFmpeg's RealMedia muxer and `real_144` encoder with a 687 Hz sine, 1.2 seconds, mono at 8 kHz. Its packet timestamps are all zero.

`Formats/ajoc-move.ac4` contains eight synthetic test tones as AC-4 A-JOC objects
and one LFE tone. One moves from centre to top rear right. Regenerate with
`python3 scripts/make-ajoc-fixture.py Packages/VespertineKit/Tests/VespertineAudioTests/Fixtures/Formats/ajoc-move.ac4`
using Python 3.14, NumPy and iclforge 0.14.0b1. No listening material is used.
