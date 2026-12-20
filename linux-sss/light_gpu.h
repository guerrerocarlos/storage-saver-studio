#pragma once
#include "light_pixels.h"
#include <stdexcept>
#include <string>
#include <cstdint>
#include <memory>

// No GPU SDK headers needed in the portable CLI translation unit.
struct GpuFailure : std::runtime_error { using std::runtime_error::runtime_error; };
struct MeterPoint { float luma,bright; };

// LibRaw's working image consists of four 16-bit channels per pixel.
namespace RawGPU {
using Pixel = unsigned short[4];
struct Scale { float gain[4]; unsigned black[4]; };
struct Bayer { int color[4]; };
struct Matrix { float row[3][4]; };
constexpr int bins=8192;
using Histogram = int[4][bins];
void scale(Pixel *image,size_t count,Scale scale);
void interpolate(Pixel *image,int width,int height,Bayer pattern);
void convert(Pixel *image,int width,int height,RawFilter filter,Matrix matrix,int (*histogram)[bins]);
}

class GpuFrame {
    int width,height;
    int targetW=0,targetH=0;
#ifdef SSS_METAL
    struct Impl;
    std::unique_ptr<Impl> impl;
#else
    uint8_t *packed=nullptr;
    RGB *source=nullptr,*output=nullptr;
    RGB *resize(int w,int h);
#endif
public:
    static std::string device();
    GpuFrame(const unsigned short *pixels,int w,int h,int stride,const uint16_t *curve);
    ~GpuFrame();
    GpuFrame(const GpuFrame&)=delete;
    GpuFrame& operator=(const GpuFrame&)=delete;
    std::vector<MeterPoint> meter(int w,int h,int step);
    void prepare(int w,int h);
    void download(RGB *pixels,size_t count);
    void render(LightStyle style,float detail);
    std::shared_ptr<uint8_t> rgb8();
#ifdef SSS_NVJPEG
    std::vector<uint8_t> encode(int quality,int sampling,bool optimize);
#endif
};
