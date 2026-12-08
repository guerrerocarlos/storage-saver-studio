#import <Metal/Metal.h>
#include <atomic>
#include <mutex>
#include <cstring>
#include "NativeMetalShaders.h"

/// Shared-memory storage avoids CPU/GPU copies on Apple Silicon. Commands
/// complete before CPU codecs access their outputs. Inactive scratch buffers
/// may be reused, with a fixed memory budget.
static thread_local bool cpuOnly=false;
static thread_local int cpuBudget=0;
static std::atomic<uint64_t> metalDispatches{0};
static bool backgroundQoS() {
    auto q=qos_class_self();return q==QOS_CLASS_UTILITY||q==QOS_CLASS_BACKGROUND;
}
class MetalState {
    std::mutex mutex;
    NSMutableArray<id<MTLBuffer>> *pool;
    size_t pooledBytes=0;
public:
    id<MTLDevice> device;
    id<MTLCommandQueue> foreground,background;
    NSDictionary<NSString*,id<MTLComputePipelineState>> *pipelines;
    MetalState() {
        @autoreleasepool {
            pool=[NSMutableArray new];
            if(getenv("SSS_DISABLE_METAL"))return;
            device=MTLCreateSystemDefaultDevice();
            if(!device)return;
            NSError *error=nil;
            MTLCompileOptions *options=[MTLCompileOptions new];options.mathMode=MTLMathModeSafe;
            id<MTLLibrary> library=[device newLibraryWithSource:[NSString stringWithUTF8String:metalShaders] options:options error:&error];
            if(!library){fprintf(stderr,"Metal shader compilation failed: %s\n",error.localizedDescription.UTF8String);return;}
            NSMutableDictionary *states=[NSMutableDictionary new];
            for(NSString *name in @[@"baseline",@"edit",@"detail",@"resizePass",@"hdrPixels"]) {
                auto fn=[library newFunctionWithName:name];
                auto state=fn?[device newComputePipelineStateWithFunction:fn error:&error]:nil;
                if(!state){fprintf(stderr,"Metal pipeline failed: %s\n",name.UTF8String);return;}
                states[name]=state;
            }
            foreground=[device newCommandQueue];background=[device newCommandQueue];
            pipelines=[states copy];
        }
    }
    bool available() const {return pipelines!=nil&&foreground!=nil&&background!=nil;}
    id<MTLBuffer> acquire(size_t bytes) {
        if(!available()||cpuOnly||!bytes||bytes>device.maxBufferLength)return nil;
        size_t capacity=(bytes+65535)&~size_t(65535);
        {
            std::lock_guard<std::mutex> lock(mutex);
            for(NSUInteger i=0;i<pool.count;i++){
                auto b=pool[i];if(b.length==capacity){pooledBytes-=b.length;[pool removeObjectAtIndex:i];return b;}
            }
        }
        return [device newBufferWithLength:capacity options:MTLResourceStorageModeShared];
    }
    void release(id<MTLBuffer> b) {
        if(!b||b.length>64*1024*1024)return;
        std::lock_guard<std::mutex> lock(mutex);
        if(pooledBytes+b.length<=128*1024*1024){[pool addObject:b];pooledBytes+=b.length;}
    }
    bool run(NSString *name,size_t count,void (^bindings)(id<MTLComputeCommandEncoder>)) {
        if(cpuOnly||!available()||count==0)return false;
        @autoreleasepool {
            auto state=pipelines[name];auto queue=backgroundQoS()?background:foreground;
            auto command=[queue commandBuffer];auto encoder=[command computeCommandEncoder];
            if(!state||!command||!encoder)return false;
            [encoder setComputePipelineState:state];bindings(encoder);
            NSUInteger width=std::min<NSUInteger>(256,state.maxTotalThreadsPerThreadgroup);
            width=std::max<NSUInteger>(state.threadExecutionWidth,width/state.threadExecutionWidth*state.threadExecutionWidth);
            [encoder dispatchThreads:MTLSizeMake(count,1,1) threadsPerThreadgroup:MTLSizeMake(width,1,1)];
            [encoder endEncoding];[command commit];[command waitUntilCompleted];
            if(command.status!=MTLCommandBufferStatusCompleted)return false;
            metalDispatches.fetch_add(1,std::memory_order_relaxed);return true;
        }
    }
};
static MetalState &metal(){static MetalState *state=new MetalState();return *state;}
struct MetalStorage {
    id<MTLBuffer> buffer;
    std::vector<uint8_t> fallback;
    size_t length;
    explicit MetalStorage(size_t length):length(length) {
        buffer=metal().acquire(length);
        if(!buffer)fallback.resize(length);
    }
    ~MetalStorage(){metal().release(buffer);}
    MetalStorage(const MetalStorage &other):MetalStorage(other.length){memcpy(data(),other.data(),length);}
    MetalStorage &operator=(const MetalStorage&)=delete;
    void *data(){return buffer?buffer.contents:fallback.data();}
    const void *data()const{return buffer?buffer.contents:fallback.data();}
};
template<class T> struct PixelStorage {
    MetalStorage storage;
    size_t count;
    explicit PixelStorage(size_t count):storage(count*sizeof(T)),count(count){}
    PixelStorage(const PixelStorage &other):storage(other.storage),count(other.count){}
    T *data(){return (T*)storage.data();}
    const T *data()const{return (const T*)storage.data();}
    T &operator[](size_t n){return data()[n];}
    const T &operator[](size_t n)const{return data()[n];}
    size_t size()const{return count;}
    id<MTLBuffer> buffer()const{return storage.buffer;}
};
static id<MTLBuffer> inputBuffer(const void *data,size_t bytes) {
    if(!bytes){uint32_t zero=0;return [metal().device newBufferWithBytes:&zero length:sizeof(zero) options:MTLResourceStorageModeShared];}
    return [metal().device newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared];
}
