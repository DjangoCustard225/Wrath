// Saves the audio of a downloaded file as MP3, FLAC or WAV, with its title, artist and cover.
#include "WrathBridge.h"
#include "MediaOptions.h"
#ifdef __APPLE__
#include <AetherLibavcodec/avcodec.h>
#include <AetherLibavutil/audio_fifo.h>
#include <AetherLibavutil/channel_layout.h>
#include <AetherLibavutil/time.h>
#include <AetherLibswresample/swresample.h>
#else
#include <libavcodec/avcodec.h>
#include <libavutil/audio_fifo.h>
#include <libavutil/channel_layout.h>
#include <libavutil/time.h>
#include <libswresample/swresample.h>
#endif
#include <lame.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define SPONSORBLOCK_CREDIT "Uses SponsorBlock data from https://sponsor.ajay.app/ (CC BY-NC-SA 4.0)."
// A WAV file gives its size in 32 bits. This leaves room for the tags.
#define WAV_LIMIT (UINT32_MAX-64*1024*1024LL)
enum { FLAC_STREAMINFO=34, FLAC_HEADER=4+4+FLAC_STREAMINFO };

const char *wrath_lame_version(void) { return get_lame_short_version(); }

// MARK: Tags

typedef struct { uint8_t *data; size_t size, capacity; int failed; } Bytes;
static void add(Bytes *bytes, const void *data, size_t size) {
    if(bytes->failed) return;
    if(bytes->size+size>bytes->capacity) {
        size_t capacity=(bytes->size+size)*2;
        uint8_t *grown=realloc(bytes->data,capacity);
        if(!grown) { bytes->failed=1; return; }
        bytes->data=grown; bytes->capacity=capacity;
    }
    if(size) memcpy(bytes->data+bytes->size,data,size);
    bytes->size+=size;
}
static void add_big(Bytes *bytes, uint32_t value) { uint8_t raw[4]; AV_WB32(raw,value); add(bytes,raw,4); }
static void add_little(Bytes *bytes, uint32_t value) { uint8_t raw[4]; AV_WL32(raw,value); add(bytes,raw,4); }

typedef struct {
    const char *title, *artist, *comment; Bytes cover; int png;
    WrathChapter *chapters; int chapter_count;
} Tags;

static int read_cover(const char *path, Tags *tags) {
    if(!path || !path[0]) return 0;
    FILE *file=fopen(path,"rb");
    if(!file) return AVERROR(errno);
    uint8_t buffer[16384]; size_t size;
    // FLAC allows 16 MB for a picture.
    while((size=fread(buffer,1,sizeof(buffer),file))>0 && tags->cover.size<15*1024*1024) add(&tags->cover,buffer,size);
    int failed=ferror(file) || !feof(file) || tags->cover.failed;
    fclose(file);
    tags->png=tags->cover.size>8 && !memcmp(tags->cover.data,"\x89PNG",4);
    return failed || !tags->cover.size ? AVERROR_INVALIDDATA : 0;
}

// ID3v2.3 stores text as UTF-16, which every player reads.
static void add_utf16(Bytes *bytes, const char *text) {
    const uint8_t *next=(const uint8_t *)text;
    add(bytes,"\xff\xfe",2);
    while(*next) {
        uint32_t code=*next++;
        int more=code>=0xf0 ? 3 : code>=0xe0 ? 2 : code>=0xc0 ? 1 : 0;
        if(more) code&=0x3f>>more;
        while(more-- && (*next&0xc0)==0x80) code=code<<6|(*next++&0x3f);
        uint8_t raw[4];
        if(code>=0x10000) { AV_WL16(raw,0xd800+((code-0x10000)>>10)); AV_WL16(raw+2,0xdc00+((code-0x10000)&0x3ff)); add(bytes,raw,4); }
        else { AV_WL16(raw,code); add(bytes,raw,2); }
    }
}
static void add_id3_frame(Bytes *tag, const char *name, const Bytes *body) {
    add(tag,name,4); add_big(tag,(uint32_t)body->size); add(tag,"\0\0",2); add(tag,body->data,body->size);
    if(body->failed) tag->failed=1;
}
static void add_id3_text(Bytes *tag, const char *name, const char *text) {
    if(!text || !text[0]) return;
    Bytes body={0};
    add(&body,"\1",1);
    // A comment also has a language and a description.
    if(!strcmp(name,"COMM")) { add(&body,"eng",3); add_utf16(&body,""); add(&body,"\0\0",2); }
    add_utf16(&body,text);
    add_id3_frame(tag,name,&body);
    free(body.data);
}
static void add_id3_chapters(Bytes *tag, const Tags *tags) {
    if(!tags->chapter_count) return;
    // The list of them, which is ordered and not part of another. It counts them in one byte.
    Bytes list={0};
    add(&list,"toc\0\3",5); add(&list,&(uint8_t){tags->chapter_count},1);
    for(int i=0;i<tags->chapter_count;i++) {
        const WrathChapter *chapter=&tags->chapters[i];
        char name[16];
        snprintf(name,sizeof(name),"chp%d",i);
        add(&list,name,strlen(name)+1);
        Bytes body={0};
        add(&body,name,strlen(name)+1);
        add_big(&body,(uint32_t)llround(chapter->start*1000)); add_big(&body,(uint32_t)llround(chapter->end*1000));
        add_big(&body,UINT32_MAX); add_big(&body,UINT32_MAX); // Its place in bytes, which the times already give.
        add_id3_text(&body,"TIT2",chapter->title);
        add_id3_frame(tag,"CHAP",&body);
        free(body.data);
    }
    add_id3_frame(tag,"CTOC",&list);
    free(list.data);
}
static Bytes id3_tag(const Tags *tags) {
    Bytes tag={0};
    add(&tag,"ID3\3\0\0\0\0\0\0",10);
    add_id3_text(&tag,"TIT2",tags->title);
    add_id3_text(&tag,"TPE1",tags->artist);
    add_id3_text(&tag,"COMM",tags->comment);
    if(tags->cover.size) {
        Bytes body={0};
        const char *type=tags->png ? "image/png" : "image/jpeg";
        add(&body,"\0",1); add(&body,type,strlen(type)+1); add(&body,"\3\0",2); // The front cover, undescribed.
        add(&body,tags->cover.data,tags->cover.size);
        add_id3_frame(&tag,"APIC",&body);
        free(body.data);
    }
    add_id3_chapters(&tag,tags);
    // The size leaves out this header, and uses seven bits of each byte.
    if(!tag.failed) for(int i=0;i<4;i++) tag.data[6+i]=(tag.size-10)>>(7*(3-i))&0x7f;
    return tag;
}

static void add_flac_block(Bytes *bytes, int type, const Bytes *body) {
    add_big(bytes,(uint32_t)type<<24|(uint32_t)body->size);
    add(bytes,body->data,body->size);
    if(body->failed) bytes->failed=1;
}
static void add_vorbis_comment(Bytes *body, const char *name, const char *text) {
    add_little(body,(uint32_t)(strlen(name)+strlen(text))); add(body,name,strlen(name)); add(body,text,strlen(text));
}
// Everything before the audio. The real STREAMINFO isn't known until the end.
static Bytes flac_header(const Tags *tags) {
    Bytes header={0};
    uint8_t unknown[FLAC_STREAMINFO]={0};
    Bytes info={unknown,sizeof(unknown),sizeof(unknown),0}, comments={0};
    add(&header,"fLaC",4);
    add_flac_block(&header,0,&info);
    int title=tags->title && tags->title[0], artist=tags->artist && tags->artist[0], comment=tags->comment && tags->comment[0];
    add_little(&comments,5); add(&comments,"Wrath",5);
    add_little(&comments,title+artist+comment+2*tags->chapter_count);
    if(title) add_vorbis_comment(&comments,"TITLE=",tags->title);
    if(artist) add_vorbis_comment(&comments,"ARTIST=",tags->artist);
    if(comment) add_vorbis_comment(&comments,"COMMENT=",tags->comment);
    for(int i=0;i<tags->chapter_count;i++) {
        long long start=llround(tags->chapters[i].start*1000);
        char name[32], time[32];
        snprintf(name,sizeof(name),"CHAPTER%03d=",i+1);
        snprintf(time,sizeof(time),"%02lld:%02lld:%02lld.%03lld",start/3600000,start/60000%60,start/1000%60,start%1000);
        add_vorbis_comment(&comments,name,time);
        snprintf(name,sizeof(name),"CHAPTER%03dNAME=",i+1);
        add_vorbis_comment(&comments,name,tags->chapters[i].title);
    }
    size_t last=header.size;
    add_flac_block(&header,4,&comments);
    free(comments.data);
    if(tags->cover.size) {
        Bytes picture={0};
        const char *type=tags->png ? "image/png" : "image/jpeg";
        add_big(&picture,3); // The front cover.
        add_big(&picture,(uint32_t)strlen(type)); add(&picture,type,strlen(type));
        for(int i=0;i<5;i++) add_big(&picture,0); // No description. The picture itself knows its size and colors.
        add_big(&picture,(uint32_t)tags->cover.size); add(&picture,tags->cover.data,tags->cover.size);
        last=header.size;
        add_flac_block(&header,6,&picture);
        free(picture.data);
    }
    if(!header.failed) header.data[last]|=0x80;
    return header;
}

static void add_info(Bytes *list, const char *name, const char *text) {
    if(!text || !text[0]) return;
    size_t size=strlen(text)+1;
    add(list,name,4); add_little(list,(uint32_t)size); add(list,text,size); add(list,"\0",size&1);
}
static Bytes wav_header(const Tags *tags, int rate, int channels, int bits) {
    Bytes header={0}, list={0};
    uint8_t format[16];
    AV_WL16(format,1); AV_WL16(format+2,channels); AV_WL32(format+4,rate);
    AV_WL32(format+8,rate*channels*bits/8); AV_WL16(format+12,channels*bits/8); AV_WL16(format+14,bits);
    add(&header,"RIFF\0\0\0\0WAVEfmt ",16); add_little(&header,sizeof(format)); add(&header,format,sizeof(format));
    add(&list,"INFO",4); add_info(&list,"INAM",tags->title); add_info(&list,"IART",tags->artist); add_info(&list,"ICMT",tags->comment);
    if(list.size>4) { add(&header,"LIST",4); add_little(&header,(uint32_t)list.size); add(&header,list.data,list.size); }
    header.failed|=list.failed;
    free(list.data);
    add(&header,"data\0\0\0\0",8);
    return header;
}

// MARK: Writing

typedef struct {
    WrathAudioFormat format;
    const Tags *tags;
    FILE *file;
    size_t header; // Bytes before the audio.
    int64_t written; // Bytes of audio.
    int rate, channels, bits, encoded;
    double duration; // 0 when unknown.
    lame_global_flags *lame;
    AVCodecContext *flac;
    AVAudioFifo *samples;
    AVPacket *packet;
    uint8_t streaminfo[FLAC_STREAMINFO]; int has_streaminfo;
    uint8_t *buffer; size_t capacity;
} Output;

static int save(Output *output, const void *data, size_t size) {
    if(size && fwrite(data,1,size,output->file)!=size) return AVERROR(errno ? errno : EIO);
    output->written+=size;
    return 0;
}
static int save_header(Output *output, Bytes header) {
    int result=header.failed ? AVERROR(ENOMEM) : save(output,header.data,header.size);
    output->header=header.size; output->written=0;
    free(header.data);
    return result;
}
static int replace(Output *output, long position, const void *data, size_t size) {
    return fseek(output->file,position,SEEK_SET) || fwrite(data,1,size,output->file)!=size ? AVERROR(errno ? errno : EIO) : 0;
}
static int reserve(Output *output, size_t size) {
    if(size<=output->capacity) return 0;
    uint8_t *buffer=realloc(output->buffer,size);
    if(!buffer) return AVERROR(ENOMEM);
    output->buffer=buffer; output->capacity=size;
    return 0;
}
static enum AVSampleFormat sample_format(const Output *output) {
    if(output->format==WRATH_MP3) return AV_SAMPLE_FMT_FLTP;
    return output->bits>16 ? AV_SAMPLE_FMT_S32 : AV_SAMPLE_FMT_S16;
}
static int mp3_rate(int rate) {
    static const int rates[]={8000,11025,12000,16000,22050,24000,32000,44100,48000};
    for(size_t i=0;i<sizeof(rates)/sizeof(rates[0]);i++) if(rate==rates[i]) return rate;
    return rate%11025 ? 48000 : 44100;
}

// The first decoded audio decides the file's sample rate, channels and depth.
static int start(Output *output, const AVFrame *frame, const AVCodecContext *decoder, int bitrate) {
    output->rate=output->format==WRATH_MP3 ? mp3_rate(frame->sample_rate) : frame->sample_rate;
    output->channels=frame->ch_layout.nb_channels>1 ? 2 : 1;
    // Only lossless sources say that they have more than 16 bits.
    output->bits=decoder->bits_per_raw_sample>16 ? 24 : 16;
    if(output->duration*output->rate*output->channels*output->bits/8>WAV_LIMIT && output->format==WRATH_WAV) return AVERROR(EFBIG);
    if(output->format==WRATH_WAV) return save_header(output,wav_header(output->tags,output->rate,output->channels,output->bits));
    if(output->format==WRATH_MP3) {
        lame_global_flags *lame=output->lame=lame_init();
        if(!lame) return AVERROR(ENOMEM);
        lame_set_in_samplerate(lame,output->rate); lame_set_out_samplerate(lame,output->rate);
        lame_set_num_channels(lame,output->channels); lame_set_mode(lame,output->channels==1 ? MONO : JOINT_STEREO);
        lame_set_VBR(lame,vbr_off); lame_set_brate(lame,bitrate); lame_set_quality(lame,3);
        lame_set_write_id3tag_automatic(lame,0);
        if(lame_init_params(lame)<0) return AVERROR(EINVAL);
        return save_header(output,id3_tag(output->tags));
    }
    const AVCodec *codec=avcodec_find_encoder(AV_CODEC_ID_FLAC);
    if(!codec) return AVERROR_ENCODER_NOT_FOUND;
    AVCodecContext *flac=output->flac=avcodec_alloc_context3(codec);
    output->packet=av_packet_alloc();
    if(!flac || !output->packet) return AVERROR(ENOMEM);
    flac->sample_rate=output->rate; flac->sample_fmt=sample_format(output); flac->time_base=(AVRational){1,output->rate};
    flac->bits_per_raw_sample=output->bits;
    av_channel_layout_default(&flac->ch_layout,output->channels);
    int result=avcodec_open2(flac,codec,NULL);
    if(result<0) return result;
    output->samples=av_audio_fifo_alloc(flac->sample_fmt,output->channels,flac->frame_size*2);
    if(!output->samples) return AVERROR(ENOMEM);
    return save_header(output,flac_header(output->tags));
}

static int save_flac_packets(Output *output) {
    int result;
    while((result=avcodec_receive_packet(output->flac,output->packet))>=0) {
        result=save(output,output->packet->data,output->packet->size);
        // The last packet brings the length, checksum and largest blocks. The encoder's own copy is spoiled when it is
        // asked for one packet more.
        size_t size=0;
        const uint8_t *info=av_packet_get_side_data(output->packet,AV_PKT_DATA_NEW_EXTRADATA,&size);
        if(info && size==FLAC_STREAMINFO) { memcpy(output->streaminfo,info,size); output->has_streaminfo=1; }
        av_packet_unref(output->packet);
        if(result<0) return result;
    }
    return result==AVERROR(EAGAIN) || result==AVERROR_EOF ? 0 : result;
}
// FLAC takes whole blocks, except for the last one.
static int encode_flac(Output *output, int last) {
    AVCodecContext *flac=output->flac;
    while(av_audio_fifo_size(output->samples)>=(last ? 1 : flac->frame_size)) {
        AVFrame *frame=av_frame_alloc();
        if(!frame) return AVERROR(ENOMEM);
        frame->nb_samples=FFMIN(flac->frame_size,av_audio_fifo_size(output->samples));
        frame->format=flac->sample_fmt; frame->sample_rate=flac->sample_rate;
        int result=av_channel_layout_copy(&frame->ch_layout,&flac->ch_layout);
        if(result>=0) result=av_frame_get_buffer(frame,0);
        if(result>=0) result=av_audio_fifo_read(output->samples,(void **)frame->data,frame->nb_samples);
        if(result>=0) result=avcodec_send_frame(flac,frame);
        av_frame_free(&frame);
        if(result>=0) result=save_flac_packets(output);
        if(result<0) return result;
    }
    return 0;
}

static int encode(Output *output, uint8_t **data, int count) {
    if(count<=0) return 0;
    output->encoded=1;
    if(output->format==WRATH_FLAC) {
        int result=av_audio_fifo_write(output->samples,(void **)data,count);
        return result<0 ? result : encode_flac(output,0);
    }
    if(output->format==WRATH_MP3) {
        // The room LAME asks for.
        int result=reserve(output,count*5/4+7200);
        if(result<0) return result;
        const float *left=(const float *)data[0], *right=output->channels==2 ? (const float *)data[1] : left;
        result=lame_encode_buffer_ieee_float(output->lame,left,right,count,output->buffer,(int)output->capacity);
        return result<0 ? AVERROR_EXTERNAL : save(output,output->buffer,result);
    }
    size_t values=(size_t)count*output->channels, size=values*output->bits/8;
    if(output->written+(int64_t)size>WAV_LIMIT) return AVERROR(EFBIG);
    int result=reserve(output,size);
    if(result<0) return result;
    if(output->bits==16) for(size_t i=0;i<values;i++) AV_WL16(output->buffer+i*2,((const int16_t *)data[0])[i]);
    else for(size_t i=0;i<values;i++) AV_WL24(output->buffer+i*3,((const int32_t *)data[0])[i]>>8);
    return save(output,output->buffer,size);
}

static int finish(Output *output) {
    int result=0;
    if(output->format==WRATH_FLAC) {
        result=encode_flac(output,1);
        if(result>=0) result=avcodec_send_frame(output->flac,NULL);
        if(result>=0) result=save_flac_packets(output);
        if(result<0) return result;
        return output->has_streaminfo ? replace(output,FLAC_HEADER-FLAC_STREAMINFO,output->streaminfo,FLAC_STREAMINFO) : AVERROR_BUG;
    }
    if(output->format==WRATH_MP3) {
        if(!output->lame) return 0; // Copied.
        if((result=reserve(output,7200))<0) return result;
        result=lame_encode_flush(output->lame,output->buffer,(int)output->capacity);
        if(result<0) return AVERROR_EXTERNAL;
        if((result=save(output,output->buffer,result))<0) return result;
        // LAME left an empty frame at the start for the length and the silence to skip.
        size_t size=lame_get_lametag_frame(output->lame,output->buffer,output->capacity);
        return size && size<=output->capacity ? replace(output,(long)output->header,output->buffer,size) : 0;
    }
    int64_t audio=output->written;
    if((result=save(output,"\0",audio&1))<0) return result;
    // Most players show a WAV file's cover only from an ID3 tag.
    Bytes tag=id3_tag(output->tags);
    uint8_t size[4];
    AV_WL32(size,(uint32_t)tag.size);
    result=tag.failed ? AVERROR(ENOMEM) : save(output,"id3 ",4);
    if(result>=0) result=save(output,size,4);
    if(result>=0) result=save(output,tag.data,tag.size);
    if(result>=0) result=save(output,"\0",tag.size&1);
    free(tag.data);
    if(result<0) return result;
    AV_WL32(size,(uint32_t)(output->header+output->written-8));
    if((result=replace(output,4,size,4))<0) return result;
    AV_WL32(size,(uint32_t)audio);
    return replace(output,(long)output->header-4,size,4);
}

// MARK: Reading

typedef struct {
    AVFormatContext *format; AVStream *stream; AVCodecContext *decoder; AVPacket *packet; AVFrame *frame;
    SwrContext *converter; AVChannelLayout layout; int rate, sample_format;
    uint8_t **data; int capacity;
    WrathCut *cuts; int cut_count;
} Input;

static int interrupted(void *token) { return wrath_is_cancelled(token); }

static int open_input(Input *input, const char *path, WrathToken *token) {
    input->format=avformat_alloc_context(); input->packet=av_packet_alloc(); input->frame=av_frame_alloc();
    if(!input->format || !input->packet || !input->frame) return AVERROR(ENOMEM);
    input->format->interrupt_callback=(AVIOInterruptCB){interrupted,token};
    int result=avformat_open_input(&input->format,path,NULL,NULL);
    if(result>=0) result=avformat_find_stream_info(input->format,NULL);
    if(result>=0) result=av_find_best_stream(input->format,AVMEDIA_TYPE_AUDIO,-1,-1,NULL,0);
    if(result<0) return result;
    for(unsigned i=0;i<input->format->nb_streams;i++) if((int)i!=result) input->format->streams[i]->discard=AVDISCARD_ALL;
    input->stream=input->format->streams[result];
    return 0;
}
static int open_decoder(Input *input) {
    const AVCodec *codec=avcodec_find_decoder(input->stream->codecpar->codec_id);
    if(!codec) return AVERROR_DECODER_NOT_FOUND;
    if(!(input->decoder=avcodec_alloc_context3(codec))) return AVERROR(ENOMEM);
    int result=avcodec_parameters_to_context(input->decoder,input->stream->codecpar);
    input->decoder->pkt_timebase=input->stream->time_base;
    return result<0 ? result : avcodec_open2(input->decoder,codec,NULL);
}
static double seconds_into(const Input *input, int64_t time) {
    if(time==AV_NOPTS_VALUE) return -1;
    double start=input->format->start_time==AV_NOPTS_VALUE ? 0 : input->format->start_time/(double)AV_TIME_BASE;
    return time*av_q2d(input->stream->time_base)-start;
}
static int is_cut(const Input *input, double seconds) {
    int skip=0;
    if(input->cut_count && seconds>=0) wrath_removed_before(input->cuts,input->cut_count,seconds,&skip);
    return skip;
}

// Turns decoded audio, or what the converter still holds when `frame` is NULL, into the output's samples.
static int convert(Input *input, Output *output, const AVFrame *frame) {
    if(!input->converter) return 0;
    int count=swr_get_out_samples(input->converter,frame ? frame->nb_samples : 0);
    if(count<=0) return count;
    if(count>input->capacity) {
        if(input->data) av_freep(&input->data[0]);
        av_freep(&input->data);
        input->capacity=0;
        int result=av_samples_alloc_array_and_samples(&input->data,NULL,output->channels,count,sample_format(output),0);
        if(result<0) return result;
        input->capacity=count;
    }
    count=swr_convert(input->converter,input->data,count,
                      frame ? (const uint8_t **)frame->extended_data : NULL,frame ? frame->nb_samples : 0);
    return count<0 ? count : encode(output,input->data,count);
}
// A stream may change its sample rate or channels partway. The file doesn't.
static int prepare_converter(Input *input, Output *output, const AVFrame *frame) {
    if(input->converter && input->rate==frame->sample_rate && input->sample_format==frame->format &&
       !av_channel_layout_compare(&input->layout,&frame->ch_layout)) return 0;
    int result=convert(input,output,NULL);
    if(result<0) return result;
    AVChannelLayout wanted, given={0};
    av_channel_layout_default(&wanted,output->channels);
    if(frame->ch_layout.order==AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(&given,frame->ch_layout.nb_channels);
    else if((result=av_channel_layout_copy(&given,&frame->ch_layout))<0) return result;
    result=swr_alloc_set_opts2(&input->converter,&wanted,sample_format(output),output->rate,
                               &given,frame->format,frame->sample_rate,0,NULL);
    av_channel_layout_uninit(&given);
    if(result>=0) result=swr_init(input->converter);
    if(result>=0) result=av_channel_layout_copy(&input->layout,&frame->ch_layout);
    input->rate=frame->sample_rate; input->sample_format=frame->format;
    return result;
}
// `packet` is NULL at the end of the file.
static int decode(Input *input, Output *output, const AVPacket *packet, int bitrate) {
    int result=avcodec_send_packet(input->decoder,packet);
    // One damaged piece mustn't cost the rest.
    if(result==AVERROR_INVALIDDATA) return 0;
    if(result<0) return result;
    while((result=avcodec_receive_frame(input->decoder,input->frame))>=0) {
        AVFrame *frame=input->frame;
        if(!is_cut(input,seconds_into(input,frame->best_effort_timestamp))) {
            if(!output->rate) result=start(output,frame,input->decoder,bitrate);
            if(result>=0) result=prepare_converter(input,output,frame);
            if(result>=0) result=convert(input,output,frame);
        }
        av_frame_unref(frame);
        if(result<0) return result;
    }
    return result==AVERROR(EAGAIN) || result==AVERROR_EOF || result==AVERROR_INVALIDDATA ? 0 : result;
}

int wrath_convert_audio(const char *path, const char *destination, WrathAudioFormat format, int bitrate,
                        const char *title, const char *artist, const WrathChapter *chapters, int chapter_count,
                        const char *cover_path,
                        const WrathSegment *segments, int segment_count, WrathToken *token, void *context,
                        char *error, int error_size, WrathStatus status) {
    Input input={0};
    Tags tags={.title=title,.artist=artist};
    Output output={.format=format,.tags=&tags};
    av_log_set_level(AV_LOG_ERROR);
    if(status) status(0,-1,context);
    int result=open_input(&input,path,token);
    if(result<0) goto done;
    // An MP3 is already what was asked for; encoding it again would only lose quality.
    int copies=format==WRATH_MP3 && input.stream->codecpar->codec_id==AV_CODEC_ID_MP3;
    if(!copies && (result=open_decoder(&input))<0) goto done;
    double duration=input.format->duration>0 ? input.format->duration/(double)AV_TIME_BASE : 0;
    output.duration=duration;
    result=wrath_prepare_segments(NULL,-1,duration,segments,segment_count,token,&input.cuts,&input.cut_count);
    if(result<0) goto done;
    if(input.cut_count) tags.comment=SPONSORBLOCK_CREDIT;
    result=wrath_place_chapters(chapters,FFMIN(chapter_count,255),input.cuts,input.cut_count,duration,
                                &tags.chapters,&tags.chapter_count);
    if(result<0) goto done;
    if((result=read_cover(cover_path,&tags))<0) goto done;
    errno=0;
    if(!(output.file=fopen(destination,"wb"))) { result=AVERROR(errno); goto done; }
    if(copies && (result=save_header(&output,id3_tag(&tags)))<0) goto done;
    int64_t last_report=0;
    while((result=av_read_frame(input.format,input.packet))>=0) {
        if(wrath_wait_if_paused(token)) { result=AVERROR_EXIT; goto done; }
        double seconds=seconds_into(&input,input.packet->pts);
        if(input.packet->stream_index!=input.stream->index) result=0;
        else if(!copies) result=decode(&input,&output,input.packet,bitrate);
        else if(!is_cut(&input,seconds)) { result=save(&output,input.packet->data,input.packet->size); output.encoded=1; }
        av_packet_unref(input.packet);
        if(result<0) goto done;
        if(status && duration>0 && seconds>=0 && av_gettime_relative()-last_report>250000) {
            status(7,seconds/duration,context);
            last_report=av_gettime_relative();
        }
    }
    if(result!=AVERROR_EOF) goto done;
    result=0;
    if(!copies) {
        result=decode(&input,&output,NULL,bitrate);
        if(result>=0) result=convert(&input,&output,NULL);
        if(result<0) goto done;
    }
    if(!output.encoded) { result=AVERROR_INVALIDDATA; goto done; }
    if(status) status(5,-1,context);
    result=finish(&output);
    if(result>=0 && fflush(output.file)) result=AVERROR(errno);
done:
    if(output.file && fclose(output.file) && result>=0) result=AVERROR(errno);
    if(result<0 && output.file) unlink(destination);
    if(result<0 && error && error_size) {
        char reason[128]; av_strerror(result,reason,sizeof(reason));
        if(result==AVERROR(EFBIG)) snprintf(error,error_size,"This is too long for a WAV file. Choose FLAC instead.");
        else snprintf(error,error_size,"Audio conversion: %s",reason);
    }
    if(output.lame) lame_close(output.lame);
    avcodec_free_context(&output.flac); av_audio_fifo_free(output.samples); av_packet_free(&output.packet); free(output.buffer);
    if(input.data) av_freep(&input.data[0]);
    av_freep(&input.data);
    swr_free(&input.converter); av_channel_layout_uninit(&input.layout);
    avcodec_free_context(&input.decoder); av_frame_free(&input.frame); av_packet_free(&input.packet);
    avformat_close_input(&input.format); av_free(input.cuts); av_free(tags.chapters); free(tags.cover.data);
    return result;
}
