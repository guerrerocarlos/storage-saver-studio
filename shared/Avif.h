#pragma once
#include <avif/avif.h>
#include <algorithm>
#include <cmath>
#include <memory>
#include <vector>

// Both engines supply sRGB for SDR and linear Rec.709 for HDR. Use the
// same absolute PQ transfer as the preview, with diffuse white at 203 nits.
namespace studio {
inline float pq(float linear) {
    float p=std::pow(std::clamp(linear*203.f/10000.f,0.f,1.f),2610.f/16384);
    return std::pow((3424.f/4096+2413.f/128*p)/(1+2392.f/128*p),2523.f/32);
}

struct AvifOptions {
    int depth=10,quality=40,speed=8,threads=1;
    avifPixelFormat chroma=AVIF_PIXEL_FORMAT_YUV420;
    bool hdr=false,lossless=false;
    const uint8_t *xmp=nullptr;
    size_t xmpSize=0;
};

template<class Fill>
avifResult encodeAvif(int w,int h,const AvifOptions &opt,const void *exif,size_t length,
                      std::vector<uint8_t> &bytes,Fill fill) {
    if (w<=0 || h<=0 || (opt.depth!=8 && opt.depth!=10) || (opt.hdr && opt.depth!=10) ||
        opt.quality<0 || opt.quality>100 || opt.speed<0 || opt.speed>10)
        return AVIF_RESULT_INVALID_ARGUMENT;
    std::unique_ptr<avifImage,decltype(&avifImageDestroy)> im(
        avifImageCreate(w,h,opt.depth,opt.lossless ? AVIF_PIXEL_FORMAT_YUV444 : opt.chroma),avifImageDestroy);
    std::unique_ptr<avifEncoder,decltype(&avifEncoderDestroy)> enc(avifEncoderCreate(),avifEncoderDestroy);
    if (!im || !enc) return AVIF_RESULT_OUT_OF_MEMORY;
    im->colorPrimaries=AVIF_COLOR_PRIMARIES_BT709;
    im->transferCharacteristics=opt.hdr ? AVIF_TRANSFER_CHARACTERISTICS_PQ : AVIF_TRANSFER_CHARACTERISTICS_SRGB;
    im->matrixCoefficients=opt.lossless ? AVIF_MATRIX_COEFFICIENTS_IDENTITY : AVIF_MATRIX_COEFFICIENTS_BT709;
    im->yuvRange=AVIF_RANGE_FULL;
    if (exif && length>6) {
        auto status=avifImageSetMetadataExif(im.get(),static_cast<const uint8_t*>(exif)+6,length-6);
        if (status!=AVIF_RESULT_OK) return status;
    }
    if (opt.xmp && opt.xmpSize) {
        auto status=avifImageSetMetadataXMP(im.get(),opt.xmp,opt.xmpSize);
        if (status!=AVIF_RESULT_OK) return status;
    }
    avifRGBImage rgb;
    avifRGBImageSetDefaults(&rgb,im.get());
    rgb.format=AVIF_RGB_FORMAT_RGB;
    rgb.maxThreads=opt.threads;
    auto status=avifRGBImageAllocatePixels(&rgb);
    if (status!=AVIF_RESULT_OK) return status;
    fill(rgb.pixels,rgb.rowBytes);
    status=avifImageRGBToYUV(im.get(),&rgb);
    avifRGBImageFreePixels(&rgb);
    if (status!=AVIF_RESULT_OK) return status;
    enc->codecChoice=AVIF_CODEC_CHOICE_AOM;
    enc->maxThreads=opt.threads;
    enc->autoTiling=opt.threads>1;
    enc->quality=opt.lossless ? AVIF_QUALITY_LOSSLESS : opt.quality;
    enc->speed=opt.speed;
    avifRWData out=AVIF_DATA_EMPTY;
    status=avifEncoderWrite(enc.get(),im.get(),&out);
    if (status==AVIF_RESULT_OK) bytes.assign(out.data,out.data+out.size);
    avifRWDataFree(&out);
    return status;
}
}
