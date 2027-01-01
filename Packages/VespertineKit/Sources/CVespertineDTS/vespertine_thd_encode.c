//
// Vespertine: Dolby TrueHD encoding through FFmpeg's encoder (libavcodec/mlpenc.c, LGPL-2.1-or-later), one access unit
// in and at most one out per call, so the caller keeps the stream's timing exact.
// SPDX-License-Identifier: GPL-3.0-or-later
//
#include "CVespertineTHDEncoder.h"
#include <libavcodec/avcodec.h>
#include <libavutil/channel_layout.h>
#include <libavutil/frame.h>
#include <libavutil/opt.h>
#include <string.h>

struct NTHDEncoder {
    AVCodecContext *ctx;
    AVFrame *frame;
    AVPacket *packet;
    int channels, unit;
    bool flushing;
};

void nthd_encoder_destroy(NTHDEncoder *e) {
    if (!e) return;
    avcodec_free_context(&e->ctx);
    av_frame_free(&e->frame);
    av_packet_free(&e->packet);
    av_free(e);
}

NTHDEncoder *nthd_encoder_create(int rate, int channels, int syncInterval) {
    switch (rate) {
    case 44100: case 48000: case 88200: case 96000: case 176400: case 192000: break;
    default: return NULL;
    }
    if ((channels != 2 && channels != 6) || syncInterval < 8 || syncInterval > 128) return NULL;
    const AVCodec *codec = avcodec_find_encoder(AV_CODEC_ID_TRUEHD);
    if (!codec) return NULL;
    NTHDEncoder *e = av_mallocz(sizeof *e);
    if (!e) return NULL;
    e->channels = channels;
    e->ctx = avcodec_alloc_context3(codec);
    e->frame = av_frame_alloc();
    e->packet = av_packet_alloc();
    if (!e->ctx || !e->frame || !e->packet) { nthd_encoder_destroy(e); return NULL; }
    e->ctx->sample_rate = rate;
    e->ctx->sample_fmt = AV_SAMPLE_FMT_S32P;
    // FFmpeg's 5.1 is L R C LFE and the side pair; TrueHD's 5.1 names them Ls and Rs.
    const AVChannelLayout layout = channels == 6 ? (AVChannelLayout)AV_CHANNEL_LAYOUT_5POINT1 : (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
    if (av_channel_layout_copy(&e->ctx->ch_layout, &layout) < 0) { nthd_encoder_destroy(e); return NULL; }
    e->ctx->time_base = (AVRational){1, rate};
    // FFmpeg marks the encoder experimental; its output is checked bit for bit against the input by Vespertine's tests.
    e->ctx->strict_std_compliance = FF_COMPLIANCE_EXPERIMENTAL;
    av_opt_set_int(e->ctx->priv_data, "max_interval", syncInterval, 0);
    if (avcodec_open2(e->ctx, codec, NULL) < 0) { nthd_encoder_destroy(e); return NULL; }
    e->unit = e->ctx->frame_size;
    e->frame->format = AV_SAMPLE_FMT_S32P;
    e->frame->nb_samples = e->unit;
    e->frame->sample_rate = rate;
    if (av_channel_layout_copy(&e->frame->ch_layout, &layout) < 0 || av_frame_get_buffer(e->frame, 0) < 0) {
        nthd_encoder_destroy(e);
        return NULL;
    }
    return e;
}

int nthd_encoder_unit_samples(const NTHDEncoder *e) { return e->unit; }

static int take_packet(NTHDEncoder *e, uint8_t *out, int capacity) {
    const int got = avcodec_receive_packet(e->ctx, e->packet);
    if (got == AVERROR(EAGAIN) || got == AVERROR_EOF) return 0;
    if (got < 0) return -1;
    const int size = e->packet->size;
    if (size > capacity) { av_packet_unref(e->packet); return -1; }
    memcpy(out, e->packet->data, (size_t)size);
    av_packet_unref(e->packet);
    return size;
}

int nthd_encoder_encode(NTHDEncoder *e, const int32_t *samples, uint8_t *out, int capacity) {
    if (!samples) {
        if (!e->flushing) {
            e->flushing = true;
            if (avcodec_send_frame(e->ctx, NULL) < 0) return -1;
        }
        return take_packet(e, out, capacity);
    }
    if (e->flushing || av_frame_make_writable(e->frame) < 0) return -1;
    // The encoder reads 24-bit samples in the top bits of each 32-bit word.
    for (int c = 0; c < e->channels; c++) {
        int32_t *plane = (int32_t *)e->frame->extended_data[c];
        for (int i = 0; i < e->unit; i++) plane[i] = (int32_t)((uint32_t)samples[(size_t)i * e->channels + c] << 8);
    }
    e->frame->pts = AV_NOPTS_VALUE;
    if (avcodec_send_frame(e->ctx, e->frame) < 0) return -1;
    return take_packet(e, out, capacity);
}
