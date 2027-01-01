//
// Vespertine: Dolby TrueHD encoding (FFmpeg's lossless MLP/TrueHD encoder), for sending what plays to an HDMI receiver
// packed losslessly. Not for the I/O thread: it allocates.
// SPDX-License-Identifier: GPL-3.0-or-later
//
#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct NTHDEncoder NTHDEncoder;

/// An encoder for `channels` channels (2: stereo; 6: 5.1 as L R C LFE Ls Rs) of 24-bit samples at `rate` (44.1, 48,
/// 88.2, 96, 176.4 or 192 kHz), with a major sync (a point a decoder can start from) every `syncInterval` access
/// units (8 to 128). NULL for anything else.
NTHDEncoder *_Nullable nthd_encoder_create(int rate, int channels, int syncInterval);
void nthd_encoder_destroy(NTHDEncoder *_Nullable e);
/// Samples in one access unit (40, 80 or 160).
int nthd_encoder_unit_samples(const NTHDEncoder *_Nonnull e);
/// Encodes one access unit's worth of interleaved samples (`nthd_encoder_unit_samples` frames, each sample a 24-bit
/// value in an int32: -8388608...8388607), or with `samples` NULL, flushes one unit still held. The encoder holds back
/// `syncInterval` units. Writes at most one access unit to `out` and returns its length in bytes, 0 when none came out
/// yet (or, flushing, none is left), or -1 on error (the unit is then too big for `capacity`, or the encoder failed).
int nthd_encoder_encode(NTHDEncoder *_Nonnull e, const int32_t *_Nullable samples, uint8_t *_Nonnull out, int capacity);
