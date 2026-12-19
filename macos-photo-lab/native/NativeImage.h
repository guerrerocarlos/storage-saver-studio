#ifndef PHOTO_LAB_NATIVE_IMAGE_H
#define PHOTO_LAB_NATIVE_IMAGE_H
#include <stddef.h>
#include <CoreFoundation/CFDictionary.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct PLImage PLImage;
typedef struct { void *data; size_t size; } PLBytes;
const char *pl_error(void);
int pl_metal_available(void);
unsigned long long pl_metal_dispatch_count(void);
void pl_set_cpu_only(int enabled);
void pl_set_cpu_budget(int threads);


void pl_free_bytes(PLBytes bytes);
void pl_release(PLImage *image);
int pl_width(const PLImage *image);
int pl_height(const PLImage *image);
CFDictionaryRef pl_rendered_properties(const char *path,int avif) CF_RETURNS_RETAINED;
CFDictionaryRef pl_capture_properties(const PLImage *image) CF_RETURNS_NOT_RETAINED;
PLImage *pl_from_srgb8(const unsigned char *rgba,int width,int height);
PLImage *pl_from_linear_rgba(const float *rgba,int width,int height,float scale);
PLImage *pl_develop(const char *path, const char *options, int edge, int *fullWidth, int *fullHeight);
PLImage *pl_develop_miniature(const char *path, const char *options, int edge, int *fullWidth, int *fullHeight);
PLImage *pl_resize(const PLImage *image,int width,int height);
PLImage *pl_crop_rotate(const PLImage *image,double x,double y,double cropWidth,double cropHeight,double angle,int quarterTurns,int width,int height);
PLImage *pl_style(const PLImage *image,const char *preset,int stage);
int pl_auto_exposure(const PLImage *image,double *ev,double *median,double *peak);
PLBytes pl_thumbnail(const char *path);
PLBytes pl_encode_map_avif(const unsigned char *gray,int width,int height);
PLBytes pl_encode(const PLImage *raw,const PLImage *styled,const char *preset,const char *format,const void *icc,size_t iccSize,const void *exif,size_t exifSize,const void *xmp,size_t xmpSize);
PLBytes pl_encode_preserved_hdr(const PLImage *sdr,const PLImage *styled,const PLImage *originalHDR,const char *preset,const char *format,const void *icc,size_t iccSize,const void *exif,size_t exifSize,const void *xmp,size_t xmpSize);
PLBytes pl_preview_hdr(const PLImage *raw,const PLImage *styled,const PLImage *sourceHDR,const char *preset);
PLBytes pl_rgb8(const PLImage *image,int gammaEncode);
PLImage *pl_test_image(int width,int height);
int pl_test_uhdr_decode(const void *data,size_t size,int width,int height);
#ifdef __cplusplus
}
#endif
#endif
