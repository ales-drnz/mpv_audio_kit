// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

// Prints the options of the filters named as arguments, as the compiled
// libavfilter has them, one JSON object per filter: what av_opt_next() walks
// when mpv sets an option, after every macro, enum and default is resolved.
// ffmpeg_options.sh builds it in the FFmpeg tree and writes the result to
// ffmpeg_options.json, the source of the typed effects.

#include <inttypes.h>
#include <stdio.h>

#include "libavfilter/avfilter.h"
#include "libavfilter/filters.h"
#include "libavutil/opt.h"

static void text(const char *s)
{
    if (!s) {
        printf("null");
        return;
    }
    putchar('"');
    for (; *s; s++) {
        unsigned char c = *s;
        if (c == '"' || c == '\\')
            printf("\\%c", c);
        else if (c < 32)
            printf("\\u%04x", c);
        else
            putchar(c);
    }
    putchar('"');
}

static const char *type_name(enum AVOptionType type)
{
    switch (type & ~AV_OPT_TYPE_FLAG_ARRAY) {
#define T(x) case AV_OPT_TYPE_##x: return #x;
    T(FLAGS) T(INT) T(INT64) T(DOUBLE) T(FLOAT) T(STRING) T(RATIONAL)
    T(BINARY) T(DICT) T(UINT64) T(CONST) T(IMAGE_SIZE) T(PIXEL_FMT)
    T(SAMPLE_FMT) T(VIDEO_RATE) T(DURATION) T(COLOR) T(BOOL) T(CHLAYOUT)
    T(UINT)
    default: return NULL;
    }
}

static void option(const AVOption *o)
{
    int type = o->type & ~AV_OPT_TYPE_FLAG_ARRAY;

    printf("{\"name\":");
    text(o->name);
    printf(",\"field\":%d,\"type\":", o->offset);
    text(type_name(o->type));
    // As text: 17 digits hold any double, and Python writes the shortest.
    printf(",\"min\":\"%.17g\",\"max\":\"%.17g\",\"unit\":", o->min, o->max);
    text(o->unit);
    printf(",\"help\":");
    text(o->help);
    printf(",\"runtime\":%d,\"deprecated\":%d,\"readonly\":%d,\"export\":%d,\"default\":",
           !!(o->flags & AV_OPT_FLAG_RUNTIME_PARAM), !!(o->flags & AV_OPT_FLAG_DEPRECATED),
           !!(o->flags & AV_OPT_FLAG_READONLY), !!(o->flags & AV_OPT_FLAG_EXPORT));
    if (o->type & AV_OPT_TYPE_FLAG_ARRAY) {
        const AVOptionArrayDef *def = o->default_val.arr;
        char sep[2] = {def && def->sep ? def->sep : ',', 0};
        text(def ? def->def : NULL);
        printf(",\"sep\":");
        text(sep);
    } else {
        switch (type) {
        case AV_OPT_TYPE_DOUBLE:
        case AV_OPT_TYPE_FLOAT:
        case AV_OPT_TYPE_RATIONAL:
            printf("\"%.17g\"", o->default_val.dbl);
            break;
        case AV_OPT_TYPE_STRING:
        case AV_OPT_TYPE_BINARY:
        case AV_OPT_TYPE_DICT:
        case AV_OPT_TYPE_IMAGE_SIZE:
        case AV_OPT_TYPE_VIDEO_RATE:
        case AV_OPT_TYPE_COLOR:
        case AV_OPT_TYPE_CHLAYOUT:
            text(o->default_val.str);
            break;
        default:
            printf("%"PRId64, o->default_val.i64);
        }
    }
    printf("}");
}

int main(int argc, char **argv)
{
    printf("{");
    for (int i = 1; i < argc; i++) {
        const AVFilter *f = avfilter_get_by_name(argv[i]);
        if (!f) {
            fprintf(stderr, "no filter %s in this build\n", argv[i]);
            return 1;
        }
        printf("%s\n", i > 1 ? "," : "");
        text(f->name);
        printf(":{\"commands\":%d,\"options\":[", !!fffilter(f)->process_command);
        const AVOption *o = NULL;
        for (int n = 0; f->priv_class && (o = av_opt_next(&f->priv_class, o)); n++) {
            printf("%s\n", n ? "," : "");
            option(o);
        }
        printf("]}");
    }
    printf("\n}\n");
    return 0;
}
