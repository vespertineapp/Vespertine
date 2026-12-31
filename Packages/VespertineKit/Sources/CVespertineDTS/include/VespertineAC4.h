// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>

typedef struct VAC4Decoder VAC4Decoder;
// ims = 0 ordinary, 1 IMS, 2 IMS from Atmos, 3 estimated spatial mix. presentation: the one playing (zero-based, TOC order).
typedef struct { uint64_t length; uint32_t rate, mask, objects, ims, sceneChannels, presentation; } VAC4Format;
// Caller owns the context until close. No overlapping calls on the same instance.
typedef int32_t (*VAC4ReadAt)(void * _Nonnull, uint64_t, uint8_t * _Nonnull, int32_t);
// presentation: the one to play, or -1 for the first one that decodes.
VAC4Decoder * _Nullable vac4_open_scene(void * _Nonnull, VAC4ReadAt _Nonnull, uint64_t, bool raw, bool estimateIMS, bool wide, int32_t presentation, VAC4Format * _Nonnull);
// A presentation as the stream's first frames describe it. Text is NUL-terminated UTF-8, empty when not given.
typedef struct { uint32_t index; char language[16]; char summary[96]; char kind[32]; } VAC4Presentation;
// Writes up to max presentations and returns how many the stream has, -1 when it can't be read.
int32_t vac4_presentations(void * _Nonnull, VAC4ReadAt _Nonnull, uint64_t, bool raw, VAC4Presentation * _Nullable, int32_t max);
// Why presentation 0 doesn't decode: 1 speaker layout, 2 more substreams than supported, 3 multiple, HSF or alternative
// substreams, 4 an object assignment of the bed; 0 when it decodes or for another reason; -1 when unreadable.
int32_t vac4_refusal(void * _Nonnull, VAC4ReadAt _Nonnull, uint64_t, bool raw);
void vac4_close(VAC4Decoder * _Nonnull);
bool vac4_seek(VAC4Decoder * _Nonnull, uint64_t frame);
// Interleaved Float32. Channel presentations use ascending WAVE speaker-mask order.
// Rendered scenes have mask 0, sceneChannels 12 or 16 and use L R C LFE BL BR
// SL SR TFL TFR TBL TBR followed on wide outputs by WL WR TML TMR. Returns frames, 0 at EOF, -1 on error.
int32_t vac4_read(VAC4Decoder * _Nonnull, float * _Nonnull, int32_t capacityFrames);

typedef struct VAC4Carrier VAC4Carrier;
typedef struct { uint64_t length; uint32_t baseRate, factor; } VAC4CarrierInfo;
// available is a link rate mask (1 = 48, 2 = 44.1, 4 = 192, 8 = 176.4 kHz).
// Caller retains context through close. Buffer holds two 16-bit words per frame.
VAC4Carrier * _Nullable vac4_carrier_open(void * _Nonnull, VAC4ReadAt _Nonnull, uint64_t, bool raw, uint32_t available, VAC4CarrierInfo * _Nonnull);
int32_t vac4_carrier_read(VAC4Carrier * _Nonnull, int16_t * _Nonnull, int32_t capacityFrames);
int64_t vac4_carrier_seek(VAC4Carrier * _Nonnull, uint64_t frame);
void vac4_carrier_close(VAC4Carrier * _Nonnull);

typedef struct VJOCDecoder VJOCDecoder;
VJOCDecoder * _Nullable vjoc_open_scene(bool wide);
// One complete E-AC-3 access unit, or size zero once to drain. Interleaved
// 48 kHz Float32, 12 or 16 channels in scene order. Negative on error.
int32_t vjoc_push(VJOCDecoder * _Nonnull, const uint8_t * _Nullable packet, int32_t size,
                  float * _Nonnull, int32_t capacityFrames);
void vjoc_close(VJOCDecoder * _Nonnull);

typedef struct VTrueHDRenderer VTrueHDRenderer;
VTrueHDRenderer * _Nullable vthd_open(void);
// One complete 48 kHz TrueHD unit. Writes 40 interleaved 7.1.4 frames
// in WAVE order or returns -1 for an unsupported or damaged presentation.
int32_t vthd_push(VTrueHDRenderer * _Nonnull, const uint8_t * _Nonnull packet, int32_t size,
                  float * _Nonnull, int32_t capacityFrames);
void vthd_close(VTrueHDRenderer * _Nonnull);
