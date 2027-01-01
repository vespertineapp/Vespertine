# Third-party notices

Vespertine source is GPL-3.0-or-later (see [LICENSE](LICENSE)). The combined Mac build that includes oadec uses GPL-3.0-only. It includes the components below, each under its own license. The complete source of Vespertine, including the scripts that build the bundled FFmpeg decoders, is in this repository, so any component can be rebuilt and relinked.

| Component | License | Used for | Source |
|---|---|---|---|
| SFBAudioEngine 0.14.0 | MIT | Decoders, DSD/DoP, metadata reading, ReplayGain | https://github.com/sbooth/SFBAudioEngine |
| dsd2pcm (in SFBAudioEngine) | BSD-2-Clause | DSD to PCM conversion | https://github.com/sbooth/SFBAudioEngine |
| EBU R128 loudness analyzer (in SFBAudioEngine; Copyright 2024 Google LLC) | Apache-2.0 | Loudness analysis | https://github.com/sbooth/SFBAudioEngine |
| AVFAudioExtensions 0.5.1, CXXAudioRingBuffer 0.2.0, CXXDispatchSemaphore 0.4.1, CXXMessageQueue 0.2.2, CXXQueue 0.1.1, CXXUnfairLock 0.3.1 | MIT | SFBAudioEngine's helper packages | https://github.com/sbooth |
| GRDB.swift 7.11.1 | MIT | The library database | https://github.com/groue/GRDB.swift |
| Sparkle 2.10.0 | MIT, with bundled BSD-style components | Software updates | https://github.com/sparkle-project/Sparkle |
| TagLib (CXXTagLib 2.3.2) | LGPL-2.1 / MPL-1.1 | Reading and writing tags | https://taglib.org |
| libFLAC, libogg, libvorbis, libopus, opusfile | BSD-3-Clause | FLAC, Ogg Vorbis and Opus | https://xiph.org |
| Speex (CSpeex 1.2.1) | BSD-3-Clause | Speex | https://www.speex.org |
| WavPack | BSD-3-Clause | WavPack (SFBAudioEngine's build); a second, prefixed build with DSD support for WavPack DSD (`Vendor/WavPackDSD.xcframework`, WavPack 5.8.1) | https://www.wavpack.com |
| Monkey's Audio (CXXMonkeysAudio 12.13.0) | BSD-3-Clause | APE | https://monkeysaudio.com |
| Musepack decoder | BSD-3-Clause | Musepack | https://www.musepack.net |
| mpg123 | LGPL-2.1 | MP3 | https://www.mpg123.de |
| libsndfile | LGPL-2.1 | WAV, AIFF and other PCM containers | https://libsndfile.github.io/libsndfile/ |
| LAME | LGPL-2.0 | MP3, from SFBAudioEngine's bundled libraries | https://lame.sourceforge.io |
| TTA | LGPL-3.0 | True Audio | https://sourceforge.net/projects/tta/ |
| DUMB (CDUMB 2.0.3) | DUMB license (zlib-like) | Tracker formats | https://github.com/kode54/dumb |
| MacinDecode-AC4-Core 0.3.0 | MIT | AC-4 channel PCM, IMS metadata and A-JOC scenes | [Source (v0.3.0)](https://github.com/SakuzyPeng/MacinDecode-AC4-Core/tree/v0.3.0) |
| oadec 0.22.0 (blast1see) | GPL-3.0-only | TrueHD object decoding and speaker rendering | [Pinned source](https://github.com/blast1see/oadec/tree/8f47ba17708561dd12dd1b47a92db77ca38af2b2), [notice](App/Licenses/oadec.txt) |
| OpenJOC 0.23.0 | Apache-2.0 | E-AC-3 JOC reconstruction and speaker rendering, without embedded HRTFs | [Source](https://github.com/chyinan/OpenJOC/tree/af2eb28cb87f0e953ad248b0053b21ba3cb0ce4b) |
| Rust standard library and libm 0.2.16 (decoder dependency) | MIT / Apache-2.0 and component notices | AC-4 decoder | [Rust](https://github.com/rust-lang/rust), [libm](https://github.com/rust-lang/libm) |
| FFmpeg 9.0.2 (a subset) | LGPL-2.1-or-later | Disc and transport audio, Windows Media, ATRAC, RealAudio, DTS, DTS-HD, TrueHD/MLP, Dolby E and SMPTE 337M, Dolby Digital modes macOS gets wrong, Dolby TrueHD encoding for receivers ("Keep speakers in place"), TAK, Matroska/WebM audio (FLAC, ALAC, AAC, MP3, Vorbis, Opus, WavPack, TTA, APE, PCM), DSD | https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz |
| MAT framing for Dolby TrueHD, after FFmpeg's `libavformat/spdifenc.c` (Copyright (c) 2009 Bartlomiej Wolowiec, Copyright (c) 2010, 2020 Anssi Hannula, Copyright (c) 2010 Carl Eugen Hoyos) | LGPL-2.1-or-later | Dolby TrueHD sent to a receiver untouched | [`Packages/VespertineKit/Sources/VespertineAudio/TrueHDBitstream.swift`](Packages/VespertineKit/Sources/VespertineAudio/TrueHDBitstream.swift) |
| DST decoder, from FFmpeg's `libavcodec/dstdec.c` (Copyright (c) 2014 Peter Ross) | LGPL-2.1-or-later | DST-compressed SACD audio | [`Packages/VespertineKit/Sources/CVespertineDTS/vespertine_dst.c`](Packages/VespertineKit/Sources/CVespertineDTS/vespertine_dst.c) |

Versions are the ones in the app's lockfile, [`App/Package.resolved`](App/Package.resolved), which release builds are held to. The full license and copyright text of every component ships inside the app, in `Contents/Resources/Licenses` (from [`App/Licenses`](App/Licenses), including SFBAudioEngine's `ACKNOWLEDGMENTS.md` at the shipped version). The FFmpeg source the decoders are built from is attached to every GitHub release; the other LGPL libraries' sources are linked above, and the prebuilt ones come from SFBAudioEngine's `*-binary-xcframework` packages, whose repositories hold the build scripts.

The SFBAudioEngine dependencies ship as prebuilt xcframeworks and are embedded in `Contents/Frameworks`. Each is signed with Vespertine's identity.

## Spatial file readers

The DirectSpeakers track reader implements a subset of [ITU-R BS.2088-2](https://www.itu.int/rec/R-REC-BS.2088/en) and the common definitions in [ITU-R BS.2094-2](https://www.itu.int/rec/R-REC-BS.2094/en). It uses no third-party renderer or copied XML definitions.

The WAVE parser, square and cube speaker matrices and DTS core preflight are Vespertine code (GPL-3.0-or-later). The format references are Martin Leese's [B-format WAVE description](https://www.ambisonic.net/fileformats.html) and [ETSI TS 102 114 V1.5.1](https://www.etsi.org/deliver/etsi_ts/102100_102199/102114/01.05.01_60/ts_102114v010501p.pdf). DTS demultiplexing and raw AC-3 and E-AC-3 decoder fallback use the FFmpeg build credited above. The two core fixtures contain generated silence encoded with FFmpeg's DCA encoder.

## TrueHD objects

The [TrueHD adapter](scripts/ac4/src/truehd.rs) links six oadec crates under GPL-3.0-only. The project contributor agreement does not change upstream rights. The universal archive is built in one pass from the locked [manifest](scripts/ac4/Cargo.toml) by [build-ac4-decoder.sh](scripts/build-ac4-decoder.sh), which fetches oadec and MacinDecode at pinned revisions. A binary release must offer the corresponding source under [GPLv3](https://www.gnu.org/licenses/gpl-3.0.en.html): this repository at the release tag, the two pinned upstream revisions and the crate sources named in [Cargo.lock](scripts/ac4/Cargo.lock). Every GitHub release attaches the MacinDecode and oadec source archives and the OpenJOC crate files it was built from, each checked against the SHA-256 pinned in the build script or Cargo.lock ([decoder-sources.sh](scripts/decoder-sources.sh)). The ETSI table inputs are ETSI copyright and not included; the build downloads them from ETSI and checks their SHA-256.

oadec's synthetic Atmos scene is not in this repository. It was encoded with Dolby Encoding Engine and has no redistribution terms of its own. [fetch-truehd-scene.sh](scripts/fetch-truehd-scene.sh) downloads it from the pinned revision for the optional object tests.

## AC-4 and E-AC-3 JOC

Source builds can link [Stageweft](https://github.com/vespertineapp/ac4-decoder), Vespertine’s independent AC-4 decoder (GPL-3.0-or-later). For such a build, include the exact Stageweft source revision and any local changes in the corresponding source offer. Its ETSI inputs and locally generated numeric data are separate from the code and are excluded from the application and source archives. See [developer setup](docs/DEVELOPMENT.md#stageweft).

The [JOC adapter](scripts/ac4/src/joc.rs) uses the OpenJOC packet API. Cargo verifies the crate checksums in [Cargo.lock](scripts/ac4/Cargo.lock). The app includes the [Rust dependency and license list](App/Licenses/OpenJOC.txt). [JOCForge](https://github.com/chyinan/JOCForge) 1.3.0 generated the synthetic test signal from [this script](scripts/make-joc-fixture.py) and is not included in the app.

The Mac build links a static universal library built by [build-ac4-decoder.sh](scripts/build-ac4-decoder.sh). The [adapter](scripts/ac4/src/lib.rs) uses MacinDecode's bounded media reader and scene API. The upstream build generates tables from its checksum-pinned ETSI TS 103 190 inputs. The upstream MIT notice, Rust library notices and libm license are in `App/Licenses`. This is an independent experimental decoder. Review redistribution and patent licensing before publishing binaries.

## FFmpeg

Vespertine links a small, static build of FFmpeg 9.0.2, made from FFmpeg's release tarball (SHA-256 `8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e`) by [`scripts/build-dts-decoder.sh`](scripts/build-dts-decoder.sh), which verifies the checksum. The build starts with `--disable-everything`. The [build manifest](Packages/VespertineKit/Vendor/FFmpegDCA.xcframework/VERSION.txt) lists the decoders, parsers, demuxers and the one encoder, FFmpeg's TrueHD encoder (`libavcodec/mlpenc.c`). The script applies one small patch to that file before building, [`scripts/patches/ffmpeg-9.0.2-mlpenc-truehd.patch`](scripts/patches/ffmpeg-9.0.2-mlpenc-truehd.patch), which declares TrueHD's 18 Mb/s peak rate and marks stereo as plain stereo. For 5.1 it also supplies a stereo downmix and lossless reconstruction matrices, bounds each block's payload and handles short streams. The patched file stays under the LGPL 2.1 or later, and every release attaches the patch beside the tarball. The only protocol is `file`. FFmpeg's Opus decoder uses `libswresample`.

Dolby E decoding, parsing and SMPTE 337M reading use FFmpeg’s `libavcodec/dolby_e*` and `libavformat/s337m.c` (Copyright © 2017 foo86). Their notice reads “FFmpeg is free software; you can redistribute it and/or modify it under the terms of the GNU Lesser General Public License as published by the Free Software Foundation; either version 2.1 of the License, or (at your option) any later version.” The [bundled LGPL 2.1](App/Licenses/FFmpeg-LGPL-2.1.txt) states in section 6, “As an exception to the Sections above, you may also combine or link a "work that uses the Library" with the Library to produce a work containing portions of the Library, and distribute that work under terms of your choice, provided that the terms permit modification of the work for the customer's own use and reverse engineering for debugging such modifications.” The remainder of section 6 describes the notice and relinking requirements. This software licence makes no claim about patent rights.

It is built without `--enable-gpl` or `--enable-nonfree`, so it stays LGPL. To use your own FFmpeg build, run the script and it regenerates `Packages/VespertineKit/Vendor/FFmpegDCA.xcframework`; then rebuild Vespertine as described in the README.

## WavPack with DSD

SFBAudioEngine's prebuilt WavPack is compiled without DSD support, so [`scripts/build-wavpack-dsd.sh`](scripts/build-wavpack-dsd.sh) builds libwavpack 5.8.1 from WavPack's unmodified release tarball (SHA-256 `7322775498602c8850afcfc1ae38f99df4cbcd51386e873d6b0f8047e55c0c26`, BSD-3-Clause, Copyright (c) David Bryant) with `ENABLE_DSD`, static and universal, into `Packages/VespertineKit/Vendor/WavPackDSD.xcframework`. Every global symbol is renamed with a `vtwv_` prefix at compile time so it can't be confused with the WavPack in SFBAudioEngine. Its licence text ships in the xcframework and as `WavPack.txt`.

## DST decoder

SACD images often store their audio compressed with DST (Direct Stream Transfer, ISO/IEC 14496-3 subpart 10). FFmpeg's DST decoder only puts out PCM, which can't go to a DAC as DoP, so [`vespertine_dst.c`](Packages/VespertineKit/Sources/CVespertineDTS/vespertine_dst.c) is a copy of it (from FFmpeg's `libavcodec/dstdec.c`, by Peter Ross) that returns the decoded DSD instead. It stands alone, with its own bit reader in place of FFmpeg's internal one, and rejects frames that can't be valid instead of decoding them. The file says what was changed and when. It keeps FFmpeg's license, the LGPL 2.1 or later (its text ships as `FFmpeg-LGPL-2.1.txt`), and is compiled from source with the rest of Vespertine. The SACD image layout (Master TOC, area TOCs, audio sectors) follows the Scarlet Book as documented by the open-source [SACD Ripper](https://github.com/sacd-ripper/sacd-ripper) project; Vespertine's reader is its own code, and none of SACD Ripper's is included.

## The iPhone and iPad app

Vespertine for iPhone and iPad (`RemoteApp`) is under the GPL-3.0-or-later with the App Store exception ([`Packages/VespertineRemoteKit/APP-STORE-EXCEPTION.md`](Packages/VespertineRemoteKit/APP-STORE-EXCEPTION.md)). It carries none of the LGPL components above and no FFmpeg. To open APE, WavPack, Ogg Vorbis and Opus files from a share it includes these libraries, all BSD-3-Clause, in the same builds the Mac app uses (`Packages/VespertineDecoders`):

| Component | License | Used for | Source |
|---|---|---|---|
| Monkey's Audio (CXXMonkeysAudio 12.13.0) | BSD-3-Clause | APE | https://monkeysaudio.com |
| WavPack (wavpack-binary-xcframework 0.2.0) | BSD-3-Clause | WavPack | https://www.wavpack.com |
| libogg (ogg-binary-xcframework 0.1.3) | BSD-3-Clause | The Ogg container | https://xiph.org |
| libvorbis, libvorbisfile (vorbis-binary-xcframework 0.1.2) | BSD-3-Clause | Ogg Vorbis | https://xiph.org |
| libopus, opusfile (opus-binary-xcframework 0.3.0) | BSD-3-Clause | Opus | https://xiph.org |

Their license and copyright texts are shown in the app under Settings › About › Licenses (the files in [`App/Licenses`](App/Licenses)).

## AirPlay

AirPlay Players (beta, off by default) sends to AirPlay 1 (RAOP) receivers with Vespertine's own code. The protocol has no public specification: the packet layouts and the order of requests follow what the open-source senders and receivers do, namely [OwnTone](https://github.com/owntone/owntone-server) (GPL-2.0-or-later), [libraop](https://github.com/philippe44/libraop) (MIT) and [shairport-sync](https://github.com/mikebrady/shairport-sync). None of their code is included. One value is taken from them: the AirPort Express RSA public key (a 2048-bit modulus), which every open sender carries and which receivers that ask for encryption expect the audio key to be wrapped with. It is a public key only; Vespertine holds no private key of Apple's and does not use FairPlay. For receivers that list MFi authentication, Vespertine sends the `/auth-setup` request such receivers expect before a session (described in the [unofficial AirPlay specification](https://openairplay.github.io/airplay-spec/)) and does not check the receiver's certificate; Vespertine is not part of Apple's MFi Program and holds no MFi key or certificate.

Pairing with HomePod, Apple TV and other AirPlay 2 receivers (in progress) is Vespertine's own code as well: SRP-6a as published in RFC 2945 and RFC 5054, and the HomeKit-style pair-setup and pair-verify messages. [pyatv](https://github.com/postlund/pyatv) (MIT) and OwnTone were read to confirm the order of messages and the labels keys are derived under, and pyatv's SRP library was used to make test values. None of their code is included, and no MFi licence or Apple key is involved.

## Trademarks

Dolby, Dolby Atmos, Dolby Digital, Dolby Digital Plus and Dolby TrueHD are trademarks of Dolby Laboratories. DTS, DTS-HD Master Audio and DTS:X are trademarks of DTS, Inc. Apple, AirPods, AirPods Max and Spatial Audio are trademarks of Apple Inc. Vespertine names these formats and products only to describe what it plays. It is not certified, licensed or endorsed by Dolby, DTS or Apple, and it does not use their logos.

## IAMF speaker matrices

The selected speaker and ambisonics gain tables in IAMFMatrices.swift are adapted from
Alliance for Open Media's IAMF Tools, iamf/cli/renderer/gains/precomputed_gains.cc,
Copyright (c) 2024, Alliance for Open Media. All rights reserved.

The BSD 3-Clause Clear licence permits redistribution under these conditions.
“Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:”

[Full conditions, disclaimer and separate AOM Patent License 1.0](App/Licenses/IAMF.txt).
The software licence grants no patent rights. No patent clearance is asserted.

The 7.1.5.4 and 10.2.9.3 input matrices and 7.1.5.4 ambisonics output matrices
come from the Alliance for Open Media Open Audio Renderer, src/renderer/ear/m2m_rdr.c
and h2m_rdr.c. IAMFObjects.swift implements the speaker positions, room coordinate
conversion and panning rules from src/oar_utils.c and src/renderer/olr.
Copyright (c) 2025, Alliance for Open Media.
All rights reserved. The [licence and patent terms](App/Licenses/IAMF.txt) are included.

“Redistribution and use in source and binary forms, with or without modification, are permitted (subject to the limitations in the disclaimer below) provided that the following conditions are met:”
