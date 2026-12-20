#include <cuda_runtime.h>
#include <cstring>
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

__global__ void linearRGB(const unsigned short *src,RGB *dst,size_t count) {
    size_t i=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(i<count)dst[i]={src[3*i]/65535.f,src[3*i+1]/65535.f,src[3*i+2]/65535.f};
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

CudaFrame::CudaFrame(const unsigned short *pixels,int w,int h,int stride):width(w),height(h) {
    check(cudaSetDevice(0),"CUDA worker");
    size_t count=size_t(w)*h;
    auto packed=allocate<unsigned short>(3*count);
    auto linear=allocate<RGB>(count);
    // Copy just the visible inset, preserving LibRaw's orientation and stride.
    size_t pitch=3*w*sizeof(unsigned short);
    check(cudaMemcpy2D(packed.get(),pitch,pixels,3*stride*sizeof(unsigned short),pitch,h,
                       cudaMemcpyHostToDevice),"CUDA RGB16 upload");
    linearRGB<<<blocks(count),threads>>>(packed.get(),linear.get(),count);
    check(cudaGetLastError(),"CUDA RGB16 conversion");
    check(cudaDeviceSynchronize(),"CUDA RGB16 conversion");
    source=linear.release();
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
    download(pixels,count);
}

void CudaFrame::download(RGB *pixels,size_t count) {
    check(cudaMemcpy(pixels,output,count*sizeof(RGB),cudaMemcpyDeviceToHost),"CUDA image readback");
}

namespace RawCuda {
namespace {
__device__ unsigned short sample16(float value) {
    return static_cast<unsigned short>(fminf(65535.f,fmaxf(0.f,value)));
}

__global__ void scaleSamples(Pixel *image,size_t count,Scale scale) {
    size_t i=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(i>=count)return;
    for(int c=0;c<4;++c){
        int v=image[i][c];
        if(v)image[i][c]=sample16((v-int(scale.black[c]))*scale.gain[c]);
    }
}

// Use the actual Bayer phase after LibRaw has merged the two greens.
// Only read measured channels. The one-pixel border is already interpolated.
__global__ void bilinear(const Pixel *input,Pixel *output,int width,int height,Bayer tile) {
    size_t i=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(i>=size_t(width)*height)return;
    int x=i%width,y=i/width;
    for(int c=0;c<4;++c)output[i][c]=input[i][c];
    if(!x||!y||x==width-1||y==height-1)return;
    int phase=(y%2)*2+x%2,center=tile.color[phase];
    if(center==1){
        int h=tile.color[phase^1],v=tile.color[phase^2];
        output[i][h]=(input[i-1][h]+input[i+1][h])/2;
        output[i][v]=(input[i-width][v]+input[i+width][v])/2;
    }else{
        int other=2-center;
        output[i][1]=(input[i-1][1]+input[i+1][1]+input[i-width][1]+input[i+width][1])/4;
        output[i][other]=(input[i-width-1][other]+input[i-width+1][other]+
                          input[i+width-1][other]+input[i+width+1][other])/4;
    }
}

__global__ void cameraRGB(Pixel *image,size_t count,Matrix matrix,int *histogram) {
    size_t i=size_t(blockIdx.x)*blockDim.x+threadIdx.x;
    if(i>=count)return;
    float r=image[i][0],g=image[i][1],b=image[i][2];
    for(int c=0;c<3;++c){
        const float *m=matrix.row[c];
        auto value=sample16(m[0]*r+m[1]*g+m[2]*b);
        image[i][c]=value;
        atomicAdd(histogram+c*bins+(value>>3),1);
    }
}

// A failed transfer must leave the original in place for LibRaw's CPU loop.
// This buffer is reused under the same device lock as the post-RAW kernels.
void publish(Pixel *image,const Pixel *device,size_t count) {
    static std::unique_ptr<Pixel[]> scratch;
    static size_t capacity=0;
    if(count>capacity){
        scratch.reset(new Pixel[count]);
        capacity=count;
    }
    check(cudaMemcpy(scratch.get(),device,count*sizeof(Pixel),cudaMemcpyDeviceToHost),"CUDA RAW readback");
    std::memcpy(image,scratch.get(),count*sizeof(Pixel));
}
}

void scale(Pixel *image,size_t count,Scale scale) {
    auto data=allocate(count,image);
    scaleSamples<<<blocks(count),threads>>>(data.get(),count,scale);
    check(cudaGetLastError(),"CUDA RAW scaling");
    publish(image,data.get(),count);
}

void interpolate(Pixel *image,int width,int height,Bayer pattern) {
    size_t count=size_t(width)*height;
    auto data=allocate(count,image);
    auto output=allocate<Pixel>(count);
    bilinear<<<blocks(count),threads>>>(data.get(),output.get(),width,height,pattern);
    check(cudaGetLastError(),"CUDA Bayer interpolation");
    publish(image,output.get(),count);
}

void convert(Pixel *image,size_t count,Matrix matrix,int (*histogram)[bins]) {
    auto data=allocate(count,image);
    auto hist=allocate<int>(4*bins);
    check(cudaMemset(hist.get(),0,sizeof(Histogram)),"CUDA histogram clear");
    cameraRGB<<<blocks(count),threads>>>(data.get(),count,matrix,hist.get());
    check(cudaGetLastError(),"CUDA camera RGB");
    Histogram result;
    check(cudaMemcpy(result,hist.get(),sizeof(result),cudaMemcpyDeviceToHost),"CUDA histogram readback");
    publish(image,data.get(),count);
    std::memcpy(histogram,result,sizeof(result));
}
}
