#include <cuda_runtime.h>
#include "light_cuda.h"
#include <memory>

namespace {
void check(cudaError_t result,const char *stage) {
    if(result!=cudaSuccess)throw CudaFailure(std::string(stage)+": "+cudaGetErrorString(result));
}

template<typename T> struct FreeDevice {
    void operator()(T *p) const { cudaFree(p); }
};
template<typename T> using Buffer=std::unique_ptr<T,FreeDevice<T>>;
template<typename T> Buffer<T> allocate(size_t count,const T *host=nullptr) {
    T *ptr=nullptr;
    check(cudaMalloc(&ptr,count*sizeof(T)),"CUDA allocation");
    Buffer<T> owner(ptr);
    if(host)check(cudaMemcpy(ptr,host,count*sizeof(T),cudaMemcpyHostToDevice),"CUDA upload");
    return owner;
}

// Flatten variable-length Lanczos taps once per axis, not once per pixel.
struct Axis {
    Buffer<int> offsets;
    Buffer<Weight> taps;
    Axis(int from,int to) {
        std::vector<int> starts{0};
        std::vector<Weight> flat;
        for(auto& row:weights(from,to)){
            flat.insert(flat.end(),row.begin(),row.end());
            starts.push_back(int(flat.size()));
        }
        offsets=allocate(starts.size(),starts.data());
        taps=allocate(flat.size(),flat.data());
    }
};

constexpr int threads=256;
int blocks(size_t count) { return int((count+threads-1)/threads); }

template<bool vertical>
__global__ void resample(const RGB *src,RGB *dst,int stride,int width,size_t count,
                         const int *offsets,const Weight *taps) {
    size_t n=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(n>=count)return;
    int x=n%width,y=n/width,axis=vertical?y:x;
    RGB sum{};
    for(int k=offsets[axis];k<offsets[axis+1];++k){
        Weight tap=taps[k];
        RGB p=src[vertical?size_t(tap.index)*stride+x:size_t(y)*stride+tap.index];
        sum.r+=p.r*tap.w;sum.g+=p.g*tap.w;sum.b+=p.b*tap.w;
    }
    dst[n]=vertical?RGB{unit(sum.r),unit(sum.g),unit(sum.b)}:sum;
}

__global__ void sampleMeter(const RGB *src,MeterPoint *points,int width,int cols,int step,int count) {
    int n=blockIdx.x*blockDim.x+threadIdx.x;
    if(n>=count)return;
    int x=step/2+(n%cols)*step,y=step/2+(n/cols)*step;
    RGB p=src[y*width+x];
    points[n]={unit(lum(p)),unit(fmaxf(p.r,fmaxf(p.g,p.b)))};
}

__global__ void stylePixels(RGB *image,size_t count,LightStyle style) {
    size_t n=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(n<count)image[n]=style.apply(image[n]);
}
}

std::string CudaFrame::device() {
    cudaDeviceProp props{};
    check(cudaGetDeviceProperties(&props,0),"CUDA device");
    check(cudaSetDevice(0),"CUDA initialization");
    return props.name;
}

CudaFrame::CudaFrame(const RGB *pixels,int w,int h):width(w),height(h) {
    check(cudaSetDevice(0),"CUDA worker");
    source=allocate(size_t(w)*h,pixels).release();
}
CudaFrame::~CudaFrame() {
    if(output && output!=source)cudaFree(output);
    cudaFree(source);
}

RGB *CudaFrame::resize(int w,int h) {
    if(w==width && h==height)return source;
    Axis horizontal(width,w),vertical(height,h);
    auto temp=allocate<RGB>(size_t(w)*height);
    auto result=allocate<RGB>(size_t(w)*h);
    resample<false><<<blocks(size_t(w)*height),threads>>>(source,temp.get(),width,w,size_t(w)*height,
        horizontal.offsets.get(),horizontal.taps.get());
    check(cudaGetLastError(),"CUDA horizontal resize");
    resample<true><<<blocks(size_t(w)*h),threads>>>(temp.get(),result.get(),w,w,size_t(w)*h,
        vertical.offsets.get(),vertical.taps.get());
    check(cudaGetLastError(),"CUDA vertical resize");
    check(cudaDeviceSynchronize(),"CUDA resize");
    return result.release();
}

std::vector<MeterPoint> CudaFrame::meter(int w,int h,int step) {
    auto sample=resize(w,h);
    Buffer<RGB> owned(sample==source?nullptr:sample);
    int cols=(w+step-1-step/2)/step,rows=(h+step-1-step/2)/step;
    std::vector<MeterPoint> points(cols*rows);
    auto devicePoints=allocate<MeterPoint>(points.size());
    sampleMeter<<<blocks(points.size()),threads>>>(sample,devicePoints.get(),w,cols,step,int(points.size()));
    check(cudaGetLastError(),"CUDA meter");
    check(cudaMemcpy(points.data(),devicePoints.get(),points.size()*sizeof(MeterPoint),cudaMemcpyDeviceToHost),"CUDA meter readback");
    return points;
}

void CudaFrame::prepare(int w,int h) {
    output=resize(w,h);
}

void CudaFrame::render(LightStyle style,RGB *pixels,size_t count) {
    auto tone=allocate(LightStyle::toneSize+1,style.tone);
    auto gamma=allocate(LightStyle::gammaSize+1,style.gamma);
    style.tone=tone.get();
    style.gamma=gamma.get();
    stylePixels<<<blocks(count),threads>>>(output,count,style);
    check(cudaGetLastError(),"CUDA adjustments");
    check(cudaMemcpy(pixels,output,count*sizeof(RGB),cudaMemcpyDeviceToHost),"CUDA image readback");
}
