#pragma once
#include "light_pixels.h"
#include <stdexcept>
#include <string>

// No CUDA SDK headers needed in the portable CLI translation unit.
struct CudaFailure : std::runtime_error { using std::runtime_error::runtime_error; };
struct MeterPoint { float luma,bright; };
class CudaFrame {
    int width,height;
    RGB *source=nullptr,*output=nullptr;
    RGB *resize(int w,int h);
public:
    static std::string device();
    CudaFrame(const RGB *pixels,int w,int h);
    ~CudaFrame();
    CudaFrame(const CudaFrame&)=delete;
    CudaFrame& operator=(const CudaFrame&)=delete;
    std::vector<MeterPoint> meter(int w,int h,int step);
    void prepare(int w,int h);
    void render(LightStyle style,RGB *pixels,size_t count);
};
