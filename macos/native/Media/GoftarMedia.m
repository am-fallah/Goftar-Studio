// SPDX-License-Identifier: LGPL-2.1-or-later
// Copyright 2026 AmirMohammad Fallah
// Goftar Studio's local audio reader. The Swift parent owns both file descriptors.
// No URLs, file paths, shell commands, network or secondary inputs are accepted.
// Build with scripts/phase4/build-media.sh. See native/Resources/legal/FFmpeg.txt.
#import <Foundation/Foundation.h>
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/channel_layout.h>
#include <libswresample/swresample.h>
#include <sys/stat.h>
#include <unistd.h>

enum { NoTrack = 2, Unsupported = 3, Corrupt = 4, WriteFailed = 5, BadRequest = 6 };
enum { Rate = 16000, InputBytes = 65536, OutputSamples = 16384 };

static int readInput(void *opaque, uint8_t *buffer, int count) {
    ssize_t n;
    do { n = read(STDIN_FILENO, buffer, count); } while (n < 0 && errno == EINTR);
    return n > 0 ? (int)n : n == 0 ? AVERROR_EOF : AVERROR(errno);
}

static int64_t seekInput(void *opaque, int64_t offset, int whence) {
    whence &= ~AVSEEK_FORCE;
    if (whence == AVSEEK_SIZE) return *(const int64_t *)opaque;
    off_t pos = lseek(STDIN_FILENO, offset, whence);
    return pos < 0 ? AVERROR(errno) : pos;
}

static int rejectExternalInput(AVFormatContext *s, AVIOContext **pb,
                               const char *url, int flags, AVDictionary **options) {
    return AVERROR(EPERM);
}

static NSString *tag(AVStream *s, const char *key) {
    const AVDictionaryEntry *e = av_dict_get(s->metadata, key, NULL, 0);
    if (!e || !e->value || strnlen(e->value, 1025) > 1024) return nil;
    return [NSString stringWithUTF8String:e->value];
}

static int describe(AVFormatContext *input) {
    NSMutableArray *tracks = [NSMutableArray array];
    BOOL video = NO;
    for (unsigned i = 0; i < input->nb_streams; i++) {
        AVStream *s = input->streams[i];
        const AVCodecParameters *p = s->codecpar;
        if (p->codec_type == AVMEDIA_TYPE_VIDEO && !(s->disposition & AV_DISPOSITION_ATTACHED_PIC))
            video = YES;
        if (p->codec_type != AVMEDIA_TYPE_AUDIO) continue;
        NSMutableDictionary *item = [@{
            @"id": @(s->index), @"audioIndex": @(tracks.count + 1),
            @"codec": [@(avcodec_get_name(p->codec_id)) uppercaseString],
            @"channels": @(p->ch_layout.nb_channels),
            @"defaultValue": @((BOOL)((s->disposition & AV_DISPOSITION_DEFAULT) != 0)),
            @"decodable": @((BOOL)(avcodec_find_decoder(p->codec_id) != NULL))
        } mutableCopy];
        item[@"language"] = tag(s, "language");
        item[@"title"] = tag(s, "title");
        [tracks addObject:item];
    }
    NSDictionary *response = @{@"streams": tracks, @"video": @(video),
                               @"format": @(input->iformat->name),
                               @"duration": @(input->duration > 0 ? (double)input->duration / AV_TIME_BASE : 0)};
    NSData *data = [NSJSONSerialization dataWithJSONObject:response options:0 error:nil];
    return data.length && fwrite(data.bytes, 1, data.length, stdout) == data.length && !fflush(stdout)
        ? 0 : WriteFailed;
}

typedef struct {
    SwrContext *swr;
    int sampleRate;
    int sampleFormat;
    AVChannelLayout layout;
    AVRational timeBase;
    int64_t origin;
    int64_t written;
    float samples[OutputSamples];
} Converter;

static int convert(Converter *c, const uint8_t *const *data, int count) {
    uint8_t *out = (uint8_t *)c->samples;
    int n = swr_convert(c->swr, &out, OutputSamples, data, count);
    if (n < 0) return -Corrupt;
    if (n && fwrite(c->samples, sizeof(float), n, stdout) != (size_t)n) return -WriteFailed;
    c->written += n;
    return n;
}

static int flush(Converter *c) {
    if (!c->swr) return 0;
    int n;
    do { n = convert(c, NULL, 0); } while (n > 0);
    return -n;
}

static int writeFrame(Converter *c, AVFrame *frame) {
    if (frame->sample_rate < 1000 || frame->sample_rate > 768000 ||
        frame->ch_layout.nb_channels < 1 || frame->ch_layout.nb_channels > 64 ||
        frame->nb_samples <= 0 || (frame->flags & AV_FRAME_FLAG_CORRUPT)) return Corrupt;
    if (!c->swr || frame->sample_rate != c->sampleRate || frame->format != c->sampleFormat ||
        av_channel_layout_compare(&frame->ch_layout, &c->layout)) {
        int error = flush(c);
        if (error) return error;
        swr_free(&c->swr);
        av_channel_layout_uninit(&c->layout);
        c->sampleRate = frame->sample_rate;
        c->sampleFormat = frame->format;
        const AVChannelLayout mono = AV_CHANNEL_LAYOUT_MONO;
        if (av_channel_layout_copy(&c->layout, &frame->ch_layout) < 0 ||
            swr_alloc_set_opts2(&c->swr, &mono, AV_SAMPLE_FMT_FLT, Rate, &c->layout,
                                c->sampleFormat, c->sampleRate, 0, NULL) < 0 ||
            swr_init(c->swr) < 0) return Unsupported;
    }
    // Preserve a delayed soundtrack and real gaps. Ignore timestamp rounding and
    // encoder jitter. Never let a discontinuous TS clock allocate hours of padding.
    if (frame->best_effort_timestamp != AV_NOPTS_VALUE) {
        const AVRational samples = {1, Rate};
        int64_t pts = av_rescale_q(frame->best_effort_timestamp, c->timeBase, samples);
        if (c->origin == AV_NOPTS_VALUE) c->origin = pts;
        int64_t expected = c->written + swr_get_delay(c->swr, Rate);
        double delta = (double)pts - c->origin - expected;
        if (delta > (c->written ? Rate / 25 : 1) && delta <= Rate * 600) {
            static const float zeros[OutputSamples] = {0};
            int gap = (int)delta;
            while (gap > 0) {
                int n = FFMIN(gap, OutputSamples);
                if (fwrite(zeros, sizeof(float), n, stdout) != (size_t)n) return WriteFailed;
                gap -= n;
                c->written += n;
            }
        } else if (fabs(delta) > Rate * 600) {
            c->origin = av_sat_sub64(pts, expected);
        }
    }
    int result = convert(c, (const uint8_t *const *)frame->extended_data, frame->nb_samples);
    return result < 0 ? -result : 0;
}

static int sendPacket(AVCodecContext *decoder, Converter *converter, AVFrame *frame,
                      const AVPacket *packet) {
    if (avcodec_send_packet(decoder, packet) < 0) return Corrupt;
    for (;;) {
        int status = avcodec_receive_frame(decoder, frame);
        if (status == AVERROR_EOF || status == AVERROR(EAGAIN)) return 0;
        if (status < 0) return Corrupt;
        int error = writeFrame(converter, frame);
        av_frame_unref(frame);
        if (error) return error;
    }
}

static int decode(AVFormatContext *input, int index) {
    if (index < 0 || (unsigned)index >= input->nb_streams) return NoTrack;
    AVStream *s = input->streams[index];
    if (s->codecpar->codec_type != AVMEDIA_TYPE_AUDIO) return NoTrack;
    const AVCodec *codec = avcodec_find_decoder(s->codecpar->codec_id);
    if (!codec) return Unsupported;
    AVCodecContext *decoder = avcodec_alloc_context3(codec);
    AVPacket *packet = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    Converter c = {.timeBase = s->time_base, .origin = AV_NOPTS_VALUE};
    if (input->start_time != AV_NOPTS_VALUE)
        c.origin = av_rescale_q(input->start_time, AV_TIME_BASE_Q, (AVRational){1, Rate});
    int result = Corrupt;
    if (!decoder || !packet || !frame ||
        avcodec_parameters_to_context(decoder, s->codecpar) < 0) goto cleanup;
    decoder->pkt_timebase = s->time_base;
    decoder->err_recognition = AV_EF_EXPLODE;
    decoder->thread_count = 1;
    if (avcodec_open2(decoder, codec, NULL) < 0) goto cleanup;
    int status;
    while ((status = av_read_frame(input, packet)) >= 0) {
        // Without a video decoder, stream discovery can report the first
        // audio timestamp as the entire Matroska presentation's origin.
        // Earlier video packets still carry the real presentation clock.
        AVStream *current = input->streams[packet->stream_index];
        if (!c.written && packet->pts != AV_NOPTS_VALUE &&
            current->codecpar->codec_type == AVMEDIA_TYPE_VIDEO &&
            !(current->disposition & AV_DISPOSITION_ATTACHED_PIC)) {
            int64_t pts = av_rescale_q(packet->pts, current->time_base, (AVRational){1, Rate});
            if (c.origin == AV_NOPTS_VALUE || pts < c.origin) c.origin = pts;
        }
        if (packet->stream_index == index) {
            result = (packet->flags & AV_PKT_FLAG_CORRUPT) ? Corrupt : sendPacket(decoder, &c, frame, packet);
            if (result) goto cleanup;
        }
        av_packet_unref(packet);
    }
    if (status != AVERROR_EOF || input->pb->error < 0) { result = Corrupt; goto cleanup; }
    result = sendPacket(decoder, &c, frame, NULL);
    if (!result) result = flush(&c);
    if (!result && !c.written) result = NoTrack;
    if (fflush(stdout)) result = WriteFailed;
cleanup:
    av_channel_layout_uninit(&c.layout);
    swr_free(&c.swr);
    av_frame_free(&frame);
    av_packet_free(&packet);
    avcodec_free_context(&decoder);
    return result;
}

static int run(int argc, const char **argv) {
    BOOL probing = argc == 2 && !strcmp(argv[1], "probe");
    int index = -1;
    if (!probing) {
        if (argc != 3 || strcmp(argv[1], "decode")) return BadRequest;
        char *end = NULL;
        long value = strtol(argv[2], &end, 10);
        if (end == argv[2] || *end || value < 0 || value >= 256) return BadRequest;
        index = (int)value;
    }
    struct stat st;
    if (fstat(STDIN_FILENO, &st) || !S_ISREG(st.st_mode) || st.st_size <= 0) return BadRequest;
    int64_t size = st.st_size;
    av_log_set_level(AV_LOG_QUIET);
    av_max_alloc(64 * 1024 * 1024);
    uint8_t *buffer = av_malloc(InputBytes);
    if (!buffer) return Corrupt;
    AVIOContext *io = avio_alloc_context(buffer, InputBytes, 0, &size, readInput, NULL, seekInput);
    if (!io) { av_free(buffer); return Corrupt; }
    int result = Corrupt;
    AVFormatContext *input = avformat_alloc_context();
    if (input) {
        input->flags |= AVFMT_FLAG_CUSTOM_IO;
        input->pb = io;
        input->io_open = rejectExternalInput;
        input->max_streams = 256;
        input->probesize = 8 * 1024 * 1024;
        input->max_analyze_duration = 5 * AV_TIME_BASE;
        if (avformat_open_input(&input, NULL, NULL, NULL) >= 0 &&
            avformat_find_stream_info(input, NULL) >= 0)
            result = probing ? describe(input) : decode(input, index);
    }
    avformat_close_input(&input);
    av_freep(&io->buffer);
    avio_context_free(&io);
    return result;
}

int main(int argc, const char **argv) {
    @autoreleasepool { return run(argc, argv); }
}
