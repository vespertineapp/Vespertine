// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>

typedef struct VAC4Decoder VAC4Decoder;
typedef struct { uint64_t length; uint32_t rate, mask; } VAC4Format;
// Caller owns the context until close. No overlapping calls on the same instance.
typedef int32_t (*VAC4ReadAt)(void * _Nonnull, uint64_t, uint8_t * _Nonnull, int32_t);
VAC4Decoder * _Nullable vac4_open(void * _Nonnull, VAC4ReadAt _Nonnull, uint64_t, bool raw, VAC4Format * _Nonnull);
void vac4_close(VAC4Decoder * _Nonnull);
bool vac4_seek(VAC4Decoder * _Nonnull, uint64_t frame);
// Interleaved Float32 in ascending WAVE speaker-mask order. Returns frames, 0 at EOF, -1 on error.
int32_t vac4_read(VAC4Decoder * _Nonnull, float * _Nonnull, int32_t capacityFrames);
