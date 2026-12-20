#pragma once
#include "light_pixels.h"
#include <stdexcept>
#include <string>

// No CUDA SDK headers needed in the portable CLI translation unit.
struct CudaFailure : std::runtime_error { using std::runtime_error::runtime_error; };
struct MeterPoint { float luma,bright; };

// LibRaw's working image consists of four 16-bit channels per pixel.
namespace RawCuda {
using Pixel = unsigned short[4];
struct Scale { float gain[4]; unsigned black[4]; };
struct Bayer { int color[4]; };
struct Matrix { float row[3][4]; };
constexpr int bins=8192;
using Histogram = int[4][bins];
void scale(Pixel *image,size_t count,Scale scale);
void interpolate(Pixel *image,int width,int height,Bayer pattern);
void convert(Pixel *image,size_t count,Matrix matrix,int (*histogram)[bins]);
}

class CudaFrame {
    int width,height;
    RGB *source=nullptr,*output=nullptr;
    RGB *resize(int w,int h);
public:
    static std::string device();
    CudaFrame(const unsigned short *pixels,int w,int h,int stride);
    ~CudaFrame();
    CudaFrame(const CudaFrame&)=delete;
    CudaFrame& operator=(const CudaFrame&)=delete;
    std::vector<MeterPoint> meter(int w,int h,int step);
    void prepare(int w,int h);
    void download(RGB *pixels,size_t count);
    void render(LightStyle style,RGB *pixels,size_t count);
};
