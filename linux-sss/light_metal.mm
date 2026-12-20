#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "light_gpu.h"
#include <algorithm>
#include <cstring>

namespace {
using Buffer=id<MTLBuffer>;
struct Dims { int x,y,z=0,padding=0; };
static_assert(sizeof(RGB)==12 && sizeof(Weight)==8 && sizeof(StyleParameters)==44);
static_assert(sizeof(MeterPoint)==8 && RawGPU::bins==8192);

struct Metal {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    NSMutableDictionary<NSString *,id<MTLComputePipelineState>> *pipelines;

    Metal() {
        device=MTLCreateSystemDefaultDevice();
        queue=[device newCommandQueue];
        if(!queue)throw GpuFailure("Metal device unavailable");
        const char *source=
#include "shader.inc"
        ;
        MTLCompileOptions *options=[MTLCompileOptions new];
        if(@available(macOS 15.0,*))options.mathMode=MTLMathModeSafe;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        else options.fastMathEnabled=NO;
#pragma clang diagnostic pop
        NSError *error=nil;
        auto library=[device newLibraryWithSource:[NSString stringWithUTF8String:source] options:options error:&error];
        if(!library)throw GpuFailure(std::string("Metal shader compilation: ")+error.localizedDescription.UTF8String);
        pipelines=[NSMutableDictionary new];
        for(NSString *name in library.functionNames){
            auto pipeline=[device newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:&error];
            if(!pipeline)throw GpuFailure(std::string("Metal pipeline: ")+error.localizedDescription.UTF8String);
            pipelines[name]=pipeline;
        }
    }
};
Metal& metal(){static Metal instance;return instance;}

Buffer buffer(size_t bytes,const void *src=nullptr) {
    if(!bytes || bytes>metal().device.maxBufferLength)throw GpuFailure("Metal buffer size unsupported");
    auto b=src?[metal().device newBufferWithBytes:src length:bytes options:MTLResourceStorageModeShared]
              :[metal().device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
    if(!b)throw GpuFailure("Metal buffer allocation failed");
    return b;
}
template<class T> Buffer param(const T& value){return buffer(sizeof(value),&value);}

// Every call runs under the CLI's device lock. Publish shared storage only after
// the command completes, so a GPU error leaves the CPU input intact for retry.
void run(NSString *name,size_t count,std::initializer_list<Buffer> buffers) {
    auto pipeline=metal().pipelines[name];
    auto command=[metal().queue commandBuffer];
    auto encoder=[command computeCommandEncoder];
    if(!pipeline||!encoder)throw GpuFailure("Metal command unavailable");
    [encoder setComputePipelineState:pipeline];
    NSUInteger index=0;
    for(auto b:buffers)[encoder setBuffer:b offset:0 atIndex:index++];
    auto group=std::min<NSUInteger>(256,pipeline.maxTotalThreadsPerThreadgroup);
    [encoder dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(group,1,1)];
    [encoder endEncoding];
    [command commit];
    [command waitUntilCompleted];
    if(command.status!=MTLCommandBufferStatusCompleted)
        throw GpuFailure(std::string("Metal ")+name.UTF8String+" failed");
}

void resizeAxis(Buffer src,Buffer dst,int from,int to,int stride,int width,bool vertical,size_t count){
    std::vector<int> offsets{0};
    std::vector<Weight> taps;
    for(auto& row:weights(from,to)){
        taps.insert(taps.end(),row.begin(),row.end());
        offsets.push_back(int(taps.size()));
    }
    run(@"resample",count,{src,dst,buffer(offsets.size()*sizeof(int),offsets.data()),
        buffer(taps.size()*sizeof(Weight),taps.data()),param(Dims{width,stride,vertical})});
}
}

namespace RawGPU {
void scale(Pixel *image,size_t count,Scale scale) {
    @autoreleasepool {
        auto data=buffer(count*sizeof(Pixel),image);
        run(@"scaleSamples",count,{data,param(scale.gain),param(scale.black)});
        std::memcpy(image,data.contents,data.length);
    }
}
void interpolate(Pixel *image,int width,int height,Bayer pattern) {
    @autoreleasepool {
        size_t count=size_t(width)*height;
        auto data=buffer(count*sizeof(Pixel),image);
        auto output=buffer(data.length);
        run(@"bilinear",count,{data,output,param(Dims{width,height}),param(pattern)});
        std::memcpy(image,output.contents,output.length);
    }
}
void convert(Pixel *image,int width,int height,RawFilter filter,Matrix matrix,int (*histogram)[bins]) {
    @autoreleasepool {
        size_t count=size_t(width)*height;
        auto data=buffer(count*sizeof(Pixel),image);
        if(filter.passes){
            auto other=buffer(data.length);
            for(int i=0;i<filter.passes;++i){
                run(@"medianChroma",count,{data,other,param(Dims{width,height})});
                std::swap(data,other);
            }
        }
        auto hist=buffer(sizeof(Histogram));
        std::memset(hist.contents,0,hist.length);
        run(@"cameraRGB",count,{data,param(matrix),hist,param(filter)});
        std::memcpy(image,data.contents,data.length);
        std::memcpy(histogram,hist.contents,hist.length);
    }
}
}

struct GpuFrame::Impl {
    Buffer source,output,packed;
    Buffer resize(int width,int height,int w,int h) {
        if(width==w && height==h)return source;
        auto tmp=buffer(size_t(w)*height*sizeof(RGB));
        auto dst=buffer(size_t(w)*h*sizeof(RGB));
        resizeAxis(source,tmp,width,w,width,w,false,size_t(w)*height);
        resizeAxis(tmp,dst,height,h,w,w,true,size_t(w)*h);
        return dst;
    }
};
std::string GpuFrame::device() {
    @autoreleasepool {return metal().device.name.UTF8String;}
}
GpuFrame::GpuFrame(const unsigned short *pixels,int w,int h,int stride,const uint16_t *curve)
    :width(w),height(h),impl(std::make_unique<Impl>()) {
    @autoreleasepool {
        int channels=curve?4:3;
        auto input=buffer((size_t(h-1)*stride+w)*channels*sizeof(uint16_t),pixels);
        auto lut=curve?buffer(65536*sizeof(uint16_t),curve):buffer(sizeof(uint16_t));
        impl->source=buffer(size_t(w)*h*sizeof(RGB));
        run(@"linearRGB",size_t(w)*h,{input,impl->source,lut,param(Dims{w,stride,channels})});
    }
}
GpuFrame::~GpuFrame()=default;

std::vector<MeterPoint> GpuFrame::meter(int w,int h,int step) {
    @autoreleasepool {
        auto sample=impl->resize(width,height,w,h);
        int cols=(w+step-1-step/2)/step,rows=(h+step-1-step/2)/step;
        std::vector<MeterPoint> points(cols*rows);
        auto dst=buffer(points.size()*sizeof(MeterPoint));
        run(@"sampleMeter",points.size(),{sample,dst,param(Dims{w,cols,step})});
        std::memcpy(points.data(),dst.contents,dst.length);
        return points;
    }
}
void GpuFrame::prepare(int w,int h) {
    @autoreleasepool {
        targetW=w;targetH=h;
        impl->output=impl->resize(width,height,w,h);
        impl->source=nil;
    }
}
void GpuFrame::download(RGB *pixels,size_t count) {
    std::memcpy(pixels,impl->output.contents,count*sizeof(RGB));
}
void GpuFrame::render(LightStyle style,float detail) {
    @autoreleasepool {
        size_t count=size_t(targetW)*targetH;
        impl->packed=buffer(count*3);
        auto tone=buffer((style.toneSize+1)*sizeof(float),style.tone);
        auto gamma=buffer((style.gammaSize+1)*sizeof(float),style.gamma);
        run(@"stylePixels",count,{impl->output,impl->packed,param(style.params),
                                  tone,gamma,param(unsigned(detail!=0))});
        if(detail)run(@"detailPixels",count,{impl->output,impl->packed,param(Dims{targetW,targetH}),param(detail)});
    }
}
std::shared_ptr<uint8_t> GpuFrame::rgb8() {
    // Retain the Metal allocation until libjpeg has consumed its final scanline.
    Buffer owner=impl->packed;
    return {static_cast<uint8_t*>(owner.contents),[owner](uint8_t*){(void)owner;}};
}
