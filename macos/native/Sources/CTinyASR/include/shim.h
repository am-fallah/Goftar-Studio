#ifndef GOFTAR_SHIM_H
#define GOFTAR_SHIM_H
#include "tinyasr.h"
#include "tinylid.h"
#include <stdio.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif
/* Streaming gzip inflate (zlib) used by the model store and resource installer. Returns 0 on success. */
int goftar_gunzip_file(const char *src_path, const char *dst_path);
/* Streaming gzip deflate, used only by diagnostics and tests. Returns 0 on success. */
int goftar_gzip_file(const char *src_path, const char *dst_path);
/* Read the TZF container version digit from the first bytes of a file: 1...9, or -1 when not a TZF file. */
int goftar_tzf_version(const char *path);
#ifdef __cplusplus
}
#endif
#endif
