#include "shim.h"
#include <zlib.h>
#include <stdlib.h>

#define GOFTAR_IO_BUF (1 << 16)

int goftar_gunzip_file(const char *src_path, const char *dst_path) {
    if (!src_path || !dst_path) return -1;
    gzFile in = gzopen(src_path, "rb");
    if (!in) return -2;
    FILE *out = fopen(dst_path, "wb");
    if (!out) { gzclose(in); return -3; }
    unsigned char *buf = (unsigned char *)malloc(GOFTAR_IO_BUF);
    if (!buf) { fclose(out); gzclose(in); return -4; }
    int rc = 0;
    for (;;) {
        int n = gzread(in, buf, GOFTAR_IO_BUF);
        if (n < 0) { rc = -5; break; }
        if (n == 0) break;
        if (fwrite(buf, 1, (size_t)n, out) != (size_t)n) { rc = -6; break; }
    }
    int zerr = 0;
    const char *msg = gzerror(in, &zerr);
    if (rc == 0 && zerr != Z_OK && zerr != Z_STREAM_END) { rc = -7; (void)msg; }
    free(buf);
    if (fclose(out) != 0 && rc == 0) rc = -8;
    gzclose(in);
    return rc;
}

int goftar_gzip_file(const char *src_path, const char *dst_path) {
    if (!src_path || !dst_path) return -1;
    FILE *in = fopen(src_path, "rb");
    if (!in) return -2;
    gzFile out = gzopen(dst_path, "wb6");
    if (!out) { fclose(in); return -3; }
    unsigned char *buf = (unsigned char *)malloc(GOFTAR_IO_BUF);
    if (!buf) { gzclose(out); fclose(in); return -4; }
    int rc = 0;
    for (;;) {
        size_t n = fread(buf, 1, GOFTAR_IO_BUF, in);
        if (n == 0) break;
        if (gzwrite(out, buf, (unsigned)n) != (int)n) { rc = -5; break; }
    }
    free(buf);
    if (fclose(in) != 0 && rc == 0) rc = -6;
    if (gzclose(out) != Z_OK && rc == 0) rc = -7;
    return rc;
}

int goftar_tzf_version(const char *path) {
    if (!path) return -1;
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    unsigned char b[4] = {0, 0, 0, 0};
    size_t n = fread(b, 1, 4, f);
    fclose(f);
    if (n < 4) return -1;
    if (b[0] != 'T' || b[1] != 'Z' || b[2] != 'F') return -1;
    int d = (int)b[3] - '0';
    return (d >= 1 && d <= 9) ? d : -1;
}
