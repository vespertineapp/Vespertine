#!/bin/zsh
# Builds the FFmpeg pieces Vespertine uses for formats macOS can't decode: the DTS decoder (DTS CDs,
# DTS-WAV, DTS-HD Master Audio), Dolby TrueHD, the Dolby Digital modes macOS's own decoder scrambles
# (2/1, 3/0+LFE, 3/1+LFE; everything else stays with Apple's), the containers they come in (.dts, .dtshd,
# .thd/.mlp, .ac3/.ec3, Matroska) and DSD at any rate (.dsf/.dff: FFmpeg's DSD to PCM conversion). Also TAK
# (.tak) and the codecs Matroska/WebM audio carries (FLAC, ALAC, AAC incl. xHE-AAC/USAC, MP3, Vorbis, Opus,
# WavPack, TTA, Monkey's, PCM; FFmpeg's Opus decoder needs libswresample, so that is linked too). DST is not built: FFmpeg's decoder returns PCM, and `vespertine_dst.c` decodes it to
# DSD for DoP. One encoder: Dolby TrueHD (libavcodec/mlpenc.c, mono to 5.1), which packs what
# Vespertine plays losslessly for an HDMI receiver ("Keep speakers in place"), with one small change kept in
# scripts/patches/ffmpeg-9.0.2-mlpenc-truehd.patch (LGPL-2.1-or-later, like the file it changes): its headers declare
# TrueHD's own 18 Mb/s peak instead of 9.6 Mb/s (Vespertine keeps every unit within it), and stereo as plain stereo
# instead of Lt/Rt (Dolby Surround). Only those decoders, parsers, demuxers
# and that encoder (LGPL-2.1+), static, universal
# (arm64 + x86_64), packaged as Packages/VespertineKit/Vendor/FFmpegDCA.xcframework.
#
#   scripts/build-dts-decoder.sh [path/to/ffmpeg-X.Y.Z.tar.xz]
#
# Without an argument it downloads the release below and checks its SHA-256.
set -euo pipefail
cd "$(dirname $0)/.."

version=9.0.2
sha256=8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e
out=Packages/VespertineKit/Vendor/FFmpegDCA.xcframework
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

decoders=dca,truehd,mlp,ac3,eac3,dolby_e,dsd_lsbf,dsd_msbf,dsd_lsbf_planar,dsd_msbf_planar,tak
decoders+=,flac,alac,aac,mp3float,vorbis,opus,wavpack,tta,ape
decoders+=,pcm_u8,pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_f64le,pcm_f64be
# Disc and transport audio, Windows Media, ATRAC, RealAudio, QuickTime and alternate MP4 codecs.
decoders+=,pcm_bluray,pcm_dvd,mp1float,mp2float,aac_latm,als,wmav1,wmav2,wmapro,wmalossless,wmavoice
decoders+=,atrac1,atrac3,atrac3p,atrac3al,atrac3pal,atrac9,cook,ra_144,ra_288,ralf,sipro,qdm2,qdmc
decoders+=,pcm_alaw,pcm_mulaw,adpcm_ima_wav,adpcm_ms,adpcm_ima_qt,speex,sbc,qoa
parsers=dca,mlp,ac3,tak,flac,aac,aac_latm,mpegaudio,opus,vorbis
parsers+=,sbc,dolby_e
demuxers=dts,dtshd,truehd,mlp,ac3,eac3,matroska,dsf,iff,tak
demuxers+=,s337m,mpegts,mpegps,mov,ac4,asf,mp3,aac,loas,oma,rm,wav,w64,caf,avi,ogg,flv,sbc,qoa
encoders=truehd

tarball=${1:-}
if [[ -z $tarball ]]; then
  tarball="$work/ffmpeg-$version.tar.xz"
  curl -sSfL "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz" -o "$tarball"
fi
echo "$sha256  $tarball" | shasum -a 256 -c - >/dev/null || { print -u2 "Checksum mismatch for $tarball"; exit 1; }
tar -xf "$tarball" -C "$work"
src="$work/ffmpeg-$version"
patch -s -d "$src" -p1 < scripts/patches/ffmpeg-$version-mlpenc-truehd.patch

for arch in arm64 x86_64; do
  build="$work/build-$arch"
  mkdir -p "$build"
  (cd "$build" && "$src/configure" \
    --prefix=/ --disable-debug --arch=$arch --target-os=darwin --enable-cross-compile \
    --cc="clang -arch $arch -mmacosx-version-min=14.0" \
    --enable-static --disable-shared --disable-programs --disable-doc --disable-network \
    --disable-autodetect --disable-everything --disable-avdevice --disable-avfilter \
    --disable-swscale --disable-x86asm \
    --enable-decoder=$decoders --enable-parser=$parsers --enable-encoder=$encoders \
    --enable-demuxer=$demuxers --enable-protocol=file >/dev/null)
  make -C "$build" -j"${JOBS:-4}" >/dev/null
  make -C "$build" DESTDIR="$work/install-$arch" install >/dev/null
  libtool -static -o "$work/libffmpegdca-$arch.a" "$work/install-$arch/lib/libavformat.a" "$work/install-$arch/lib/libavcodec.a" \
    "$work/install-$arch/lib/libavutil.a" "$work/install-$arch/lib/libswresample.a" 2>/dev/null
done

lipo -create "$work/libffmpegdca-arm64.a" "$work/libffmpegdca-x86_64.a" -output "$work/libffmpegdca.a"
headers="$work/headers"
mkdir -p "$headers"
cp -R "$work/install-arm64/include/libavcodec" "$work/install-arm64/include/libavformat" "$work/install-arm64/include/libavutil" "$headers/"
cat > "$headers/module.modulemap" <<'EOF'
module FFmpegDCA {
    header "libavcodec/avcodec.h"
    header "libavformat/avformat.h"
    header "libavutil/channel_layout.h"
    header "libavutil/frame.h"
    header "libavutil/mem.h"
    link "ffmpegdca"
    export *
}
EOF
rm -rf "$out"
xcodebuild -create-xcframework -library "$work/libffmpegdca.a" -headers "$headers" -output "$out" >/dev/null
cp "$src/COPYING.LGPLv2.1" "$out/LICENSE.FFmpeg-LGPL-2.1.txt"
echo "FFmpeg $version (decoders: ${decoders//,/ }; parsers: ${parsers//,/ }; demuxers: ${demuxers//,/ }; encoders: ${encoders//,/ }), built $(date -u +%Y-%m-%d)" > "$out/VERSION.txt"
echo "Built $out"
