// SPDX-License-Identifier: GPL-3.0-or-later
// The app's existing packet decoders. The Swift reader owns framing and all trims.
#include "CVespertineIAMF.h"
#include <libavcodec/avcodec.h>
#include <libavutil/mem.h>
#include <string.h>
#include <stdlib.h>

struct NIAMFPacketDecoder {
    AVCodecContext *ctx;
    AVPacket *packet;
    AVFrame *frame;
    int channels, rate, frames;
};

void niamf_destroy(NIAMFPacketDecoder *d) {
    if (!d) return;
    avcodec_free_context(&d->ctx);
    av_packet_free(&d->packet);
    av_frame_free(&d->frame);
    free(d);
}

NIAMFPacketDecoder *niamf_create(int codec, int channels, int rate, int frames, const uint8_t *config, int size) {
    if (channels < 1 || channels > 2 || rate < 8000 || rate > 192000 || frames < 1 || frames > 8192) return NULL;
    enum AVCodecID id;
    uint8_t opus[19] = {'O','p','u','s','H','e','a','d',1, (uint8_t)channels, 0,0, 0x80,0xbb,0,0, 0,0,0};
    switch (codec) {
        case NIAMF_OPUS: id = AV_CODEC_ID_OPUS; config = opus; size = sizeof(opus); break;
        case NIAMF_FLAC: if (!config || size != 34) return NULL; id = AV_CODEC_ID_FLAC; break;
        case NIAMF_AAC: if (!config || size != 2) return NULL; id = AV_CODEC_ID_AAC; break;
        default: return NULL;
    }
    const AVCodec *impl = avcodec_find_decoder(id);
    if (!impl) return NULL;
    NIAMFPacketDecoder *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->channels = channels;
    d->rate = rate;
    d->frames = frames;
    d->packet = av_packet_alloc();
    d->frame = av_frame_alloc();
    AVCodecContext *ctx = d->ctx = avcodec_alloc_context3(impl);
    if (!ctx || !d->packet || !d->frame) goto fail;
    ctx->extradata = av_mallocz(size + AV_INPUT_BUFFER_PADDING_SIZE);
    if (!ctx->extradata) goto fail;
    memcpy(ctx->extradata, config, size);
    ctx->extradata_size = size;
    // IAMF descriptors signal stereo even when a particular substream is mono.
    if (codec == NIAMF_AAC) ctx->extradata[1] = (config[1] & 0x87) | (channels << 3);
    if (codec == NIAMF_FLAC) ctx->extradata[12] = (config[12] & 0xf1) | ((channels - 1) << 1);
    ctx->sample_rate = rate;
    av_channel_layout_default(&ctx->ch_layout, channels);
    ctx->thread_count = 1;
    ctx->err_recognition = AV_EF_CRCCHECK | AV_EF_EXPLODE;
    if (avcodec_open2(ctx, impl, NULL) < 0) goto fail;
    return d;
fail:
    niamf_destroy(d);
    return NULL;
}

bool niamf_packet(NIAMFPacketDecoder *d, const uint8_t *packet, int size, float *output, int capacity) {
    if (size <= 0 || size > 131072 || capacity != d->frames * d->channels) return false;
    AVFrame *f = d->frame;
    av_frame_unref(f);
    av_packet_unref(d->packet);
    if (av_new_packet(d->packet, size) < 0) return false;
    memcpy(d->packet->data, packet, size);
    if (avcodec_send_packet(d->ctx, d->packet) < 0 || avcodec_receive_frame(d->ctx, f) < 0 ||
        f->nb_samples != d->frames || f->sample_rate != d->rate || f->ch_layout.nb_channels != d->channels ||
        f->decode_error_flags || (f->flags & AV_FRAME_FLAG_CORRUPT)) return false;
    const bool planar = av_sample_fmt_is_planar(f->format);
    const enum AVSampleFormat format = av_get_packed_sample_fmt(f->format);
    for (int c = 0; c < d->channels; ++c) {
        const uint8_t *p = f->extended_data[planar ? c : 0];
        if (!p) return false;
        for (int i = 0; i < d->frames; ++i) {
            int j = planar ? i : i * d->channels + c;
            float value;
            switch (format) {
                case AV_SAMPLE_FMT_FLT: value = ((const float *)p)[j]; break;
                case AV_SAMPLE_FMT_S16: value = ((const int16_t *)p)[j] / 32768.f; break;
                case AV_SAMPLE_FMT_S32: value = ((const int32_t *)p)[j] / 2147483648.f; break;
                default: return false;
            }
            output[c * d->frames + i] = value;
        }
    }
    return true;
}
