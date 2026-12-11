#import <Foundation/Foundation.h>
#include "NativeImage.h"
#include <libraw/libraw.h>
#include <jpeglib.h>
#include <libheif/heif.h>
#include "ultrahdr_api.h"
#include <algorithm>
#include <cmath>
#include <vector>
#include <string>
#include <memory>
#include <stdexcept>
#include <setjmp.h>
#include <dispatch/dispatch.h>
#include "NativeMetal.h"
#include <thread>
#include <dlfcn.h>

struct RGB { float r,g,b; };
struct PLImage { int w,h; PixelStorage<RGB> pixels; PLImage(int w,int h):w(w),h(h),pixels(size_t(w)*h){} };
static thread_local std::string lastError;
extern "C" const char *pl_error(){return lastError.c_str();}
extern "C" int pl_metal_available(){return metal().available();}
extern "C" unsigned long long pl_metal_dispatch_count(){return metalDispatches.load();}
extern "C" void pl_set_cpu_only(int enabled){cpuOnly=enabled!=0;}
extern "C" void pl_set_cpu_budget(int threads){cpuBudget=threads;}
extern "C" void pl_release(PLImage *p){delete p;}
extern "C" void pl_free_bytes(PLBytes b){free(b.data);}
extern "C" int pl_width(const PLImage *p){return p?p->w:0;}
extern "C" int pl_height(const PLImage *p){return p?p->h:0;}
static PLBytes bytes(const void *p,size_t n){void *d=malloc(n);if(!d)throw std::bad_alloc();memcpy(d,p,n);return {d,n};}
static NSDictionary *json(const char *s){if(!s)return @{}; NSData *d=[NSData dataWithBytes:s length:strlen(s)];id o=[NSJSONSerialization JSONObjectWithData:d options:0 error:nil];if(![o isKindOfClass:[NSDictionary class]])throw std::runtime_error("Invalid settings JSON");return o;}
static double num(NSDictionary *d,NSString *k,double def=0){id x=d[k];return [x respondsToSelector:@selector(doubleValue)]?[x doubleValue]:def;}
static NSString *str(NSDictionary *d,NSString *k,NSString *def){id x=d[k];return [x isKindOfClass:[NSString class]]?x:def;}
static NSDictionary *dict(NSDictionary *d,NSString *k){id x=d[k];return [x isKindOfClass:[NSDictionary class]]?x:@{};}
static std::vector<float> arr(id v){std::vector<float> a;if([v isKindOfClass:[NSArray class]])for(id x in v)a.push_back([x floatValue]);return a;}
static void checkRaw(int r){if(r!=LIBRAW_SUCCESS)throw std::runtime_error(libraw_strerror(r));}
static float clip(float v,float lo=0,float hi=1){return std::clamp(v,lo,hi);}
static float lum(RGB v){return .2126f*v.r+.7152f*v.g+.0722f*v.b;}
// Meter the linear RGB developed RAW, before baseline or creative edits.
// A bounded grid is enough for stable scene percentiles, even at full size.
extern "C" int pl_auto_exposure(const PLImage *image,double *ev,double *median,double *peak) {
    try {
        if(!image||!ev||!median||!peak||image->w<1||image->h<1)throw std::runtime_error("Missing RAW exposure sample");
        std::vector<float> luma,bright;
        size_t count=size_t(image->w)*image->h;
        int step=std::max(1,int(std::ceil(std::sqrt(double(count)/65536.0))));
        for(int y=step/2;y<image->h;y+=step)for(int x=step/2;x<image->w;x+=step){
            auto rgb=image->pixels[size_t(y)*image->w+x];
            if(!std::isfinite(rgb.r)||!std::isfinite(rgb.g)||!std::isfinite(rgb.b))continue;
            luma.push_back(clip(lum(rgb)));
            bright.push_back(clip(std::max({rgb.r,rgb.g,rgb.b})));
        }
        if(luma.empty())throw std::runtime_error("RAW exposure sample has no finite pixels");
        auto percentile=[](std::vector<float>& v,double q) {
            size_t i=std::min(v.size()-1,size_t(std::ceil(q*v.size()))-1);
            std::nth_element(v.begin(),v.begin()+i,v.end());return double(v[i]);
        };
        *median=percentile(luma,.50);
        *peak=percentile(bright,.99);
        // Mid-gray target, at most ±2 EV; constrain boost by the 99th
        // percentile of the brightest channel to limit highlight clipping.
        // A virtually black frame has no useful exposure cue.
        if(*peak<.005){*ev=0;return 1;}
        double target=std::log2(.18/std::max(*median,.001));
        double ceiling=std::log2(.98/std::max(*peak,.001));
        *ev=std::round(std::clamp(std::min(target,ceiling),-2.0,2.0)*100.0)/100.0;
        return 1;
    }catch(const std::exception&e){lastError=e.what();return 0;}
}
static RGB mul(RGB v,float f){return {v.r*f,v.g*f,v.b*f};}
static float gamma(float x){x=clip(x);return x<=.0031308f?12.92f*x:1.055f*powf(x,1.f/2.4f)-.055f;}
static float linear(float x){return x<=.04045f?x/12.92f:powf((x+.055f)/1.055f,2.4f);}
static RGB gam(RGB v){return {gamma(v.r),gamma(v.g),gamma(v.b)};}
static RGB lin(RGB v){return {linear(v.r),linear(v.g),linear(v.b)};}
static RGB lab(RGB v){v=lin(v);float l=cbrtf(.4122214708f*v.r+.5363325363f*v.g+.0514459929f*v.b),m=cbrtf(.2119034982f*v.r+.6806995451f*v.g+.1073969566f*v.b),s=cbrtf(.0883024619f*v.r+.2817188376f*v.g+.6299787005f*v.b);return {.2104542553f*l+.7936177850f*m-.0040720468f*s,1.9779984951f*l-2.4285922050f*m+.4505937099f*s,.0259040371f*l+.7827717662f*m-.8086757660f*s};}
static RGB unlab(RGB v){float l=v.r+.3963377774f*v.g+.2158037573f*v.b,m=v.r-.1055613458f*v.g-.0638541728f*v.b,s=v.r-.0894841775f*v.g-1.2914855480f*v.b;l=l*l*l;m=m*m*m;s=s*s*s;return gam({4.0767416621f*l-3.3077115913f*m+.2309699292f*s,-1.2684380046f*l+2.6097574011f*m-.3413193965f*s,-.0041960863f*l-.7034186147f*m+1.7076147010f*s});}
static float interp(const std::vector<double>& a,const std::vector<double>& b,double x){if(x<=a.front())return b.front();if(x>=a.back())return b.back();auto it=std::upper_bound(a.begin(),a.end(),x);size_t i=it-a.begin()-1;return b[i]+(b[i+1]-b[i])*(x-a[i])/(a[i+1]-a[i]);}
static float hueValue(const std::vector<float>& v,float angle){if(v.empty())return 0;float pos=(angle<0?angle+2*M_PI:angle)*v.size()/(2*M_PI);int i=int(pos)%v.size();float f=pos-floorf(pos);return v[i]*(1-f)+v[(i+1)%v.size()]*f;}
static std::vector<double> curveArray(id v){std::vector<double> a;if([v isKindOfClass:[NSArray class]])for(id x in v)a.push_back([x doubleValue]);return a;}
static bool any(const std::vector<float>& v){return std::any_of(v.begin(),v.end(),[](float x){return x!=0;});}
static int cpuThreads(){
    int cores=std::max(1u,std::thread::hardware_concurrency());
    return std::clamp(cpuBudget>0?cpuBudget:(backgroundQoS()?std::max(1,cores/2):cores),1,cores);
}
static void rows(int h,void (^f)(int)){
    int workers=std::min(h,cpuThreads());
    if(workers<=1){for(int y=0;y<h;y++)f(y);return;}
    dispatch_apply(workers,dispatch_get_global_queue(backgroundQoS()?QOS_CLASS_UTILITY:QOS_CLASS_USER_INITIATED,0),^(size_t i){
        for(int y=int(i)*h/workers;y<int(i+1)*h/workers;y++)f(y);
    });
}
static void configureLibRawThreads(){
    // LibRaw is OpenMP-enabled in the bundled Homebrew build. Its OpenMP
    // control variable is local to this calling thread, not process-global.
    using SetThreads=void(*)(int);
    static auto setThreads=(SetThreads)dlsym(RTLD_DEFAULT,"omp_set_num_threads");
    if(setThreads)setThreads(cpuThreads());
}
static int even(double n,int cap){return std::max(2,std::min(int(2*nearbyint(n/2)),cap/2*2));}
// Separable Lanczos-3 with antialiasing for downsampling.
struct Weight{int index;float w;};
static std::vector<std::vector<Weight>> weights(int a,int b){
    std::vector<std::vector<Weight>> map(b);double scale=double(a)/b,filter=std::max(1.,scale);
    auto sinc=[](double x){return fabs(x)<1e-9?1.:sin(M_PI*x)/(M_PI*x);};
    for(int j=0;j<b;j++){double center=(j+.5)*scale-.5,sum=0;for(int i=std::max(0,int(ceil(center-3*filter)));i<=std::min(a-1,int(floor(center+3*filter)));i++){double x=(i-center)/filter,v=sinc(x)*sinc(x/3);map[j].push_back({i,float(v)});sum+=v;}for(auto &w:map[j])w.w/=sum;}return map;
}
static bool metalResize(const PLImage *src,PLImage *dst,const std::vector<std::vector<Weight>>& map,bool vertical) {
    auto a=src->pixels.buffer(),b=dst->pixels.buffer();if(!a||!b||cpuOnly)return false;
    std::vector<uint32_t> offsets{0};std::vector<Weight> flat;
    for(auto &row:map){flat.insert(flat.end(),row.begin(),row.end());offsets.push_back((uint32_t)flat.size());}
    auto o=inputBuffer(offsets.data(),offsets.size()*sizeof(uint32_t)),v=inputBuffer(flat.data(),flat.size()*sizeof(Weight));
    if(!o||!v)return false;
    struct {uint32_t srcW,dstW,dstH,vertical;} params{(uint32_t)src->w,(uint32_t)dst->w,(uint32_t)dst->h,(uint32_t)vertical};
    return metal().run(@"resizePass",dst->pixels.size(),^(id<MTLComputeCommandEncoder> e){
        [e setBuffer:a offset:0 atIndex:0];[e setBuffer:b offset:0 atIndex:1];[e setBuffer:o offset:0 atIndex:2];[e setBuffer:v offset:0 atIndex:3];[e setBytes:&params length:sizeof(params) atIndex:4];
    });
}
static PLImage *resizeImage(const PLImage *src,int w,int h){
    if(w==src->w&&h==src->h)return new PLImage(*src);
    auto wx=weights(src->w,w),wy=weights(src->h,h);auto tmp=std::make_unique<PLImage>(w,src->h);auto out=std::make_unique<PLImage>(w,h);auto t=tmp.get();auto o=out.get();
    if(!metalResize(src,t,wx,false)) rows(src->h,^(int y){for(int x=0;x<w;x++){RGB v{};for(auto k:wx[x]){auto p=src->pixels[size_t(y)*src->w+k.index];v.r+=p.r*k.w;v.g+=p.g*k.w;v.b+=p.b*k.w;}t->pixels[size_t(y)*w+x]=v;}});
    if(!metalResize(t,o,wy,true)) rows(h,^(int y){for(int x=0;x<w;x++){RGB v{};for(auto k:wy[y]){auto p=t->pixels[size_t(k.index)*w+x];v.r+=p.r*k.w;v.g+=p.g*k.w;v.b+=p.b*k.w;}o->pixels[size_t(y)*w+x]={clip(v.r),clip(v.g),clip(v.b)};}});return out.release();
}
extern "C" PLImage *pl_resize(const PLImage *p,int w,int h){try{if(!p||w<2||h<2)throw std::runtime_error("Invalid dimensions");return resizeImage(p,w,h);}catch(const std::exception&e){lastError=e.what();return nullptr;}}
// Inverse-map the cropped, straightened output into the source pixels.
// Quarter turns swap the canvas axes; straighten zooms just enough to keep
// the entire crop inside the photograph (no black corners).
extern "C" PLImage *pl_crop_rotate(const PLImage *p,double x,double y,double cw,double ch,double angle,int turns,int w,int h){
    try{
        if(!p||w<2||h<2||!std::isfinite(x)||!std::isfinite(y)||!std::isfinite(cw)||!std::isfinite(ch)||!std::isfinite(angle)||
           x<0||y<0||cw<=0||ch<=0||x+cw>1.000001||y+ch>1.000001||std::abs(angle)>45||turns<0||turns>3)
            throw std::runtime_error("Invalid crop geometry");
        auto out=std::make_unique<PLImage>(w,h);auto o=out.get();
        double ow=turns%2?p->h:p->w,oh=turns%2?p->w:p->h;
        double radians=angle*M_PI/180.,c=std::abs(cos(radians)),s=std::abs(sin(radians));
        double scale=std::max({1.,c+s*oh/ow,c+s*ow/oh});
        double total=(angle+90.*turns)*M_PI/180.,ct=cos(total),st=sin(total);
        rows(h,^(int j){for(int i=0;i<w;i++){
            double dx=((x+(i+.5)*cw/w)-.5)*ow/scale,dy=((y+(j+.5)*ch/h)-.5)*oh/scale;
            double sx=std::clamp(ct*dx+st*dy+p->w*.5-.5,0.,double(p->w-1));
            double sy=std::clamp(-st*dx+ct*dy+p->h*.5-.5,0.,double(p->h-1));
            int x0=int(sx),y0=int(sy),x1=std::min(x0+1,p->w-1),y1=std::min(y0+1,p->h-1);
            float fx=sx-x0,fy=sy-y0;
            auto a=p->pixels[size_t(y0)*p->w+x0],b=p->pixels[size_t(y0)*p->w+x1],c=p->pixels[size_t(y1)*p->w+x0],d=p->pixels[size_t(y1)*p->w+x1];
            auto interp=[&](float A,float B,float C,float D){return (A+(B-A)*fx)*(1-fy)+(C+(D-C)*fx)*fy;};
            o->pixels[size_t(j)*w+i]={interp(a.r,b.r,c.r,d.r),interp(a.g,b.g,c.g,d.g),interp(a.b,b.b,c.b,d.b)};
        }});
        return out.release();
    }catch(const std::exception&e){lastError=e.what();return nullptr;}
}
// Already-developed, color-managed sRGB input is converted to the same
// linear working pixels as LibRaw output. RGBA rows are top-to-bottom.
extern "C" PLImage *pl_from_srgb8(const unsigned char *rgba,int w,int h){
    try{
        if(!rgba||w<2||h<2)throw std::runtime_error("Invalid JPEG dimensions");
        auto out=std::make_unique<PLImage>(w,h);auto o=out.get();
        rows(h,^(int y){for(int x=0;x<w;x++){
            size_t i=size_t(y)*w+x;auto p=rgba+i*4;
            o->pixels[i]={linear(p[0]/255.f),linear(p[1]/255.f),linear(p[2]/255.f)};
        }});
        return out.release();
    }catch(const std::exception&e){lastError=e.what();return nullptr;}
}
// Extended-linear source is stored divided by 64 so the existing bounded
// Lanczos/crop paths preserve HDR without clipping it to SDR white.
extern "C" PLImage *pl_from_linear_rgba(const float *rgba,int w,int h,float scale){
    try{
        if(!rgba||w<2||h<2||!std::isfinite(scale)||scale<=0)throw std::runtime_error("Invalid linear image");
        auto out=std::make_unique<PLImage>(w,h);auto o=out.get();
        rows(h,^(int y){for(int x=0;x<w;x++){
            size_t i=size_t(y)*w+x;auto p=rgba+i*4;
            auto value=[&](float v){return std::isfinite(v)?clip(v/scale):0.f;};
            o->pixels[i]={value(p[0]),value(p[1]),value(p[2])};
        }});
        return out.release();
    }catch(const std::exception&e){lastError=e.what();return nullptr;}
}
static PLImage *developImage(const char *path,const char *options,int edge,int *fw,int *fh,bool miniature){
    @autoreleasepool{try{
        configureLibRawThreads();NSDictionary *d=json(options);auto rawOwner=std::make_unique<LibRaw>();auto &raw=*rawOwner;checkRaw(raw.open_file(path));auto &p=raw.imgdata.params;
        NSString *wb=str(d,@"wb",@"camera");p.use_camera_wb=[wb isEqual:@"camera"];p.use_auto_wb=[wb isEqual:@"auto"];p.output_color=1;p.gamm[0]=1;p.gamm[1]=1;p.output_bps=16;p.no_auto_bright=!num(d,@"auto_bright");p.highlight=num(d,@"highlight_mode",2);p.fbdd_noiserd=num(d,@"fbdd");p.med_passes=num(d,@"median");p.threshold=num(d,@"noise");p.user_qual=num(d,@"demosaic",-1);p.adjust_maximum_thr=num(d,@"raw_maximum",.75);p.aber[0]=num(d,@"ca_red",1);p.aber[2]=num(d,@"ca_blue",1);p.exp_shift=exp2(num(d,@"raw_ev"));p.exp_correc=num(d,@"raw_ev")!=0;p.exp_preser=num(d,@"raw_preserve");
        auto sizes=raw.imgdata.sizes;
        // Half-size development is an approximation only for small
        // display-only miniatures. Restrict it to ordinary, even Bayer
        // geometry, where the full-size framing is unambiguous.
        if(miniature){
            auto &id=raw.imgdata.idata;
            if(edge<=0||edge>384||id.filters<1000||id.colors!=3||sizes.flip!=0||
               sizes.pixel_aspect!=1.0||sizes.width%2||sizes.height%2)return nullptr;
            p.half_size=1;
        }
        checkRaw(raw.unpack());checkRaw(raw.dcraw_process());int status=0;std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)> bitmap(raw.dcraw_make_mem_image(&status),LibRaw::dcraw_clear_mem);checkRaw(status);
        if(!bitmap||bitmap->type!=LIBRAW_IMAGE_BITMAP||bitmap->colors!=3||bitmap->bits!=16)throw std::runtime_error("Expected 16-bit RGB LibRaw image");
        int w=bitmap->width,h=bitmap->height,x=0,y=0;auto crop=sizes.raw_inset_crops[0];
        int divisor=miniature?2:1;
        if(miniature&&(w*2!=sizes.width||h*2!=sizes.height))return nullptr;
        if(sizes.flip==0&&crop.cwidth>0&&crop.cheight>0){
            int cx=int(crop.cleft)-sizes.left_margin,cy=int(crop.ctop)-sizes.top_margin;
            if(cx>=0&&cy>=0&&cx+crop.cwidth<=w*divisor&&cy+crop.cheight<=h*divisor){
                if(miniature&&(cx%2||cy%2||crop.cwidth%2||crop.cheight%2))return nullptr;
                x=cx/divisor;y=cy/divisor;w=crop.cwidth/divisor;h=crop.cheight/divisor;
            }
        }
        if(miniature&&std::max(w,h)<edge)return nullptr;
        *fw=w*divisor;*fh=h*divisor;auto src=std::make_unique<PLImage>(w,h);auto q=src.get();auto pixels=reinterpret_cast<const uint16_t*>(bitmap->data);int stride=bitmap->width;
        rows(h,^(int j){for(int i=0;i<w;i++){auto a=pixels+(size_t(j+y)*stride+i+x)*3;q->pixels[size_t(j)*w+i]={a[0]/65535.f,a[1]/65535.f,a[2]/65535.f};}});
        double scale=edge>0?std::min(1.,double(edge)/std::max(w,h)):1.;int nw=even(w*scale,w),nh=even(h*scale,h);if(nw==w&&nh==h)return src.release();return resizeImage(src.get(),nw,nh);
    }catch(const std::exception&e){lastError=e.what();return nullptr;}}
}
extern "C" PLImage *pl_develop(const char *path,const char *options,int edge,int *fw,int *fh){return developImage(path,options,edge,fw,fh,false);}
extern "C" PLImage *pl_develop_miniature(const char *path,const char *options,int edge,int *fw,int *fh){return developImage(path,options,edge,fw,fh,true);}
extern "C" PLBytes pl_thumbnail(const char *path){try{auto owner=std::make_unique<LibRaw>();auto &r=*owner;checkRaw(r.open_file(path));checkRaw(r.unpack_thumb());int err=0;std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)> im(r.dcraw_make_mem_thumb(&err),LibRaw::dcraw_clear_mem);checkRaw(err);if(!im||im->type!=LIBRAW_IMAGE_JPEG)return {};return bytes(im->data,im->data_size);}catch(const std::exception&e){lastError=e.what();return {};}}
extern "C" PLBytes pl_rgb8(const PLImage *p,int encode){
    try{
        size_t size=p->pixels.size()*3;
        std::unique_ptr<uint8_t,decltype(&free)> buffer(static_cast<uint8_t*>(malloc(size)),free);
        if(!buffer)throw std::bad_alloc();
        auto q=buffer.get();
        rows(p->h,^(int y){for(int x=0;x<p->w;x++){size_t i=size_t(y)*p->w+x;auto v=encode?gam(p->pixels[i]):p->pixels[i];q[3*i]=lrintf(clip(v.r)*255);q[3*i+1]=lrintf(clip(v.g)*255);q[3*i+2]=lrintf(clip(v.b)*255);}});
        return {buffer.release(),size};
    }catch(const std::exception&e){lastError=e.what();return {};}
}
static bool metalBaseline(const PLImage *src,PLImage *dst,const std::vector<double>& x,const std::vector<double>& y,const std::vector<RGB>& matrix,const std::vector<float>& hue,float tone,float strength,float limit) {
    auto a=src->pixels.buffer(),b=dst->pixels.buffer();if(!a||!b||cpuOnly)return false;
    struct Knot{float x,y;};std::vector<Knot> knots;
    for(size_t i=0;i<x.size();i++){
        float k=x[i];if(i&&k<=knots.back().x)return false; // Preserve double precision for unusually close knots.
        knots.push_back({k,(float)y[i]});
    }
    auto k=inputBuffer(knots.data(),knots.size()*sizeof(Knot)),c=inputBuffer(matrix.data(),matrix.size()*sizeof(RGB)),h=inputBuffer(hue.data(),hue.size()*sizeof(float));
    if(!k||!c||!h)return false;
    struct {uint32_t count,knots,hueCount;float tone,strength,limit;} p{(uint32_t)src->pixels.size(),(uint32_t)knots.size(),(uint32_t)hue.size(),tone,strength,limit};
    return metal().run(@"baseline",src->pixels.size(),^(id<MTLComputeCommandEncoder> e){
        [e setBuffer:a offset:0 atIndex:0];[e setBuffer:b offset:0 atIndex:1];[e setBuffer:k offset:0 atIndex:2];[e setBuffer:c offset:0 atIndex:3];[e setBuffer:h offset:0 atIndex:4];[e setBytes:&p length:sizeof(p) atIndex:5];
    });
}
struct GPUEditParams {uint32_t count,ns,nl,nr;float ev,wr,wg,wb,shadow,highlight,contrast,sat,vib;};
static bool metalEdit(const PLImage *src,PLImage *dst,GPUEditParams p,const std::vector<float>& hs,const std::vector<float>& hl,const std::vector<float>& hr) {
    auto a=src->pixels.buffer(),b=dst->pixels.buffer();if(!a||!b||cpuOnly)return false;
    auto s=inputBuffer(hs.data(),hs.size()*sizeof(float)),l=inputBuffer(hl.data(),hl.size()*sizeof(float)),r=inputBuffer(hr.data(),hr.size()*sizeof(float));
    if(!s||!l||!r)return false;
    return metal().run(@"edit",src->pixels.size(),^(id<MTLComputeCommandEncoder> e){
        [e setBuffer:a offset:0 atIndex:0];[e setBuffer:b offset:0 atIndex:1];[e setBuffer:s offset:0 atIndex:2];[e setBuffer:l offset:0 atIndex:3];[e setBuffer:r offset:0 atIndex:4];[e setBytes:&p length:sizeof(p) atIndex:5];
    });
}
static bool metalDetail(const PLImage *src,PLImage *dst,float amount) {
    auto a=src->pixels.buffer(),b=dst->pixels.buffer();if(!a||!b||cpuOnly)return false;
    struct {uint32_t w,h;float amount;} p{(uint32_t)src->w,(uint32_t)src->h,amount};
    return metal().run(@"detail",src->pixels.size(),^(id<MTLComputeCommandEncoder> e){[e setBuffer:a offset:0 atIndex:0];[e setBuffer:b offset:0 atIndex:1];[e setBytes:&p length:sizeof(p) atIndex:2];});
}
extern "C" PLImage *pl_style(const PLImage *src,const char *preset,int stage){
    @autoreleasepool{try{NSDictionary *p=json(preset);auto out=std::make_unique<PLImage>(src->w,src->h);auto o=out.get();
        if(stage==0){
            auto x=curveArray(p[@"tone_in"]),y=curveArray(p[@"tone_out"]);if(x.size()<2||x.size()!=y.size())throw std::runtime_error("Invalid tone curve");for(size_t i=0;i<x.size();i++){if(!std::isfinite(x[i])||!std::isfinite(y[i])||x[i]<0||x[i]>1||y[i]<0||y[i]>1||(i>0&&x[i]<=x[i-1]))throw std::runtime_error("Tone knots must increase and remain within 0–1");}
            if(NSArray *bezier=p[@"tone_bezier"]){if(bezier.count==x.size()-1){std::vector<double> bx,by;for(size_t i=0;i+1<x.size();i++){auto c=arr(bezier[i]);if(c.size()!=4)throw std::runtime_error("Invalid Bezier curve");for(int j=0;j<64;j++){double t=j/64.,u=1-t;bx.push_back(u*u*u*x[i]+3*u*u*t*(x[i]+(x[i+1]-x[i])*c[0])+3*u*t*t*(x[i]+(x[i+1]-x[i])*c[2])+t*t*t*x[i+1]);by.push_back(u*u*u*y[i]+3*u*u*t*c[1]+3*u*t*t*c[3]+t*t*t*y[i+1]);}}bx.push_back(x.back());by.push_back(y.back());x=bx;y=by;}}
            std::vector<RGB> coeff;for(id row in p[@"color_coefficients"]){auto v=arr(row);if(v.size()!=3)throw std::runtime_error("Invalid RGB matrix");coeff.push_back({v[0],v[1],v[2]});}if(coeff.size()!=13)throw std::runtime_error("Invalid RGB matrix");
            float tone=num(p,@"tone_strength",1),strength=num(p,@"color_strength",1),limit=num(p,@"residual_limit",.18);auto hue=arr(dict(p,@"chroma_refinement")[@"hue_gains"]);
            if(!metalBaseline(src,o,x,y,coeff,hue,tone,strength,limit)) rows(src->h,^(int j){for(int i=0;i<src->w;i++){size_t n=size_t(j)*src->w+i;auto a=src->pixels[n];float l=lum(a),target=std::max(0.f,l+(interp(x,y,l)-l)*tone);auto b=gam(mul(a,l>1e-7?target/l:0));l=lum(b);float r=b.r-l,g=b.g-l,bl=b.b-l;float f[13]={1,l,l*l,r,g,bl,r*l,g*l,bl*l,r*r,g*g,bl*bl,r*bl};RGB d{};for(int k=0;k<13;k++){d.r+=f[k]*coeff[k].r;d.g+=f[k]*coeff[k].g;d.b+=f[k]*coeff[k].b;}b={clip(b.r+clip(d.r*strength,-limit,limit)),clip(b.g+clip(d.g*strength,-limit,limit)),clip(b.b+clip(d.b*strength,-limit,limit))};if(!hue.empty()){auto z=lab(b);float c=hypotf(z.g,z.b),gain=1+(hueValue(hue,atan2f(z.b,z.g))-1)*clip((c-.012f)/.035f);z.g*=gain;z.b*=gain;b=unlab(z);}o->pixels[n]=b;}});
        }else{
            auto l=dict(p,@"live_light"),s=dict(p,@"slider_approximation"),h=dict(p,@"hue_adjustments"),d=dict(p,@"detail_options");
            float ev=exp2(num(l,@"exposure")),wr=exp2(num(l,@"warmth")*.45),wg=exp2(-num(l,@"tint")*.35),wb=exp2(-num(l,@"warmth")*.45),shadow=num(l,@"shadows"),highlight=num(l,@"highlights"),contrast=1+num(l,@"contrast"),sat=num(s,@"saturation_response")*.16,vib=num(s,@"vibrance_response")*.26,detail=num(d,@"sharpen")-num(d,@"smooth");
            auto hs=arr(h[@"saturation"]),hl=arr(h[@"luminance"]),hr=arr(h[@"shift"]);bool hues=any(hs)||any(hl)||any(hr);
            GPUEditParams params{(uint32_t)src->pixels.size(),hues?(uint32_t)hs.size():0,hues?(uint32_t)hl.size():0,hues?(uint32_t)hr.size():0,ev,wr,wg,wb,shadow,highlight,contrast,sat,vib};
            if(!metalEdit(src,o,params,hs,hl,hr)) rows(src->h,^(int j){for(int i=0;i<src->w;i++){size_t n=size_t(j)*src->w+i;auto a=mul(lin(src->pixels[n]),ev);a={a.r*wr,a.g*wg,a.b*wb};float lum0=lum(a),x=clip(lum0),target=lum0*exp2f(shadow*powf(1-x,3)+highlight*x*x);target=.18f*powf(std::max(target/.18f,1e-7f),contrast);auto b=gam(mul(a,lum0>1e-7?target/lum0:0));if(sat||vib){auto z=lab(b);float c=hypotf(z.g,z.b),factor=1+clip(c/.018f)*(sat+vib*clip(1-c/.20f));z.g*=factor;z.b*=factor;b=unlab(z);}if(hues){auto z=lab(b);float c=hypotf(z.g,z.b),angle=atan2f(z.b,z.g),gate=clip(c/.035f);c*=std::max(0.f,1+gate*hueValue(hs,angle));z.r=clip(z.r+gate*hueValue(hl,angle));angle+=gate*hueValue(hr,angle)*M_PI/180;z.g=c*cosf(angle);z.b=c*sinf(angle);b=unlab(z);}o->pixels[n]=b;}});
            if(detail){auto smooth=std::make_unique<PLImage>(o->w,o->h);auto sm=smooth.get();if(!metalDetail(o,sm,detail)) rows(o->h,^(int y){for(int x=0;x<o->w;x++){size_t n=size_t(y)*o->w+x;auto v=o->pixels[n],a=o->pixels[size_t(std::max(0,y-1))*o->w+x],b=o->pixels[size_t(std::min(o->h-1,y+1))*o->w+x],c=o->pixels[size_t(y)*o->w+std::max(0,x-1)],d=o->pixels[size_t(y)*o->w+std::min(o->w-1,x+1)];sm->pixels[n]={clip(v.r+detail*(v.r-(a.r+b.r+c.r+d.r+4*v.r)/8)),clip(v.g+detail*(v.g-(a.g+b.g+c.g+d.g+4*v.g)/8)),clip(v.b+detail*(v.b-(a.b+b.b+c.b+d.b+4*v.b)/8))};}});out=std::move(smooth);}
        }return out.release();
    }catch(const std::exception&e){lastError=e.what();return nullptr;}}
}
struct JPEGError{jpeg_error_mgr mgr;jmp_buf jump;char message[JMSG_LENGTH_MAX];};
static void jpegErr(j_common_ptr c){auto e=(JPEGError*)c->err;(*c->err->format_message)(c,e->message);longjmp(e->jump,1);}
static std::vector<uint8_t> jpeg(const PLImage *p,NSDictionary *ex,const void *icc,size_t iccN,const void *metadata,size_t metadataN){
    jpeg_compress_struct c{};JPEGError err{};c.err=jpeg_std_error(&err.mgr);err.mgr.error_exit=jpegErr;unsigned char *buffer=nullptr;unsigned long n=0;std::vector<uint8_t> row(p->w*3);
    if(setjmp(err.jump)){jpeg_destroy_compress(&c);free(buffer);throw std::runtime_error(err.message);}
    jpeg_create_compress(&c);jpeg_mem_dest(&c,&buffer,&n);c.image_width=p->w;c.image_height=p->h;c.input_components=3;c.in_color_space=JCS_RGB;jpeg_set_defaults(&c);int subs=num(ex,@"jpeg_subsampling",2);c.comp_info[0].h_samp_factor=subs?2:1;c.comp_info[0].v_samp_factor=subs==2?2:1;c.comp_info[1].h_samp_factor=c.comp_info[1].v_samp_factor=c.comp_info[2].h_samp_factor=c.comp_info[2].v_samp_factor=1;
    jpeg_set_quality(&c,num(ex,@"jpeg_quality",40),TRUE);c.optimize_coding=num(ex,@"jpeg_optimize",1);if(num(ex,@"jpeg_progressive"))jpeg_simple_progression(&c);jpeg_start_compress(&c,TRUE);
    if(icc&&iccN)jpeg_write_icc_profile(&c,(const JOCTET*)icc,(unsigned int)iccN);
    if(metadata&&metadataN&&metadataN<65534)jpeg_write_marker(&c,JPEG_APP0+1,(const JOCTET*)metadata,(unsigned int)metadataN);
    while(c.next_scanline<c.image_height){auto src=p->pixels.data()+size_t(c.next_scanline)*p->w;for(int x=0;x<p->w;x++){row[x*3]=lrintf(clip(src[x].r)*255);row[x*3+1]=lrintf(clip(src[x].g)*255);row[x*3+2]=lrintf(clip(src[x].b)*255);}JSAMPROW ptr=row.data();jpeg_write_scanlines(&c,&ptr,1);}
    jpeg_finish_compress(&c);std::vector<uint8_t> out(buffer,buffer+n);jpeg_destroy_compress(&c);free(buffer);return out;
}
static void checkHeif(heif_error e){if(e.code!=heif_error_Ok)throw std::runtime_error(e.message);}
static heif_error heifWrite(heif_context*,const void *data,size_t n,void *user){auto &v=*(std::vector<uint8_t>*)user;auto p=(const uint8_t*)data;v.insert(v.end(),p,p+n);return {heif_error_Ok,heif_suberror_Unspecified,"OK"};}
static std::vector<uint8_t> heif(const PLImage *p,NSDictionary *ex,const void *icc,size_t iccN,const void *meta,size_t metaN){
    std::unique_ptr<heif_context,decltype(&heif_context_free)> c(heif_context_alloc(),heif_context_free);heif_encoder *e=nullptr;checkHeif(heif_context_get_encoder_for_format(c.get(),heif_compression_HEVC,&e));std::unique_ptr<heif_encoder,decltype(&heif_encoder_release)> enc(e,heif_encoder_release);
    checkHeif(heif_encoder_set_lossy_quality(e,num(ex,@"heic_quality",40)));checkHeif(heif_encoder_set_lossless(e,num(ex,@"heic_lossless")));for(NSString *k in @[@"preset",@"tune",@"chroma"]){NSString *v=str(ex,[@"heic_" stringByAppendingString:k],[k isEqual:@"preset"]?@"fast":([k isEqual:@"tune"]?@"ssim":@"420"));checkHeif(heif_encoder_set_parameter_string(e,k.UTF8String,v.UTF8String));}
    auto workers=std::to_string(cpuThreads());
    checkHeif(heif_encoder_set_parameter(e,"x265:pools",workers.c_str()));
    // Each still image is a single frame; use worker-pool/wavefront parallelism.
    checkHeif(heif_encoder_set_parameter(e,"x265:frame-threads","1"));
    if(ex[@"heic_tu_depth"])checkHeif(heif_encoder_set_parameter_integer(e,"tu-intra-depth",num(ex,@"heic_tu_depth")));
    if(ex[@"heic_complexity"])checkHeif(heif_encoder_set_parameter_integer(e,"complexity",num(ex,@"heic_complexity")));
    int depth=num(ex,@"heic_bit_depth",10);if(depth!=8&&depth!=10)throw std::runtime_error("Invalid HEIC depth");heif_image *im=nullptr;checkHeif(heif_image_create(p->w,p->h,heif_colorspace_RGB,depth==8?heif_chroma_interleaved_RGB:heif_chroma_interleaved_RRGGBB_LE,&im));std::unique_ptr<heif_image,decltype(&heif_image_release)> img(im,heif_image_release);checkHeif(heif_image_add_plane(im,heif_channel_interleaved,p->w,p->h,depth));int stride=0;uint8_t *plane=heif_image_get_plane(im,heif_channel_interleaved,&stride);rows(p->h,^(int y){for(int x=0;x<p->w;x++){auto v=p->pixels[size_t(y)*p->w+x];if(depth==8){auto a=plane+y*stride+x*3;a[0]=lrintf(v.r*255);a[1]=lrintf(v.g*255);a[2]=lrintf(v.b*255);}else{auto a=(uint16_t*)(plane+y*stride)+x*3;a[0]=lrintf(v.r*1023);a[1]=lrintf(v.g*1023);a[2]=lrintf(v.b*1023);}}});
    if(icc&&iccN)checkHeif(heif_image_set_raw_color_profile(im,"prof",icc,iccN));auto nclx=heif_nclx_color_profile_alloc();nclx->color_primaries=heif_color_primaries_ITU_R_BT_709_5;nclx->transfer_characteristics=heif_transfer_characteristic_IEC_61966_2_1;nclx->matrix_coefficients=heif_matrix_coefficients_ITU_R_BT_709_5;nclx->full_range_flag=1;auto ne=heif_image_set_nclx_color_profile(im,nclx);heif_nclx_color_profile_free(nclx);checkHeif(ne);
    heif_image_handle *handle=nullptr;checkHeif(heif_context_encode_image(c.get(),im,e,nullptr,&handle));std::unique_ptr<heif_image_handle,decltype(&heif_image_handle_release)> hh(handle,heif_image_handle_release);
    if(meta&&metaN>6)checkHeif(heif_context_add_exif_metadata(c.get(),handle,(const char*)meta+6,(int)metaN-6));
    std::vector<uint8_t> result;heif_writer w{1,heifWrite};checkHeif(heif_context_write(c.get(),&w,&result));return result;
}
static void checkHDR(uhdr_error_info_t e){if(e.error_code!=UHDR_CODEC_OK)throw std::runtime_error(e.has_detail?e.detail:"Ultra HDR encode error");}
static void renderHDRPixels(const PLImage *raw,const PLImage *p,NSDictionary *preset,const PLImage *sourceHDR,PixelStorage<uint8_t>& sdr,PixelStorage<__fp16>& hdr){
    auto h=dict(preset,@"hdr_options");float cap=num(h,@"headroom",4),scale=num(h,@"scene_scale",4),threshold=num(h,@"threshold",.65),transition=num(h,@"transition",.35),strength=num(preset,@"hdr_strength",1);
    auto s=sdr.data();auto t=hdr.data();
    auto aBuffer=raw->pixels.buffer(),bBuffer=p->pixels.buffer(),sBuffer=sdr.buffer(),hBuffer=hdr.buffer();
    struct {uint32_t count;float cap,scale,threshold,transition,strength;} params{(uint32_t)p->pixels.size(),cap,scale,threshold,transition,strength};
    if(sourceHDR&&(sourceHDR->w!=p->w||sourceHDR->h!=p->h||raw->w!=p->w||raw->h!=p->h))throw std::runtime_error("HDR source geometry differs");
    bool generated=!sourceHDR&&aBuffer&&bBuffer&&sBuffer&&hBuffer&&metal().run(@"hdrPixels",p->pixels.size(),^(id<MTLComputeCommandEncoder> e){[e setBuffer:aBuffer offset:0 atIndex:0];[e setBuffer:bBuffer offset:0 atIndex:1];[e setBuffer:sBuffer offset:0 atIndex:2];[e setBuffer:hBuffer offset:0 atIndex:3];[e setBytes:&params length:sizeof(params) atIndex:4];});
    if(sourceHDR) {
        // Apply the original reconstructed linear HDR/SDR ratio to the
        // edited SDR base. Strength 1 preserves the original gain; no
        // scene-brightness heuristic is used for already-rendered JPEGs.
        rows(p->h,^(int y){for(int x=0;x<p->w;x++){
            size_t i=size_t(y)*p->w+x;auto v=p->pixels[i],l=lin(v),a=raw->pixels[i],h=sourceHDR->pixels[i];
            float exposure=clip(strength,0,4);
            float gain=powf(clip((lum(h)*64.f+1e-4f)/(lum(a)+1e-4f),1.f/64.f,64.f),exposure);
            s[i*4]=lrintf(v.r*255);s[i*4+1]=lrintf(v.g*255);s[i*4+2]=lrintf(v.b*255);s[i*4+3]=255;
            t[i*4]=clip(l.r*gain,0,64);t[i*4+1]=clip(l.g*gain,0,64);t[i*4+2]=clip(l.b*gain,0,64);t[i*4+3]=1;
        }});
    } else
    if(!generated) rows(p->h,^(int y){for(int x=0;x<p->w;x++){size_t i=size_t(y)*p->w+x;auto v=p->pixels[i],l=lin(v);float light=lum(l),scene=lum(raw->pixels[i])*scale,w=clip((scene-threshold)/std::max(transition,1e-6f));w=w*w*(3-2*w);float gain=clip((light+strength*w*std::max(scene-light,0.f))/std::max(light,1e-5f),1,cap);s[i*4]=lrintf(v.r*255);s[i*4+1]=lrintf(v.g*255);s[i*4+2]=lrintf(v.b*255);s[i*4+3]=255;t[i*4]=clip(l.r*gain,0,cap);t[i*4+1]=clip(l.g*gain,0,cap);t[i*4+2]=clip(l.b*gain,0,cap);t[i*4+3]=1;}});
 }
extern "C" PLBytes pl_preview_hdr(const PLImage *raw,const PLImage *p,const PLImage *sourceHDR,const char *preset){
    @autoreleasepool{try{
        PixelStorage<uint8_t> sdr(p->pixels.size()*4);PixelStorage<__fp16> hdr(p->pixels.size()*4);
        renderHDRPixels(raw,p,json(preset),sourceHDR,sdr,hdr);
        return bytes(hdr.data(),p->pixels.size()*4*sizeof(__fp16));
    }catch(const std::exception&e){lastError=e.what();return {};}}
}
static std::vector<uint8_t> hdr(const PLImage *raw,const PLImage *p,NSDictionary *preset,const std::vector<uint8_t>& base,const PLImage *sourceHDR=nullptr){
    auto h=dict(preset,@"hdr_options");
    PixelStorage<uint8_t> sdr(p->pixels.size()*4);PixelStorage<__fp16> hdr(p->pixels.size()*4);
    renderHDRPixels(raw,p,preset,sourceHDR,sdr,hdr);
    auto s=sdr.data();auto t=hdr.data();
    std::unique_ptr<uhdr_codec_private_t,decltype(&uhdr_release_encoder)> enc(uhdr_create_encoder(),uhdr_release_encoder);auto e=enc.get();
    uhdr_raw_image_t a{};a.fmt=UHDR_IMG_FMT_64bppRGBAHalfFloat;a.cg=UHDR_CG_BT_709;a.ct=UHDR_CT_LINEAR;a.range=UHDR_CR_FULL_RANGE;a.w=p->w;a.h=p->h;a.planes[0]=t;a.stride[0]=p->w;checkHDR(uhdr_enc_set_raw_image(e,&a,UHDR_HDR_IMG));
    a.fmt=UHDR_IMG_FMT_32bppRGBA8888;a.ct=UHDR_CT_SRGB;a.planes[0]=s;checkHDR(uhdr_enc_set_raw_image(e,&a,UHDR_SDR_IMG));
    uhdr_compressed_image_t compressed{};compressed.data=(void*)base.data();compressed.data_sz=compressed.capacity=base.size();compressed.cg=UHDR_CG_BT_709;compressed.ct=UHDR_CT_SRGB;compressed.range=UHDR_CR_FULL_RANGE;checkHDR(uhdr_enc_set_compressed_image(e,&compressed,UHDR_SDR_IMG));
    checkHDR(uhdr_enc_set_quality(e,num(h,@"map_quality",85),UHDR_GAIN_MAP_IMG));checkHDR(uhdr_enc_set_gainmap_scale_factor(e,num(h,@"map_scale",4)));checkHDR(uhdr_enc_set_gainmap_gamma(e,num(h,@"map_gamma",1)));checkHDR(uhdr_enc_set_using_multi_channel_gainmap(e,num(h,@"multi_channel")));checkHDR(uhdr_enc_set_preset(e,(uhdr_enc_preset_t)(int)num(h,@"encoder_preset",1)));checkHDR(uhdr_enc_set_target_display_peak_brightness(e,num(h,@"display_nits",812)));
    if(h[@"min_content_boost"]||h[@"max_content_boost"])checkHDR(uhdr_enc_set_min_max_content_boost(e,num(h,@"min_content_boost",FLT_MIN),num(h,@"max_content_boost",FLT_MAX)));
    checkHDR(uhdr_encode(e));auto result=uhdr_get_encoded_stream(e);if(!result||!is_uhdr_image(result->data,(int)result->data_sz))throw std::runtime_error("Encoded JPEG has no Ultra HDR gain map");auto d=(uint8_t*)result->data;return {d,d+result->data_sz};
}
extern "C" PLBytes pl_encode(const PLImage *raw,const PLImage *styled,const char *preset,const char *format,const void *icc,size_t iccN,const void *meta,size_t metaN){
    @autoreleasepool{try{auto p=json(preset);auto ex=dict(p,@"export_options");std::string f(format);std::vector<uint8_t> data;if(f=="heic_sdr")data=heif(styled,ex,icc,iccN,meta,metaN);else{data=jpeg(styled,ex,icc,iccN,meta,metaN);if(f!="jpeg_sdr")data=hdr(raw,styled,p,data);}return bytes(data.data(),data.size());}catch(const std::exception&e){lastError=e.what();return {};}}
}
extern "C" PLBytes pl_encode_preserved_hdr(const PLImage *raw,const PLImage *styled,const PLImage *originalHDR,const char *preset,const char *format,const void *icc,size_t iccN,const void *meta,size_t metaN){
    @autoreleasepool{try{
        if(!originalHDR)throw std::runtime_error("Missing genuine HDR source");
        auto p=json(preset);auto ex=dict(p,@"export_options");std::string f(format);
        if(f=="jpeg_sdr"||f=="heic_sdr")return pl_encode(raw,styled,preset,format,icc,iccN,meta,metaN);
        auto base=jpeg(styled,ex,icc,iccN,meta,metaN);
        auto data=hdr(raw,styled,p,base,originalHDR);
        return bytes(data.data(),data.size());
    }catch(const std::exception&e){lastError=e.what();return {};}}
}
extern "C" PLImage *pl_test_image(int w,int h){try{auto p=new PLImage(w,h);for(int y=0;y<h;y++)for(int x=0;x<w;x++){float v=float(x)/(w-1);p->pixels[size_t(y)*w+x]={v,v*.95f,v*.8f};}return p;}catch(...){return nullptr;}}

// Verify actual reconstructed HDR pixels without relying on the monitor,
// Core Image or the host's display headroom.
extern "C" int pl_test_uhdr_decode(const void *data,size_t size,int width,int height){
    if(!data||!size)return 0;
    std::unique_ptr<uhdr_codec_private_t,decltype(&uhdr_release_decoder)> decoder(uhdr_create_decoder(),uhdr_release_decoder);
    auto d=decoder.get();if(!d)return 0;
    uhdr_compressed_image_t input{};input.data=const_cast<void*>(data);input.data_sz=input.capacity=size;
    input.cg=UHDR_CG_UNSPECIFIED;input.ct=UHDR_CT_UNSPECIFIED;input.range=UHDR_CR_UNSPECIFIED;
    auto ok=[](uhdr_error_info_t e,const char *stage){if(e.error_code==UHDR_CODEC_OK)return true;fprintf(stderr,"Ultra HDR %s: %s (%d)\n",stage,e.has_detail?e.detail:"error",e.error_code);return false;};
    if(!ok(uhdr_dec_set_image(d,&input),"set image") ||
       !ok(uhdr_dec_set_out_img_format(d,UHDR_IMG_FMT_64bppRGBAHalfFloat),"format") ||
       !ok(uhdr_dec_set_out_color_transfer(d,UHDR_CT_LINEAR),"transfer") ||
       !ok(uhdr_dec_set_out_max_display_boost(d,100.f),"display boost") ||
       !ok(uhdr_dec_probe(d),"probe"))return 0;
    if(uhdr_dec_get_image_width(d)!=width || uhdr_dec_get_image_height(d)!=height)return 0;
    auto metadata=uhdr_dec_get_gainmap_metadata(d);
    if(!metadata || metadata->hdr_capacity_max<=1 || !uhdr_dec_get_gainmap_image(d))return 0;
    if(!ok(uhdr_decode(d),"decode"))return 0;
    auto image=uhdr_get_decoded_image(d);if(!image||!image->planes[0])return 0;
    auto pixels=static_cast<const __fp16*>(image->planes[0]);
    float peak=0;
    for(unsigned y=0;y<image->h;y++)for(unsigned x=0;x<image->w;x++)for(unsigned c=0;c<3;c++)
        peak=std::max(peak,float(pixels[(size_t(y)*image->stride[0]+x)*4+c]));
    fprintf(stderr,"Ultra HDR reconstructed peak %f\n",peak);
    return peak>1.f;
}
