// Portable CPU implementation of Storage Saver Studio's RAW -> Ultra HDR JPEG path.
// Uses the same native imaging algorithms and codec API as NativeImage.mm.
// Linux pilot: RAW sources, identity crop, JPEG SDR/Ultra HDR only.
#include <algorithm>
#include <array>
#include <cmath>
#include <cfloat>
#include <cstdint>
#include <cctype>
#include <set>
#include <atomic>
#include <thread>
#include <spawn.h>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <setjmp.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <cerrno>
#include <mutex>
#include <omp.h>
#include <libraw/libraw.h>
#include <jpeglib.h>
#include <lcms2.h>
#include <nlohmann/json.hpp>
#include "light_pixels.h"
struct RawStages {
    std::vector<std::string> completed;
    std::string failure;
};
#if defined(SSS_CUDA) || defined(SSS_METAL)
#define SSS_GPU
#include "light_raw.h"
static std::mutex deviceLock;
#else
class GpuFrame;
#endif
#ifndef SSS_LIGHT
#include "ultrahdr_api.h"
#endif
using json=nlohmann::json;
static constexpr int recipeSchema=1,processingEngine=1;
using Clock=std::chrono::steady_clock;
static long ms(Clock::time_point t){return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-t).count();}
namespace fs=std::filesystem;
struct PLImage {int w,h;std::vector<RGB> pixels;PLImage(int w,int h):w(w),h(h),pixels(size_t(w)*h){}};
static double num(const json& d,const char*k,double def=0){if(!d.contains(k)||d[k].is_null())return def;return d[k].is_boolean()?double(d[k].get<bool>()):d[k].get<double>();}
static json dict(const json& d,const char*k){return d.contains(k)&&d[k].is_object()?d[k]:json::object();}
static std::vector<float> arr(const json& a){return a.is_array()?a.get<std::vector<float>>():std::vector<float>{};}
template<class F> static void rows(int h,F f){
    #pragma omp parallel for schedule(static)
    for(int y=0;y<h;y++)f(y);
}
static void checkRaw(int r){if(r!=LIBRAW_SUCCESS)throw std::runtime_error(libraw_strerror(r));}
static float clip(float v,float lo=0,float hi=1){return std::clamp(v,lo,hi);}
static float gammaExact(float x){x=clip(x);return x<=.0031308f?12.92f*x:1.055f*powf(x,1.f/2.4f)-.055f;}
static float linearExact(float x){return x<=.04045f?x/12.92f:powf((x+.055f)/1.055f,2.4f);}
#ifdef SSS_LIGHT
// Opt-in benchmark: bounded, linearly interpolated sRGB transfer tables.
// No change to default Light or production behavior.
static const bool fastTransfer=std::getenv("SSS_LIGHT_FAST_TRANSFER")!=nullptr;
static bool fusedKernel=true, persistentMetadata=true, bufferRaw=true;
static std::string backend="auto",jpegEncoder="auto",gpuDevice,gpuUnavailable;
#if defined(SSS_CUDA)
static const std::string gpuName="cuda";
#elif defined(SSS_METAL)
static const std::string gpuName="metal";
#else
static const std::string gpuName="none";
#endif
static bool requireGpu(){return backend=="cuda"||backend=="metal";}
static void selectBackend(){
    if(jpegEncoder=="nvjpeg"){
#ifndef SSS_NVJPEG
        throw std::runtime_error("nvJPEG is not built into this binary");
#endif
        if(backend=="cpu"||!fusedKernel)throw std::runtime_error("nvJPEG requires fused CUDA rendering");
    }
    if(backend=="cpu")return;
    std::string label=backend=="metal"?"Metal":"CUDA";
    if(!fusedKernel&&requireGpu())throw std::runtime_error(label+" requires --kernel fused");
    if(requireGpu()&&backend!=gpuName)throw std::runtime_error(label+" not built");
#ifdef SSS_GPU
    try {gpuDevice=GpuFrame::device();}
    catch(const GpuFailure& e){gpuUnavailable=e.what();}
#else
    gpuUnavailable="GPU support not built";
#endif
    if((requireGpu()||jpegEncoder=="nvjpeg")&&!gpuUnavailable.empty())throw std::runtime_error(gpuUnavailable);
}
struct TransferTables {
    static constexpr int n=LightStyle::gammaSize;
    std::array<float,n+1> gamma,linear;
    TransferTables(){for(int i=0;i<=n;i++){float x=float(i)/n;gamma[i]=gammaExact(x);linear[i]=linearExact(x);}}
};
static const TransferTables& transferTables(){static const TransferTables tables;return tables;}
static float sampleTransfer(const std::array<float,TransferTables::n+1>& table,float x){
    float pos=x*TransferTables::n;int i=int(pos);
    if(i>=TransferTables::n)return table.back();
    return table[i]+(pos-i)*(table[i+1]-table[i]);
}
#endif
static float gamma(float x){
#ifdef SSS_LIGHT
    if(fastTransfer&&std::isfinite(x))return sampleTransfer(transferTables().gamma,clip(x));
#endif
    return gammaExact(x);
}
static float linear(float x){
#ifdef SSS_LIGHT
    if(fastTransfer&&x>=0&&x<=1)return sampleTransfer(transferTables().linear,x);
#endif
    return linearExact(x);
}
static RGB gam(RGB v){return {gamma(v.r),gamma(v.g),gamma(v.b)};}
static RGB lin(RGB v){return {linear(v.r),linear(v.g),linear(v.b)};}
static RGB lab(RGB v){return labLinear(lin(v));}
static RGB unlab(RGB v){float l=v.r+.3963377774f*v.g+.2158037573f*v.b,m=v.r-.1055613458f*v.g-.0638541728f*v.b,s=v.r-.0894841775f*v.g-1.2914855480f*v.b;l=l*l*l;m=m*m*m;s=s*s*s;return gam({4.0767416621f*l-3.3077115913f*m+.2309699292f*s,-1.2684380046f*l+2.6097574011f*m-.3413193965f*s,-.0041960863f*l-.7034186147f*m+1.7076147010f*s});}
static float interp(const std::vector<double>& a,const std::vector<double>& b,double x){if(x<=a.front())return b.front();if(x>=a.back())return b.back();auto it=std::upper_bound(a.begin(),a.end(),x);size_t i=it-a.begin()-1;return b[i]+(b[i+1]-b[i])*(x-a[i])/(a[i+1]-a[i]);}
static float hueValue(const std::vector<float>& v,float angle){if(v.empty())return 0;float pos=(angle<0?angle+2*M_PI:angle)*v.size()/(2*M_PI);int i=int(pos)%v.size();float f=pos-floorf(pos);return v[i]*(1-f)+v[(i+1)%v.size()]*f;}
static std::vector<double> curveArray(const json& v){return v.is_array()?v.get<std::vector<double>>():std::vector<double>{};}
static bool any(const std::vector<float>& v){return std::any_of(v.begin(),v.end(),[](float x){return x!=0;});}
static int even(double n,int cap){return std::max(2,std::min(int(2*nearbyint(n/2)),cap/2*2));}
// Separable Lanczos-3 with antialiasing for downsampling.
std::vector<std::vector<Weight>> weights(int a,int b){
    std::vector<std::vector<Weight>> map(b);double scale=double(a)/b,filter=std::max(1.,scale);
    auto sinc=[](double x){return fabs(x)<1e-9?1.:sin(M_PI*x)/(M_PI*x);};
    for(int j=0;j<b;j++){double center=(j+.5)*scale-.5,sum=0;for(int i=std::max(0,int(ceil(center-3*filter)));i<=std::min(a-1,int(floor(center+3*filter)));i++){double x=(i-center)/filter,v=sinc(x)*sinc(x/3);map[j].push_back({i,float(v)});sum+=v;}for(auto &w:map[j])w.w/=sum;}return map;
}
static PLImage *resizeImage(const PLImage *src,int w,int h){
    if(w==src->w&&h==src->h)return new PLImage(*src);
    auto wx=weights(src->w,w),wy=weights(src->h,h);auto tmp=std::make_unique<PLImage>(w,src->h);auto out=std::make_unique<PLImage>(w,h);auto t=tmp.get();auto o=out.get();
    rows(src->h,[&](int y){for(int x=0;x<w;x++){RGB v{};for(auto k:wx[x]){auto p=src->pixels[size_t(y)*src->w+k.index];v.r+=p.r*k.w;v.g+=p.g*k.w;v.b+=p.b*k.w;}t->pixels[size_t(y)*w+x]=v;}});
    rows(h,[&](int y){for(int x=0;x<w;x++){RGB v{};for(auto k:wy[y]){auto p=t->pixels[size_t(k.index)*w+x];v.r+=p.r*k.w;v.g+=p.g*k.w;v.b+=p.b*k.w;}o->pixels[size_t(y)*w+x]={clip(v.r),clip(v.g),clip(v.b)};}});return out.release();
}
// Match the Mac creative meter: fixed 768-edge sample, median linear
// luminance and bright-channel P99; same absolute ±2 EV bound.
static json meterExposure(const PLImage *full,int width,int height,double target,double ceiling,GpuFrame *gpu){
    double scale=std::min({1.,768./width,768./height});
    auto evenSize=[](double n,int cap){return std::max(2,std::min(2*int(std::nearbyint(n/2)),cap/2*2));};
    int w=evenSize(width*scale,std::min(width,768)),h=evenSize(height*scale,std::min(height,768));
    std::vector<float> luma,bright;
    int step=std::max(1,int(std::ceil(std::sqrt(double(w)*h/65536.))));
#ifdef SSS_GPU
    if(gpu){
        for(auto point:gpu->meter(w,h,step)){
            luma.push_back(point.luma);bright.push_back(point.bright);
        }
    }else
#endif
    {
        std::unique_ptr<PLImage> sample(resizeImage(full,w,h));
        for(int y=step/2;y<h;y+=step)for(int x=step/2;x<w;x+=step){
            auto rgb=sample->pixels[size_t(y)*w+x];
            if(!std::isfinite(rgb.r)||!std::isfinite(rgb.g)||!std::isfinite(rgb.b))continue;
            luma.push_back(clip(lum(rgb)));bright.push_back(clip(std::max({rgb.r,rgb.g,rgb.b})));
        }
    }
    if(luma.empty())throw std::runtime_error("Empty exposure sample");
    auto percentile=[](std::vector<float>& v,double q){size_t i=std::min(v.size()-1,size_t(std::ceil(q*v.size()))-1);std::nth_element(v.begin(),v.begin()+i,v.end());return double(v[i]);};
    double median=percentile(luma,.5),peak=percentile(bright,.99);
    double ev=peak<.005?0:std::round(std::clamp(std::min(std::log2(target/std::max(median,.001)),std::log2(ceiling/std::max(peak,.001))),-2.,2.)*100)/100;
    return {{"ev",ev},{"median",median},{"peak",peak}};
}
// Retain the oriented 16-bit bitmap until the selected backend succeeds.
// CPU fallback can then replay from the same pixels without decoding twice.
using RawBuffer=std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)>;
struct RawBitmap {
    RawBuffer buffer;
    int w,h,x,y;
    std::vector<uint8_t> input;
    std::unique_ptr<LibRaw> owner;
    int stride() const {return owner?owner->imgdata.sizes.width:buffer->width;}
    const uint16_t *curve() const {return owner?owner->imgdata.color.curve:nullptr;}
    void release(){owner.reset();buffer.reset();std::vector<uint8_t>().swap(input);}
    const uint16_t *pixels() const {
        if(owner)return owner->imgdata.image[size_t(y)*stride()+x];
        return reinterpret_cast<const uint16_t*>(buffer->data)+(size_t(y)*buffer->width+x)*3;
    }
    std::unique_ptr<PLImage> linear() const {
        auto result=std::make_unique<PLImage>(w,h);
        auto src=pixels();
        rows(h,[&](int row){
            auto in=src+size_t(row)*stride()*(owner?4:3);
            auto out=result->pixels.data()+size_t(row)*w;
            if(auto lut=curve()){
                for(int i=0;i<w;++i,in+=4)out[i]={lut[in[0]]/65535.f,lut[in[1]]/65535.f,lut[in[2]]/65535.f};
            }else for(int i=0;i<w;++i,in+=3)out[i]={in[0]/65535.f,in[1]/65535.f,in[2]/65535.f};
        });
        return result;
    }
};
static RawBitmap develop(const char *path,const json& d,json& timings,RawStages &stages){
        auto tick=Clock::now();
#ifdef SSS_LIGHT
        std::vector<uint8_t> input;
#endif
        std::unique_ptr<LibRaw> rawOwner;
#ifdef SSS_GPU
        if(!gpuDevice.empty())rawOwner=std::make_unique<LightRaw>(deviceLock,stages);
#endif
        if(!rawOwner)rawOwner=std::make_unique<LibRaw>();
        auto &raw=*rawOwner;
#ifdef SSS_LIGHT
        // Read bounded RAWs once from NTFS/remote filesystems, avoiding costly
        // seek/read calls across WSL's filesystem bridge during decoding.
        auto sourceSize=fs::file_size(path);
        if(bufferRaw&&sourceSize>0&&sourceSize<=256ull*1024*1024){
            auto loadStart=Clock::now();input.resize(size_t(sourceSize));std::ifstream file(path,std::ios::binary);
            if(!file.read(reinterpret_cast<char*>(input.data()),std::streamsize(input.size())))throw std::runtime_error("RAW prefetch incomplete");
            timings["raw_preload_ms"]=ms(loadStart);checkRaw(raw.open_buffer(input.data(),input.size()));
        }else{timings["raw_preload_ms"]=0;checkRaw(raw.open_file(path));}
#else
        checkRaw(raw.open_file(path));
#endif
        auto &p=raw.imgdata.params;
        std::string wb=d.value("wb",std::string("camera"));p.use_camera_wb=wb=="camera";p.use_auto_wb=wb=="auto";p.output_color=1;p.gamm[0]=1;p.gamm[1]=1;p.output_bps=16;p.no_auto_bright=!num(d,"auto_bright");p.highlight=num(d,"highlight_mode",2);p.fbdd_noiserd=num(d,"fbdd");p.med_passes=num(d,"median");p.threshold=num(d,"noise");p.user_qual=num(d,"demosaic",-1);p.adjust_maximum_thr=num(d,"raw_maximum",.75);p.aber[0]=num(d,"ca_red",1);p.aber[2]=num(d,"ca_blue",1);p.exp_shift=exp2(num(d,"raw_ev"));p.exp_correc=num(d,"raw_ev")!=0;p.exp_preser=num(d,"raw_preserve");
        auto sizes=raw.imgdata.sizes;timings["raw_open_ms"]=ms(tick);tick=Clock::now();checkRaw(raw.unpack());timings["raw_unpack_ms"]=ms(tick);tick=Clock::now();checkRaw(raw.dcraw_process());timings["raw_process_ms"]=ms(tick);
        tick=Clock::now();
        bool direct=false;
#ifdef SSS_GPU
        if(!stages.failure.empty()&&requireGpu())throw GpuFailure(stages.failure);
        if(!gpuDevice.empty()&&stages.failure.empty())
            direct=static_cast<LightRaw&>(raw).prepareDirect();
#endif
        RawBuffer bitmap(nullptr,LibRaw::dcraw_clear_mem);
        if(!direct){
            int status=0;
            bitmap.reset(raw.dcraw_make_mem_image(&status));checkRaw(status);
            if(!bitmap||bitmap->type!=LIBRAW_IMAGE_BITMAP||bitmap->colors!=3||bitmap->bits!=16)throw std::runtime_error("Expected 16-bit RGB LibRaw image");
        }
        int w=direct?raw.imgdata.sizes.width:bitmap->width,h=direct?raw.imgdata.sizes.height:bitmap->height;
        int x=0,y=0;auto crop=sizes.raw_inset_crops[0];
        if(sizes.flip==0&&crop.cwidth>0&&crop.cheight>0){int cx=int(crop.cleft)-sizes.left_margin,cy=int(crop.ctop)-sizes.top_margin;if(cx>=0&&cy>=0&&cx+crop.cwidth<=w&&cy+crop.cheight<=h){x=cx;y=cy;w=crop.cwidth;h=crop.cheight;}}
#ifdef SSS_LIGHT
        if(direct){
            timings["raw_bitmap_float_ms"]=ms(tick);
            return {std::move(bitmap),w,h,x,y,std::move(input),std::move(rawOwner)};
        }
#endif
        timings["raw_bitmap_float_ms"]=ms(tick);
        return {std::move(bitmap),w,h,x,y};
}
static PLImage *style(const PLImage *src,json p,int stage){
 auto out=std::make_unique<PLImage>(src->w,src->h);auto o=out.get();
        if(stage==0){
            auto x=curveArray(p["tone_in"]),y=curveArray(p["tone_out"]);if(x.size()<2||x.size()!=y.size())throw std::runtime_error("Invalid tone curve");for(size_t i=0;i<x.size();i++){if(!std::isfinite(x[i])||!std::isfinite(y[i])||x[i]<0||x[i]>1||y[i]<0||y[i]>1||(i>0&&x[i]<=x[i-1]))throw std::runtime_error("Tone knots must increase and remain within 0–1");}
            if(p.contains("tone_bezier") && p["tone_bezier"].is_array()){auto bezier=p["tone_bezier"];if(bezier.size()==x.size()-1){std::vector<double> bx,by;for(size_t i=0;i+1<x.size();i++){auto c=arr(bezier[i]);if(c.size()!=4)throw std::runtime_error("Invalid Bezier curve");for(int j=0;j<64;j++){double t=j/64.,u=1-t;bx.push_back(u*u*u*x[i]+3*u*u*t*(x[i]+(x[i+1]-x[i])*c[0])+3*u*t*t*(x[i]+(x[i+1]-x[i])*c[2])+t*t*t*x[i+1]);by.push_back(u*u*u*y[i]+3*u*u*t*c[1]+3*u*t*t*c[3]+t*t*t*y[i+1]);}}bx.push_back(x.back());by.push_back(y.back());x=bx;y=by;}}
            std::vector<RGB> coeff;for(const auto& row : p["color_coefficients"]){auto v=arr(row);if(v.size()!=3)throw std::runtime_error("Invalid RGB matrix");coeff.push_back({v[0],v[1],v[2]});}if(coeff.size()!=13)throw std::runtime_error("Invalid RGB matrix");
            float tone=num(p,"tone_strength",1),strength=num(p,"color_strength",1),limit=num(p,"residual_limit",.18);auto hue=arr(dict(p,"chroma_refinement").value("hue_gains",json::array()));
            rows(src->h,[&](int j){for(int i=0;i<src->w;i++){size_t n=size_t(j)*src->w+i;auto a=src->pixels[n];float l=lum(a),target=std::max(0.f,l+(interp(x,y,l)-l)*tone);auto b=gam(mul(a,l>1e-7?target/l:0));l=lum(b);float r=b.r-l,g=b.g-l,bl=b.b-l;float f[13]={1,l,l*l,r,g,bl,r*l,g*l,bl*l,r*r,g*g,bl*bl,r*bl};RGB d{};for(int k=0;k<13;k++){d.r+=f[k]*coeff[k].r;d.g+=f[k]*coeff[k].g;d.b+=f[k]*coeff[k].b;}b={clip(b.r+clip(d.r*strength,-limit,limit)),clip(b.g+clip(d.g*strength,-limit,limit)),clip(b.b+clip(d.b*strength,-limit,limit))};if(!hue.empty()){auto z=lab(b);float c=hypotf(z.g,z.b),gain=1+(hueValue(hue,atan2f(z.b,z.g))-1)*clip((c-.012f)/.035f);z.g*=gain;z.b*=gain;b=unlab(z);}o->pixels[n]=b;}});
        }else{
            auto l=dict(p,"live_light"),s=dict(p,"slider_approximation"),h=dict(p,"hue_adjustments"),d=dict(p,"detail_options");
            float ev=exp2(num(l,"exposure")),wr=exp2(num(l,"warmth")*.45),wg=exp2(-num(l,"tint")*.35),wb=exp2(-num(l,"warmth")*.45),shadow=num(l,"shadows"),highlight=num(l,"highlights"),contrast=1+num(l,"contrast"),sat=num(s,"saturation_response")*.16,vib=num(s,"vibrance_response")*.26,detail=num(d,"sharpen")-num(d,"smooth");
            auto hs=arr(h.value("saturation",json::array())),hl=arr(h.value("luminance",json::array())),hr=arr(h.value("shift",json::array()));bool hues=any(hs)||any(hl)||any(hr);
            rows(src->h,[&](int j){for(int i=0;i<src->w;i++){size_t n=size_t(j)*src->w+i;auto a=mul(lin(src->pixels[n]),ev);a={a.r*wr,a.g*wg,a.b*wb};float lum0=lum(a),x=clip(lum0),target=lum0*exp2f(shadow*powf(1-x,3)+highlight*x*x);target=.18f*powf(std::max(target/.18f,1e-7f),contrast);auto b=gam(mul(a,lum0>1e-7?target/lum0:0));if(sat||vib){auto z=lab(b);float c=hypotf(z.g,z.b),factor=1+clip(c/.018f)*(sat+vib*clip(1-c/.20f));z.g*=factor;z.b*=factor;b=unlab(z);}if(hues){auto z=lab(b);float c=hypotf(z.g,z.b),angle=atan2f(z.b,z.g),gate=clip(c/.035f);c*=std::max(0.f,1+gate*hueValue(hs,angle));z.r=clip(z.r+gate*hueValue(hl,angle));angle+=gate*hueValue(hr,angle)*M_PI/180;z.g=c*cosf(angle);z.b=c*sinf(angle);b=unlab(z);}o->pixels[n]=b;}});
            if(detail){auto smooth=std::make_unique<PLImage>(o->w,o->h);auto sm=smooth.get();rows(o->h,[&](int y){for(int x=0;x<o->w;x++){size_t n=size_t(y)*o->w+x;auto v=o->pixels[n],a=o->pixels[size_t(std::max(0,y-1))*o->w+x],b=o->pixels[size_t(std::min(o->h-1,y+1))*o->w+x],c=o->pixels[size_t(y)*o->w+std::max(0,x-1)],d=o->pixels[size_t(y)*o->w+std::min(o->w-1,x+1)];sm->pixels[n]={clip(v.r+detail*(v.r-(a.r+b.r+c.r+d.r+4*v.r)/8)),clip(v.g+detail*(v.g-(a.g+b.g+c.g+d.g+4*v.g)/8)),clip(v.b+detail*(v.b-(a.b+b.b+c.b+d.b+4*v.b)/8))};}});out=std::move(smooth);}
        }return out.release();
}
#ifdef SSS_LIGHT
// For the production identity baseline, fuse the two transfer round-trips
// with creative light and OKLab. Keep the near-black gate and clipping.
static bool canFuse(const json& p,bool gpu){
    auto d=dict(p,"detail_options"),h=dict(p,"hue_adjustments"),l=dict(p,"live_light"),s=dict(p,"slider_approximation");
    if((!gpu&&(num(d,"sharpen")!=0||num(d,"smooth")!=0))||any(arr(h.value("saturation",json::array())))||any(arr(h.value("luminance",json::array())))||any(arr(h.value("shift",json::array()))))return false;
    for(auto k:{"exposure","warmth","tint","shadows","highlights","contrast"})if(!std::isfinite(num(l,k))||fabs(num(l,k))>3)return false;
    return num(l,"contrast")>-.95&&std::isfinite(num(s,"saturation_response"))&&std::isfinite(num(s,"vibrance_response"));
}
static LightStyle makeStyle(const json& p,std::vector<float>& map){
    auto l=dict(p,"live_light"),s=dict(p,"slider_approximation");
    LightStyle style{};
    style.params.ev=exp2(num(l,"exposure"));
    style.params.wr=exp2(num(l,"warmth")*.45);
    style.params.wg=exp2(-num(l,"tint")*.35);
    style.params.wb=exp2(-num(l,"warmth")*.45);
    style.params.shadow=num(l,"shadows");style.params.highlight=num(l,"highlights");
    style.params.contrast=1+num(l,"contrast");
    style.params.sat=num(s,"saturation_response")*.16;style.params.vib=num(s,"vibrance_response")*.26;
    style.params.hi=std::max(1.f,lum({style.params.ev*style.params.wr,style.params.ev*style.params.wg,style.params.ev*style.params.wb}));
    style.params.scale=style.toneSize/(style.params.hi-style.lo);
    map.resize(style.toneSize+1);
    for(int i=0;i<=style.toneSize;i++)map[i]=style.ratio(style.lo+(style.params.hi-style.lo)*i/style.toneSize);
    style.tone=map.data();style.gamma=transferTables().gamma.data();
    return style;
}
static void fusedStyle(PLImage* image,const LightStyle& style){
    rows(image->h,[&](int y){for(int x=0;x<image->w;x++){
        auto& pixel=image->pixels[size_t(y)*image->w+x];
        pixel=style.apply(pixel);
    }});
}
#endif
struct JPEGError{jpeg_error_mgr mgr;jmp_buf jump;char message[JMSG_LENGTH_MAX];};
static void jpegErr(j_common_ptr c){auto e=(JPEGError*)c->err;(*c->err->format_message)(c,e->message);longjmp(e->jump,1);}
static std::vector<uint8_t> jpeg(int w,int h,const RGB *pixels,uint8_t *packed,const json& ex,const void *icc,size_t iccN,const void *metadata,size_t metadataN){
    jpeg_compress_struct c{};JPEGError err{};c.err=jpeg_std_error(&err.mgr);err.mgr.error_exit=jpegErr;unsigned char *buffer=nullptr;unsigned long n=0;std::vector<uint8_t> row(w*3);
    if(setjmp(err.jump)){jpeg_destroy_compress(&c);free(buffer);throw std::runtime_error(err.message);}
    jpeg_create_compress(&c);jpeg_mem_dest(&c,&buffer,&n);c.image_width=w;c.image_height=h;c.input_components=3;c.in_color_space=JCS_RGB;jpeg_set_defaults(&c);int subs=num(ex,"jpeg_subsampling",2);c.comp_info[0].h_samp_factor=subs?2:1;c.comp_info[0].v_samp_factor=subs==2?2:1;c.comp_info[1].h_samp_factor=c.comp_info[1].v_samp_factor=c.comp_info[2].h_samp_factor=c.comp_info[2].v_samp_factor=1;
    jpeg_set_quality(&c,num(ex,"jpeg_quality",40),TRUE);c.optimize_coding=num(ex,"jpeg_optimize",1);if(num(ex,"jpeg_progressive"))jpeg_simple_progression(&c);jpeg_start_compress(&c,TRUE);
    if(icc&&iccN)jpeg_write_icc_profile(&c,(const JOCTET*)icc,(unsigned int)iccN);
    if(metadata&&metadataN&&metadataN<65534)jpeg_write_marker(&c,JPEG_APP0+1,(const JOCTET*)metadata,(unsigned int)metadataN);
    while(c.next_scanline<c.image_height){
        if(packed){
            JSAMPROW scan=packed+size_t(c.next_scanline)*w*3;
            jpeg_write_scanlines(&c,&scan,1);
            continue;
        }
        auto src=pixels+size_t(c.next_scanline)*w;for(int x=0;x<w;x++){row[x*3]=lrintf(clip(src[x].r)*255);row[x*3+1]=lrintf(clip(src[x].g)*255);row[x*3+2]=lrintf(clip(src[x].b)*255);}JSAMPROW ptr=row.data();jpeg_write_scanlines(&c,&ptr,1);}
    jpeg_finish_compress(&c);std::vector<uint8_t> out(buffer,buffer+n);jpeg_destroy_compress(&c);free(buffer);return out;
}
#ifndef SSS_LIGHT
static void checkHDR(uhdr_error_info_t e){if(e.error_code!=UHDR_CODEC_OK)throw std::runtime_error(e.has_detail?e.detail:"Ultra HDR encode error");}
static std::vector<uint8_t> hdr(const PLImage *raw,const PLImage *p,const json& preset,const std::vector<uint8_t>& base){
    auto h=dict(preset,"hdr_options");float cap=num(h,"headroom",4),scale=num(h,"scene_scale",4),threshold=num(h,"threshold",.65),transition=num(h,"transition",.35),strength=num(preset,"hdr_strength",1);
    std::vector<uint8_t> sdr(p->pixels.size()*4);std::vector<_Float16> hdr(p->pixels.size()*4);auto s=sdr.data();auto t=hdr.data();
    rows(p->h,[&](int y){for(int x=0;x<p->w;x++){size_t i=size_t(y)*p->w+x;auto v=p->pixels[i],l=lin(v);float light=lum(l),scene=lum(raw->pixels[i])*scale,w=clip((scene-threshold)/std::max(transition,1e-6f));w=w*w*(3-2*w);float gain=clip((light+strength*w*std::max(scene-light,0.f))/std::max(light,1e-5f),1,cap);s[i*4]=lrintf(v.r*255);s[i*4+1]=lrintf(v.g*255);s[i*4+2]=lrintf(v.b*255);s[i*4+3]=255;t[i*4]=static_cast<_Float16>(clip(l.r*gain,0,cap));t[i*4+1]=static_cast<_Float16>(clip(l.g*gain,0,cap));t[i*4+2]=static_cast<_Float16>(clip(l.b*gain,0,cap));t[i*4+3]=1;}});
    std::unique_ptr<uhdr_codec_private_t,decltype(&uhdr_release_encoder)> enc(uhdr_create_encoder(),uhdr_release_encoder);auto e=enc.get();
    uhdr_raw_image_t a{};a.fmt=UHDR_IMG_FMT_64bppRGBAHalfFloat;a.cg=UHDR_CG_BT_709;a.ct=UHDR_CT_LINEAR;a.range=UHDR_CR_FULL_RANGE;a.w=p->w;a.h=p->h;a.planes[0]=t;a.stride[0]=p->w;checkHDR(uhdr_enc_set_raw_image(e,&a,UHDR_HDR_IMG));
    a.fmt=UHDR_IMG_FMT_32bppRGBA8888;a.ct=UHDR_CT_SRGB;a.planes[0]=s;checkHDR(uhdr_enc_set_raw_image(e,&a,UHDR_SDR_IMG));
    uhdr_compressed_image_t compressed{};compressed.data=(void*)base.data();compressed.data_sz=compressed.capacity=base.size();compressed.cg=UHDR_CG_BT_709;compressed.ct=UHDR_CT_SRGB;compressed.range=UHDR_CR_FULL_RANGE;checkHDR(uhdr_enc_set_compressed_image(e,&compressed,UHDR_SDR_IMG));
    checkHDR(uhdr_enc_set_quality(e,num(h,"map_quality",85),UHDR_GAIN_MAP_IMG));checkHDR(uhdr_enc_set_gainmap_scale_factor(e,num(h,"map_scale",4)));checkHDR(uhdr_enc_set_gainmap_gamma(e,num(h,"map_gamma",1)));checkHDR(uhdr_enc_set_using_multi_channel_gainmap(e,num(h,"multi_channel")));checkHDR(uhdr_enc_set_preset(e,(uhdr_enc_preset_t)(int)num(h,"encoder_preset",1)));checkHDR(uhdr_enc_set_target_display_peak_brightness(e,num(h,"display_nits",812)));
    if(h.contains("min_content_boost")||h.contains("max_content_boost"))checkHDR(uhdr_enc_set_min_max_content_boost(e,num(h,"min_content_boost",FLT_MIN),num(h,"max_content_boost",FLT_MAX)));
    checkHDR(uhdr_encode(e));auto result=uhdr_get_encoded_stream(e);if(!result||!is_uhdr_image(result->data,(int)result->data_sz))throw std::runtime_error("Encoded JPEG has no Ultra HDR gain map");auto d=(uint8_t*)result->data;return {d,d+result->data_sz};
}

#endif
static std::vector<uint8_t> readBytes(const fs::path& p){
    std::ifstream f(p,std::ios::binary);if(!f)throw std::runtime_error("Cannot read "+p.string());
    return {std::istreambuf_iterator<char>(f),std::istreambuf_iterator<char>()};
}
static void writeBytes(const fs::path& p,const std::vector<uint8_t>& data){
    std::ofstream f(p,std::ios::binary);f.write(reinterpret_cast<const char*>(data.data()),data.size());if(!f)throw std::runtime_error("Cannot write "+p.string());
}
static void writeJSON(const fs::path& p,const json& data){
    std::ofstream f(p);f<<data.dump(2)<<'\n';if(!f)throw std::runtime_error("Cannot write receipt");
}
static std::vector<uint8_t> srgbProfile(){
    std::unique_ptr<void,decltype(&cmsCloseProfile)> profile(cmsCreate_sRGBProfile(),cmsCloseProfile);
    if(!profile)throw std::runtime_error("Cannot create sRGB profile");
    cmsUInt32Number n=0;if(!cmsSaveProfileToMem(profile.get(),nullptr,&n))throw std::runtime_error("Cannot size ICC");
    std::vector<uint8_t> data(n);if(!cmsSaveProfileToMem(profile.get(),data.data(),&n))throw std::runtime_error("Cannot save ICC");return data;
}
static std::vector<std::string> metadataArgs(const fs::path& source,const fs::path& base){
    // ExifTool handles RAW capture metadata only; all image work is native.
    std::vector<std::string> args={"exiftool","-q","-q","-overwrite_original","-TagsFromFile",source.string(),"-EXIF:DateTimeOriginal","-EXIF:SubSecTimeOriginal","-EXIF:CreateDate","-EXIF:SubSecTimeDigitized","-EXIF:Make","-EXIF:Model","-EXIF:LensModel","-EXIF:FocalLength","-EXIF:FNumber","-EXIF:ExposureTime","-EXIF:ISO","-EXIF:ExposureCompensation","-GPS:all","-EXIF:Artist","-EXIF:Copyright","-Orientation#=1",base.string()};
    return args;
}
static void metadataOnce(std::vector<std::string> args){
    std::vector<char*> argv;for(auto& a:args)argv.push_back(a.data());argv.push_back(nullptr);
    extern char **environ; pid_t pid=0;
    if(posix_spawnp(&pid,argv[0],nullptr,nullptr,argv.data(),environ)!=0)throw std::runtime_error("ExifTool spawn failed");
    int status=0;if(waitpid(pid,&status,0)!=pid||!WIFEXITED(status)||WEXITSTATUS(status)!=0)throw std::runtime_error("ExifTool metadata copy failed");
}
#ifdef SSS_LIGHT
class ExifSession {
    int input=-1,output=-1;pid_t child=-1;unsigned serial=0;std::string pending;
    void send(const std::string& value){
        size_t off=0;while(off<value.size()){ssize_t n=::write(input,value.data()+off,value.size()-off);if(n<0&&errno==EINTR)continue;if(n<=0)throw std::runtime_error("ExifTool persistent write failed");off+=size_t(n);}
    }
public:
    ExifSession(){
        static std::mutex spawnLock;std::lock_guard<std::mutex> guard(spawnLock);
        int in[2]={-1,-1},out[2]={-1,-1};auto cleanup=[&]{for(int fd:{in[0],in[1],out[0],out[1]})if(fd>=0)close(fd);};
        if(pipe(in)||pipe(out)){cleanup();throw std::runtime_error("ExifTool pipe failed");}
        for(int fd:{in[0],in[1],out[0],out[1]})if(fcntl(fd,F_SETFD,FD_CLOEXEC)<0){cleanup();throw std::runtime_error("ExifTool pipe flags failed");}
        posix_spawn_file_actions_t acts;if(posix_spawn_file_actions_init(&acts)){cleanup();throw std::runtime_error("ExifTool actions failed");}
        posix_spawn_file_actions_adddup2(&acts,in[0],STDIN_FILENO);posix_spawn_file_actions_adddup2(&acts,out[1],STDOUT_FILENO);
        char name[]="exiftool",stay[]="-stay_open",yes[]="True",at[]="-@",dash[]="-";char* argv[]={name,stay,yes,at,dash,nullptr};
        extern char **environ;int err=posix_spawnp(&child,name,&acts,nullptr,argv,environ);posix_spawn_file_actions_destroy(&acts);
        if(err){cleanup();child=-1;throw std::runtime_error("ExifTool persistent spawn failed");}
        close(in[0]);close(out[1]);input=in[1];output=out[0];
    }
    ~ExifSession(){
        if(input>=0){try{send("-stay_open\nFalse\n");}catch(...){}close(input);}
        if(output>=0)close(output);
        if(child>0){int status=0;for(int i=0;i<20;i++){pid_t p=waitpid(child,&status,WNOHANG);if(p==child||p<0){child=-1;break;}usleep(50000);}if(child>0){kill(child,SIGTERM);waitpid(child,&status,0);}}
    }
    void apply(const std::vector<std::string>& args){
        std::string cmd;for(size_t i=1;i<args.size();i++){if(args[i].find_first_of("\r\n")!=std::string::npos)throw std::runtime_error("Unsupported newline in metadata pathname");cmd+=args[i]+"\n";}
        std::string id=std::to_string(++serial),ready="{ready"+id+"}";
        cmd+="-echo3\nSSS_STATUS_${status}\n-execute"+id+"\n";send(cmd);
        bool okay=false,seen=false;auto deadline=Clock::now()+std::chrono::seconds(60);
        while(Clock::now()<deadline){
            auto next=pending.find('\n');
            if(next!=std::string::npos){auto line=pending.substr(0,next);pending.erase(0,next+1);if(!line.empty()&&line.back()=='\r')line.pop_back();
                if(line.rfind("SSS_STATUS_",0)==0){seen=true;okay=line=="SSS_STATUS_0";}
                if(line==ready){if(!seen||!okay)throw std::runtime_error("ExifTool persistent metadata copy failed");return;}
                continue;
            }
            pollfd f{output,POLLIN,0};int n=poll(&f,1,1000);if(n<0&&errno==EINTR)continue;if(n<0)break;if(!n)continue;
            char buf[4096];ssize_t count=read(output,buf,sizeof(buf));if(count<=0)break;pending.append(buf,size_t(count));
        }
        throw std::runtime_error("ExifTool persistent response failed or timed out");
    }
};
#endif
static void metadata(const fs::path& source,const fs::path& base){
    auto args=metadataArgs(source,base);
#ifdef SSS_LIGHT
    if(persistentMetadata&&source.string().find_first_of("\r\n")==std::string::npos&&base.string().find_first_of("\r\n")==std::string::npos){
        static thread_local std::unique_ptr<ExifSession> session;
        try{if(!session)session=std::make_unique<ExifSession>();session->apply(args);return;}
        catch(...){session.reset();throw;}
    }
#endif
    metadataOnce(std::move(args));
}
static json exportOne(const fs::path& source,const fs::path& out,const json& preset){
    const auto start=Clock::now();
    auto ext=source.extension().string();std::transform(ext.begin(),ext.end(),ext.begin(),[](unsigned char c){return std::tolower(c);});
#ifdef SSS_LIGHT
    if(ext!=".cr3"&&ext!=".cr2"&&ext!=".dng")throw std::runtime_error("SSS Light accepts CR2/CR3/DNG only");
#else
    if(ext!=".cr3"&&ext!=".cr2")throw std::runtime_error("Linux pilot accepts CR2/CR3 only");
#endif
    if(preset.contains("crop")&&!preset["crop"].is_null()){
        const auto& c=preset["crop"];
        if(!c.is_object()||num(c,"x")!=0||num(c,"y")!=0||num(c,"width",1)!=1||num(c,"height",1)!=1||num(c,"angle")!=0||num(c,"quarter_turns")!=0)
            throw std::runtime_error("Linux pilot requires identity crop");
    }
    const auto& ex=dict(preset,"export_options");
    int edge=num(ex,"long_edge",3840),bw=num(ex,"target_width",edge),bh=num(ex,"target_height",edge);
    if(bw<2||bh<2||bw>16384||bh>16384)throw std::runtime_error("Invalid output dimensions");
    const auto format=preset.value("output_selection",std::string("jpeg_hdr"));
    if(format!="jpeg_hdr"&&format!="jpeg_sdr")throw std::runtime_error("Linux pilot supports JPEG SDR/Ultra HDR only");
    auto bytes=fs::file_size(source);auto modified=fs::last_write_time(source);
    json effective=preset,metering,timings=json::object();
#ifdef SSS_LIGHT
    if(format!="jpeg_sdr")throw std::runtime_error("SSS Light supports only SDR JPEG");
#endif
    auto rawOptions=dict(preset,"raw_options"),autoExposure=dict(preset,"auto_exposure");
    RawStages stages;
    auto bitmap=develop(source.c_str(),rawOptions,timings,stages);
    double scale=std::min({1.,double(bw)/bitmap.w,double(bh)/bitmap.h});
    int w=even(bitmap.w*scale,std::min(bitmap.w,bw)),h=even(bitmap.h*scale,std::min(bitmap.h,bh));
    std::unique_ptr<PLImage> raw,styled;
    std::shared_ptr<uint8_t> packed;
    std::vector<uint8_t> base;
    auto icc=srgbProfile();
#ifdef SSS_LIGHT
    // Only the neutral baseline can use the fused path.
    bool neutral=effective["tone_in"]==effective["tone_out"]&&!effective.contains("tone_bezier")&&arr(dict(effective,"chroma_refinement").value("hue_gains",json::array())).empty();
    auto knots=curveArray(effective["tone_in"]);
    neutral=neutral&&knots.size()>=2&&knots.front()==0&&knots.back()==1&&std::adjacent_find(knots.begin(),knots.end(),[](double a,double b){return !std::isfinite(a)||!std::isfinite(b)||a>=b;})==knots.end();
    auto coefficients=effective["color_coefficients"];
    neutral=neutral&&coefficients.is_array()&&coefficients.size()==13;
    for(auto& row:coefficients)neutral=neutral&&row.is_array()&&row.size()==3&&!any(arr(row));
    neutral=neutral&&!std::getenv("SSS_LIGHT_REFERENCE_BASELINE")&&std::isfinite(num(effective,"tone_strength",1))&&std::isfinite(num(effective,"color_strength",1))&&num(effective,"residual_limit",.18)>=0;
    // The creative meter replaces exposure with an EV bounded to ±2.
    if(!autoExposure.empty())effective["live_light"]["exposure"]=0;
    bool fused=neutral&&fusedKernel&&canFuse(effective,true);
    bool direct=bool(bitmap.owner);
    std::string encoder="libjpeg-turbo",jpegReason;
    if(jpegEncoder=="nvjpeg"&&(!fused||num(ex,"jpeg_progressive")))
        throw std::runtime_error("nvJPEG requires a fused preset and baseline JPEG");
    std::string selectedKernel="exact",engine="sss-light-cpu",fallback=gpuUnavailable;
    if(requireGpu()&&!fused)throw std::runtime_error(gpuName+" requires a fused-compatible preset");
    if(!stages.failure.empty())fallback=stages.failure;
#endif
    auto process=[&](GpuFrame *gpu){
        std::unique_ptr<PLImage> full;
        if(!gpu){
            auto convert=Clock::now();
            full=bitmap.linear();
            bitmap.release();
            timings["raw_bitmap_float_ms"]=timings["raw_bitmap_float_ms"].get<long>()+ms(convert);
        }
        if(!autoExposure.empty()){
            double target=num(autoExposure,"target",.0325),ceiling=num(autoExposure,"highlightCeiling",1.2);
            if(!std::isfinite(target)||!std::isfinite(ceiling)||target<.005||target>.25||ceiling<.8||ceiling>1.5||autoExposure.value("raw",true)||!autoExposure.value("creative",false))throw std::runtime_error("Invalid creative auto exposure recipe");
            auto meterStart=Clock::now();
            auto creativeMeter=meterExposure(full.get(),bitmap.w,bitmap.h,target,ceiling,gpu);
            effective["live_light"]["exposure"]=creativeMeter["ev"];
            metering={{"raw_ev",num(rawOptions,"raw_ev")},{"raw_auto_brightness",bool(num(rawOptions,"auto_bright"))},{"creative_ev",creativeMeter["ev"]},{"creative_median",creativeMeter["median"]},{"creative_peak",creativeMeter["peak"]},{"meter_ms",ms(meterStart)},{"raw_developments",1},{"target",target},{"highlightCeiling",ceiling}};
        }
        auto tick=Clock::now();
#ifdef SSS_GPU
        if(gpu){
            gpu->prepare(w,h);
            if(!fused){
                raw=std::make_unique<PLImage>(w,h);
                gpu->download(raw->pixels.data(),raw->pixels.size());
            }
        }else
#endif
        {
            raw.reset(resizeImage(full.get(),w,h));
            full.reset();
        }
        timings["resize_ms"]=ms(tick);tick=Clock::now();
#ifdef SSS_LIGHT
        if(fused && (gpu||canFuse(effective,false))){
            std::vector<float> map;
            auto adjustments=makeStyle(effective,map);
            timings["baseline_ms"]=0;
#ifdef SSS_GPU
            if(gpu){
                auto d=dict(effective,"detail_options");
                gpu->render(adjustments,num(d,"sharpen")-num(d,"smooth"));
                timings["creative_ms"]=ms(tick);
                tick=Clock::now();
#ifdef SSS_NVJPEG
                if(jpegEncoder!="cpu"&&!num(ex,"jpeg_progressive")){
                    try {
                        auto bytes=gpu->encode(num(ex,"jpeg_quality",40),num(ex,"jpeg_subsampling",2),num(ex,"jpeg_optimize",1));
                        // A single APP2 segment holds our compact sRGB ICC profile.
                        if(bytes.size()<4||bytes[0]!=255||bytes[1]!=216||icc.size()>65519)
                            throw GpuFailure("Invalid nvJPEG output or ICC size");
                        uint16_t n=uint16_t(icc.size()+16);
                        std::vector<uint8_t> marker={255,226,uint8_t(n>>8),uint8_t(n),'I','C','C','_','P','R','O','F','I','L','E',0,1,1};
                        marker.insert(marker.end(),icc.begin(),icc.end());
                        bytes.insert(bytes.begin()+2,marker.begin(),marker.end());
                        base=std::move(bytes);
                        encoder="nvjpeg";
                        timings["jpeg_ms"]=ms(tick);
                    }catch(const GpuFailure& e){
                        if(jpegEncoder=="nvjpeg")throw;
                        jpegReason=e.what();
                    }
                }else if(jpegEncoder=="auto")jpegReason="Progressive JPEG uses libjpeg-turbo";
#endif
                if(base.empty())packed=gpu->rgb8();
            }else
#endif
            {
                fusedStyle(raw.get(),adjustments);
                styled=std::move(raw);
                timings["creative_ms"]=ms(tick);
            }
            selectedKernel="fused";
        }
#endif
    };
#ifdef SSS_GPU
    if(!gpuDevice.empty()&&stages.failure.empty()){
        // One resident frame per process. RAW development and JPEG encoding
        // can overlap this section on other --jobs workers.
        auto waitStart=Clock::now();
        std::lock_guard<std::mutex> lock(deviceLock);
        timings[gpuName+"_wait_ms"]=ms(waitStart);
        try {
            auto upload=Clock::now();
            GpuFrame frame(bitmap.pixels(),bitmap.w,bitmap.h,bitmap.stride(),bitmap.curve());
            timings[gpuName+"_upload_ms"]=ms(upload);
            process(&frame);
            engine=fused?"sss-light-"+gpuName:"sss-light-hybrid";
            if(!fused)fallback="Exact style runs on CPU";
            stages.completed.push_back("rgb16_to_float");
            bitmap.release();
        }catch(const GpuFailure& e){
            if(requireGpu()||jpegEncoder=="nvjpeg")throw;
            raw.reset();
            fallback=e.what();
        }
    }
#endif
    // CPU path, including retry from untouched developed pixels on GPU failure.
    if(!styled&&!raw&&!packed&&base.empty()){
        process(nullptr);
#ifdef SSS_LIGHT
        if(!stages.completed.empty())engine="sss-light-hybrid";
#endif
    }
    // Release the GPU lock before an exact CPU style pass.
    if(!styled&&!packed&&base.empty()){
        std::unique_ptr<PLImage> tone;
        auto tick=Clock::now();
#ifdef SSS_LIGHT
        if(neutral){
            tone=std::make_unique<PLImage>(w,h);
            rows(h,[&](int y){for(int x=0;x<w;x++){size_t i=size_t(y)*w+x;auto p=raw->pixels[i];tone->pixels[i]=gam(lum(p)>1e-7f?p:RGB{});}});
        }else
#endif
        tone.reset(style(raw.get(),effective,0));
        timings["baseline_ms"]=ms(tick);tick=Clock::now();
#ifdef SSS_LIGHT
        raw.reset();
#endif
        styled.reset(style(tone.get(),effective,1));timings["creative_ms"]=ms(tick);
    }
#ifdef SSS_LIGHT
    if(jpegEncoder=="nvjpeg" && base.empty())throw std::runtime_error("nvJPEG unavailable after GPU fallback");
#endif
    auto development=ms(start)-(base.empty()?0:timings["jpeg_ms"].get<long>());
    fs::path folder=out/source.stem();if(!fs::create_directory(folder))throw std::runtime_error("Output stem already exists");
    auto tick=Clock::now();
    if(base.empty()){
        base=jpeg(w,h,styled?styled->pixels.data():nullptr,packed.get(),ex,icc.data(),icc.size(),nullptr,0);
        packed.reset();
        timings["jpeg_ms"]=ms(tick);
        tick=Clock::now();
    }
    fs::path scratch=folder/".base.jpg";writeBytes(scratch,base);metadata(source,scratch);
    timings["metadata_ms"]=ms(tick);
    if(fs::file_size(source)!=bytes||fs::last_write_time(source)!=modified)throw std::runtime_error("Source changed during export");
    fs::path file=folder/(source.stem().string()+".jpg");
#ifdef SSS_LIGHT
    fs::rename(scratch,file);auto resultSize=fs::file_size(file);
#else
    base=readBytes(scratch);auto result=format=="jpeg_hdr"?hdr(raw.get(),styled.get(),effective,base):base;
    fs::remove(scratch);if(fs::file_size(source)!=bytes||fs::last_write_time(source)!=modified)throw std::runtime_error("Source changed during export");writeBytes(file,result);auto resultSize=result.size();
#endif
    fs::create_directory(folder/".sss");fs::path side=folder/".sss"/(file.filename().string()+".sss.json");
    json receipt={{"source",source.filename().string()},{"selected_format",format},{"selected_bytes",resultSize},{"width",w},{"height",h},{"export_ms",ms(start)},{"raw_bytes",bytes}};
    if(!metering.is_null())receipt["auto_exposure"]=metering;
    receipt["stage_ms"]=timings;
#ifdef SSS_LIGHT
    receipt["engine"]=engine;
    receipt["gpu_raw_stages"]=stages.completed;
    receipt["raw_direct"]=direct;
    receipt["jpeg_encoder"]=encoder;
    if(!jpegReason.empty())receipt["jpeg_reason"]=jpegReason;
    if(engine!="sss-light-cpu")receipt["gpu_device"]=gpuDevice;
    if(gpuName!="metal"){
        receipt["cuda_raw_stages"]=stages.completed;
        if(engine!="sss-light-cpu")receipt["cuda_device"]=gpuDevice;
    }
    if(!fallback.empty())receipt["cpu_reason"]=fallback;
    receipt["kernel"]=selectedKernel;receipt["metadata_mode"]=persistentMetadata?"persistent":"per-file";receipt["input_buffer"]=bufferRaw&&bytes>0&&bytes<=256ull*1024*1024;
#endif
    writeJSON(side,{{"sss_version",SSS_VERSION},{"photo_lab_sidecar_version",recipeSchema},
                    {"processing_engine_version",processingEngine},{"source_file",source.filename().string()},{"source_path",source.string()},{"output_file",file.filename().string()},{"pipeline_preset",preset},{"export_result",receipt}});
    json report={{"file",file.string()},{"sidecar",side.string()},{"folder",folder.string()},{"sizes",{{format,resultSize}}},{"development_ms",development},{"export_ms",ms(start)},{"original_bytes",bytes},{"target_width",w},{"target_height",h},{"engine","sss-linux-cpu"}};
    if(!metering.is_null())report["auto_exposure"]=metering;
    report["stage_ms"]=timings;
#ifdef SSS_LIGHT
    for(auto key:{"engine","gpu_device","gpu_raw_stages","raw_direct","jpeg_encoder","jpeg_reason","cuda_device","cuda_raw_stages","cpu_reason","kernel","metadata_mode","input_buffer"})
        if(receipt.contains(key))report[key]=receipt[key];
#endif
    return report;
}
int main(int argc,char** argv){
    try{
        fs::path presetPath,out;std::vector<fs::path> sources;int threads=4,jobs=1;bool continueOnError=false;
        for(int i=1;i<argc;i++){
            std::string a=argv[i];
            if(a=="--help"){
#ifdef SSS_LIGHT
                std::cout<<"Usage: sss-light-cli [--preset JSON] --source RAW [RAW ...] --out NEW_DIRECTORY [--threads 1-16] [--jobs 1-12] [--continue-on-error]\nLinux pilot / macOS: CR2/CR3/DNG, SDR JPEG only, identity crop. [--backend auto (default)|cpu|cuda|metal] [--jpeg-encoder auto (default)|cpu|nvjpeg] [--kernel exact|fused (default)] [--metadata-process persistent (default)|per-file] [--input-buffer (default)|--input-file]\n";
#else
                std::cout<<"Usage: sss-cli [--preset JSON] --source RAW [RAW ...] --out NEW_DIRECTORY [--threads 1-16] [--jobs 1-12] [--continue-on-error]\nLinux pilot: CR2/CR3, JPEG SDR/Ultra HDR, identity crop only.\n";
#endif
                return 0;}
#ifdef SSS_LIGHT
            if(a=="--jpeg-encoder"){
                if(++i==argc)throw std::runtime_error("Missing JPEG encoder");
                jpegEncoder=argv[i];
                if(jpegEncoder!="auto"&&jpegEncoder!="cpu"&&jpegEncoder!="nvjpeg")throw std::runtime_error("Invalid JPEG encoder");
                continue;
            }
            if(a=="--backend"){
                if(++i==argc)throw std::runtime_error("Missing backend");
                backend=argv[i];
                if(backend!="auto"&&backend!="cpu"&&!requireGpu())throw std::runtime_error("Invalid backend");
                continue;
            }
            if(a=="--input-buffer"||a=="--input-file"){bufferRaw=a=="--input-buffer";continue;}
            if(a=="--kernel"||a=="--metadata-process"){
                if(++i==argc)throw std::runtime_error("Missing argument");std::string value=argv[i];
                if(a=="--kernel"){if(value!="exact"&&value!="fused")throw std::runtime_error("Invalid kernel");fusedKernel=value=="fused";}
                else{if(value!="persistent"&&value!="per-file")throw std::runtime_error("Invalid metadata process");persistentMetadata=value=="persistent";}
                continue;
            }
#endif
            if(a=="--preset"||a=="--out"||a=="--threads"||a=="--jobs"){if(++i==argc)throw std::runtime_error("Missing argument");if(a=="--preset")presetPath=argv[i];else if(a=="--out")out=argv[i];else if(a=="--threads")threads=std::stoi(argv[i]);else jobs=std::stoi(argv[i]);}
            else if(a=="--continue-on-error")continueOnError=true;
            else if(a=="--source"){while(i+1<argc&&std::string(argv[i+1]).rfind("--",0)!=0)sources.emplace_back(argv[++i]);}
            else throw std::runtime_error("Unknown argument "+a);
        }
        if(out.empty()||sources.empty()||threads<1||threads>16||jobs<1||jobs>12||jobs*threads>std::max(1,omp_get_num_procs()))throw std::runtime_error("Missing/invalid arguments; use --help");
        auto readPreset=[](const fs::path& path){
            std::ifstream f(path);if(!f)throw std::runtime_error("Cannot read preset: "+path.string());
            json doc;f>>doc;
            if(doc.contains("photo_lab_sidecar_version") && doc["photo_lab_sidecar_version"]!=recipeSchema)
                throw std::runtime_error("Unsupported Studio recipe version");
            if(doc.contains("processing_engine_version") && doc["processing_engine_version"]!=processingEngine)
                throw std::runtime_error("Unsupported Studio processing engine version");
            return doc.contains("pipeline_preset")?doc["pipeline_preset"]:doc;
        };
        std::vector<json> presets;
        for(const auto& source:sources)
            presets.push_back(readPreset(presetPath.empty()?fs::absolute(source).parent_path()/".sss"/"default.sss.json":presetPath));
        std::set<std::string> stems;
        for(const auto& source:sources){
            std::string stem=source.stem().string();std::transform(stem.begin(),stem.end(),stem.begin(),[](unsigned char c){return std::tolower(c);});
            if(!fs::is_regular_file(source)||!stems.insert(stem).second)throw std::runtime_error("Missing source or duplicate source stem");
        }
        // Conservative per-export memory allowance, with room for the OS.
        // WSL exposes the VM's available memory here, not Windows' total.
        std::ifstream mem("/proc/meminfo");
        std::string line;uint64_t available=0;
        while(std::getline(mem,line)){if(line.rfind("MemAvailable:",0)==0){available=std::stoull(line.substr(13))*1024;break;}}
        uint64_t perJob=1536ull*1024*1024;
#ifdef SSS_LIGHT
        if(bufferRaw)perJob+=256ull*1024*1024;
#endif
        if(available&&uint64_t(std::min(jobs,int(sources.size())))*perJob+2ull*1024*1024*1024>available)
            throw std::runtime_error("Requested concurrency exceeds available memory budget");
#ifdef SSS_LIGHT
        selectBackend();
        signal(SIGPIPE,SIG_IGN);
#endif
        omp_set_dynamic(0);omp_set_num_threads(threads);
        if(fs::exists(out)||!fs::create_directories(out))throw std::runtime_error("Output directory already exists");
        if(jobs==1&&!continueOnError){
            for(size_t i=0;i<sources.size();++i)std::cout<<exportOne(fs::absolute(sources[i]),fs::absolute(out),presets[i]).dump()<<std::endl;
            return 0;
        }
        std::atomic<size_t> next{0};std::vector<json> results(sources.size());std::vector<std::thread> pool;
        for(int worker=0;worker<std::min(jobs,int(sources.size()));worker++)pool.emplace_back([&]{
            omp_set_dynamic(0);omp_set_num_threads(threads);
            while(true){
                size_t i=next.fetch_add(1);if(i>=sources.size())break;
                try{results[i]=exportOne(fs::absolute(sources[i]),fs::absolute(out),presets[i]);}
                catch(const std::exception& e){
                    results[i]={{"source_file",sources[i].filename().string()},{"error",e.what()}};
#ifdef SSS_LIGHT
                    results[i]["engine"]="sss-light";
                    results[i]["requested_backend"]=backend;
#else
                    results[i]["engine"]="sss-linux-cpu";
#endif
                }
            }
        });
        for(auto& worker:pool)worker.join();
        bool failed=false;for(auto& r:results){if(r.contains("error"))failed=true;std::cout<<r.dump()<<std::endl;}
        return failed&&!continueOnError?1:0;
    }catch(const std::exception& e){std::cerr<<"sss-cli: "<<e.what()<<'\n';return 1;}
}
