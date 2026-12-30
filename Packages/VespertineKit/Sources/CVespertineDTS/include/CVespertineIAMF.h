// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <stdint.h>
#include <stdbool.h>

typedef struct NIAMFPacketDecoder NIAMFPacketDecoder;
enum { NIAMF_OPUS = 1, NIAMF_FLAC, NIAMF_AAC };
NIAMFPacketDecoder *_Nullable niamf_create(int codec, int channels, int rate, int frames,
                                           const uint8_t *_Nullable config, int size);
void niamf_destroy(NIAMFPacketDecoder *_Nullable decoder);
bool niamf_packet(NIAMFPacketDecoder *_Nonnull decoder, const uint8_t *_Nonnull packet,
                  int size, float *_Nonnull output, int capacity);
