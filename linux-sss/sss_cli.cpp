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
#include <omp.h>
#include <libraw/libraw.h>
#include <jpeglib.h>
#include <lcms2.h>
#include <nlohmann/json.hpp>
#ifndef SSS_LIGHT
#include "ultrahdr_api.h"
#endif
using json=nlohmann::json;
using Clock=std::chrono::steady_clock;
static long ms(Clock::time_point t){return std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-t).count();}
namespace fs=std::filesystem;
struct RGB {float r,g,b;};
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
static float lum(RGB v){return .2126f*v.r+.7152f*v.g+.0722f*v.b;}
static RGB mul(RGB v,float f){return {v.r*f,v.g*f,v.b*f};}
static float gammaExact(float x){x=clip(x);return x<=.0031308f?12.92f*x:1.055f*powf(x,1.f/2.4f)-.055f;}
static float linearExact(float x){return x<=.04045f?x/12.92f:powf((x+.055f)/1.055f,2.4f);}
#ifdef SSS_LIGHT
// Opt-in benchmark: bounded, linearly interpolated sRGB transfer tables.
// No change to default Light or production behavior.
static const bool fastTransfer=std::getenv("SSS_LIGHT_FAST_TRANSFER")!=nullptr;
struct TransferTables {
    static constexpr int n=16384;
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
static RGB lab(RGB v){v=lin(v);float l=cbrtf(.4122214708f*v.r+.5363325363f*v.g+.0514459929f*v.b),m=cbrtf(.2119034982f*v.r+.6806995451f*v.g+.1073969566f*v.b),s=cbrtf(.0883024619f*v.r+.2817188376f*v.g+.6299787005f*v.b);return {.2104542553f*l+.7936177850f*m-.0040720468f*s,1.9779984951f*l-2.4285922050f*m+.4505937099f*s,.0259040371f*l+.7827717662f*m-.8086757660f*s};}
static RGB unlab(RGB v){float l=v.r+.3963377774f*v.g+.2158037573f*v.b,m=v.r-.1055613458f*v.g-.0638541728f*v.b,s=v.r-.0894841775f*v.g-1.2914855480f*v.b;l=l*l*l;m=m*m*m;s=s*s*s;return gam({4.0767416621f*l-3.3077115913f*m+.2309699292f*s,-1.2684380046f*l+2.6097574011f*m-.3413193965f*s,-.0041960863f*l-.7034186147f*m+1.7076147010f*s});}
static float interp(const std::vector<double>& a,const std::vector<double>& b,double x){if(x<=a.front())return b.front();if(x>=a.back())return b.back();auto it=std::upper_bound(a.begin(),a.end(),x);size_t i=it-a.begin()-1;return b[i]+(b[i+1]-b[i])*(x-a[i])/(a[i+1]-a[i]);}
static float hueValue(const std::vector<float>& v,float angle){if(v.empty())return 0;float pos=(angle<0?angle+2*M_PI:angle)*v.size()/(2*M_PI);int i=int(pos)%v.size();float f=pos-floorf(pos);return v[i]*(1-f)+v[(i+1)%v.size()]*f;}
static std::vector<double> curveArray(const json& v){return v.is_array()?v.get<std::vector<double>>():std::vector<double>{};}
static bool any(const std::vector<float>& v){return std::any_of(v.begin(),v.end(),[](float x){return x!=0;});}
static int even(double n,int cap){return std::max(2,std::min(int(2*nearbyint(n/2)),cap/2*2));}
// Separable Lanczos-3 with antialiasing for downsampling.
struct Weight{int index;float w;};
static std::vector<std::vector<Weight>> weights(int a,int b){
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
static json meterExposure(const PLImage *full,double target,double ceiling){
    double scale=std::min({1.,768./full->w,768./full->h});
    auto evenSize=[](double n,int cap){return std::max(2,std::min(2*int(std::nearbyint(n/2)),cap/2*2));};
    std::unique_ptr<PLImage> sample(resizeImage(full,evenSize(full->w*scale,std::min(full->w,768)),evenSize(full->h*scale,std::min(full->h,768))));
    std::vector<float> luma,bright;
    int step=std::max(1,int(std::ceil(std::sqrt(double(sample->w)*sample->h/65536.))));
    for(int y=step/2;y<sample->h;y+=step)for(int x=step/2;x<sample->w;x+=step){
        auto rgb=sample->pixels[size_t(y)*sample->w+x];
        if(!std::isfinite(rgb.r)||!std::isfinite(rgb.g)||!std::isfinite(rgb.b))continue;
        luma.push_back(clip(lum(rgb)));bright.push_back(clip(std::max({rgb.r,rgb.g,rgb.b})));
    }
    if(luma.empty())throw std::runtime_error("Empty exposure sample");
    auto percentile=[](std::vector<float>& v,double q){size_t i=std::min(v.size()-1,size_t(std::ceil(q*v.size()))-1);std::nth_element(v.begin(),v.begin()+i,v.end());return double(v[i]);};
    double median=percentile(luma,.5),peak=percentile(bright,.99);
    double ev=peak<.005?0:std::round(std::clamp(std::min(std::log2(target/std::max(median,.001)),std::log2(ceiling/std::max(peak,.001))),-2.,2.)*100)/100;
    return {{"ev",ev},{"median",median},{"peak",peak}};
}
static PLImage *develop(const char *path,const json& d,json& timings){
        auto tick=Clock::now();
        auto rawOwner=std::make_unique<LibRaw>();auto &raw=*rawOwner;checkRaw(raw.open_file(path));auto &p=raw.imgdata.params;
        std::string wb=d.value("wb",std::string("camera"));p.use_camera_wb=wb=="camera";p.use_auto_wb=wb=="auto";p.output_color=1;p.gamm[0]=1;p.gamm[1]=1;p.output_bps=16;p.no_auto_bright=!num(d,"auto_bright");p.highlight=num(d,"highlight_mode",2);p.fbdd_noiserd=num(d,"fbdd");p.med_passes=num(d,"median");p.threshold=num(d,"noise");p.user_qual=num(d,"demosaic",-1);p.adjust_maximum_thr=num(d,"raw_maximum",.75);p.aber[0]=num(d,"ca_red",1);p.aber[2]=num(d,"ca_blue",1);p.exp_shift=exp2(num(d,"raw_ev"));p.exp_correc=num(d,"raw_ev")!=0;p.exp_preser=num(d,"raw_preserve");
        auto sizes=raw.imgdata.sizes;timings["raw_open_ms"]=ms(tick);tick=Clock::now();checkRaw(raw.unpack());timings["raw_unpack_ms"]=ms(tick);tick=Clock::now();checkRaw(raw.dcraw_process());timings["raw_process_ms"]=ms(tick);tick=Clock::now();int status=0;std::unique_ptr<libraw_processed_image_t,decltype(&LibRaw::dcraw_clear_mem)> bitmap(raw.dcraw_make_mem_image(&status),LibRaw::dcraw_clear_mem);checkRaw(status);
        if(!bitmap||bitmap->type!=LIBRAW_IMAGE_BITMAP||bitmap->colors!=3||bitmap->bits!=16)throw std::runtime_error("Expected 16-bit RGB LibRaw image");
        int w=bitmap->width,h=bitmap->height,x=0,y=0;auto crop=sizes.raw_inset_crops[0];
        if(sizes.flip==0&&crop.cwidth>0&&crop.cheight>0){int cx=int(crop.cleft)-sizes.left_margin,cy=int(crop.ctop)-sizes.top_margin;if(cx>=0&&cy>=0&&cx+crop.cwidth<=w&&cy+crop.cheight<=h){x=cx;y=cy;w=crop.cwidth;h=crop.cheight;}}
        auto src=std::make_unique<PLImage>(w,h);auto q=src.get();auto pixels=reinterpret_cast<const uint16_t*>(bitmap->data);int stride=bitmap->width;
        rows(h,[&](int j){for(int i=0;i<w;i++){auto a=pixels+(size_t(j+y)*stride+i+x)*3;q->pixels[size_t(j)*w+i]={a[0]/65535.f,a[1]/65535.f,a[2]/65535.f};}});
        timings["raw_bitmap_float_ms"]=ms(tick);return src.release();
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
struct JPEGError{jpeg_error_mgr mgr;jmp_buf jump;char message[JMSG_LENGTH_MAX];};
static void jpegErr(j_common_ptr c){auto e=(JPEGError*)c->err;(*c->err->format_message)(c,e->message);longjmp(e->jump,1);}
static std::vector<uint8_t> jpeg(const PLImage *p,const json& ex,const void *icc,size_t iccN,const void *metadata,size_t metadataN){
    jpeg_compress_struct c{};JPEGError err{};c.err=jpeg_std_error(&err.mgr);err.mgr.error_exit=jpegErr;unsigned char *buffer=nullptr;unsigned long n=0;std::vector<uint8_t> row(p->w*3);
    if(setjmp(err.jump)){jpeg_destroy_compress(&c);free(buffer);throw std::runtime_error(err.message);}
    jpeg_create_compress(&c);jpeg_mem_dest(&c,&buffer,&n);c.image_width=p->w;c.image_height=p->h;c.input_components=3;c.in_color_space=JCS_RGB;jpeg_set_defaults(&c);int subs=num(ex,"jpeg_subsampling",2);c.comp_info[0].h_samp_factor=subs?2:1;c.comp_info[0].v_samp_factor=subs==2?2:1;c.comp_info[1].h_samp_factor=c.comp_info[1].v_samp_factor=c.comp_info[2].h_samp_factor=c.comp_info[2].v_samp_factor=1;
    jpeg_set_quality(&c,num(ex,"jpeg_quality",40),TRUE);c.optimize_coding=num(ex,"jpeg_optimize",1);if(num(ex,"jpeg_progressive"))jpeg_simple_progression(&c);jpeg_start_compress(&c,TRUE);
    if(icc&&iccN)jpeg_write_icc_profile(&c,(const JOCTET*)icc,(unsigned int)iccN);
    if(metadata&&metadataN&&metadataN<65534)jpeg_write_marker(&c,JPEG_APP0+1,(const JOCTET*)metadata,(unsigned int)metadataN);
    while(c.next_scanline<c.image_height){auto src=p->pixels.data()+size_t(c.next_scanline)*p->w;for(int x=0;x<p->w;x++){row[x*3]=lrintf(clip(src[x].r)*255);row[x*3+1]=lrintf(clip(src[x].g)*255);row[x*3+2]=lrintf(clip(src[x].b)*255);}JSAMPROW ptr=row.data();jpeg_write_scanlines(&c,&ptr,1);}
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
static void metadata(const fs::path& source,const fs::path& base){
    // ExifTool handles RAW capture metadata only; all image work is native.
    std::vector<std::string> args={"exiftool","-q","-q","-overwrite_original","-TagsFromFile",source.string(),"-EXIF:DateTimeOriginal","-EXIF:SubSecTimeOriginal","-EXIF:CreateDate","-EXIF:SubSecTimeDigitized","-EXIF:Make","-EXIF:Model","-EXIF:LensModel","-EXIF:FocalLength","-EXIF:FNumber","-EXIF:ExposureTime","-EXIF:ISO","-EXIF:ExposureCompensation","-GPS:all","-EXIF:Artist","-EXIF:Copyright","-Orientation#=1",base.string()};
    std::vector<char*> argv;for(auto& a:args)argv.push_back(a.data());argv.push_back(nullptr);
    extern char **environ; pid_t pid=0;
    if(posix_spawnp(&pid,argv[0],nullptr,nullptr,argv.data(),environ)!=0)throw std::runtime_error("ExifTool spawn failed");
    int status=0;if(waitpid(pid,&status,0)!=pid||!WIFEXITED(status)||WEXITSTATUS(status)!=0)throw std::runtime_error("ExifTool metadata copy failed");
}
static json exportOne(const fs::path& source,const fs::path& out,const json& preset){
    const auto start=Clock::now();
    auto ext=source.extension().string();std::transform(ext.begin(),ext.end(),ext.begin(),[](unsigned char c){return std::tolower(c);});
    if(ext!=".cr3"&&ext!=".cr2")throw std::runtime_error("Linux pilot accepts CR2/CR3 only");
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
    std::unique_ptr<PLImage> full(develop(source.c_str(),rawOptions,timings));
    if(!autoExposure.empty()){
        double target=num(autoExposure,"target",.0325),ceiling=num(autoExposure,"highlightCeiling",1.2);
        if(!std::isfinite(target)||!std::isfinite(ceiling)||target<.005||target>.25||ceiling<.8||ceiling>1.5||autoExposure.value("raw",true)||!autoExposure.value("creative",false))throw std::runtime_error("Invalid creative auto exposure recipe");
        auto meterStart=Clock::now();
        auto creativeMeter=meterExposure(full.get(),target,ceiling);
        effective["live_light"]["exposure"]=creativeMeter["ev"];
        metering={{"raw_ev",num(rawOptions,"raw_ev")},{"raw_auto_brightness",bool(num(rawOptions,"auto_bright"))},{"creative_ev",creativeMeter["ev"]},{"creative_median",creativeMeter["median"]},{"creative_peak",creativeMeter["peak"]},{"meter_ms",ms(meterStart)},{"raw_developments",1},{"target",target},{"highlightCeiling",ceiling}};
    }
    double scale=std::min({1.,double(bw)/full->w,double(bh)/full->h});
    int w=even(full->w*scale,std::min(full->w,bw)),h=even(full->h*scale,std::min(full->h,bh));
    auto tick=Clock::now();std::unique_ptr<PLImage> raw(resizeImage(full.get(),w,h));full.reset();timings["resize_ms"]=ms(tick);tick=Clock::now();
    std::unique_ptr<PLImage> tone;
#ifdef SSS_LIGHT
    // Identity curves and zero color matrix are common in production. Retain
    // the exact gamma conversion and near-black guard, but skip interpolation
    // and all zero coefficient multiplications.
    bool neutral=effective["tone_in"]==effective["tone_out"]&&!effective.contains("tone_bezier")&&arr(dict(effective,"chroma_refinement").value("hue_gains",json::array())).empty();
    auto knots=curveArray(effective["tone_in"]);
    neutral=neutral&&knots.size()>=2&&knots.front()==0&&knots.back()==1&&std::adjacent_find(knots.begin(),knots.end(),[](double a,double b){return !std::isfinite(a)||!std::isfinite(b)||a>=b;})==knots.end();
    auto coefficients=effective["color_coefficients"];
    neutral=neutral&&coefficients.is_array()&&coefficients.size()==13;
    for(auto& row:coefficients)neutral=neutral&&row.is_array()&&row.size()==3&&!any(arr(row));
    if(neutral&&!std::getenv("SSS_LIGHT_REFERENCE_BASELINE")&&std::isfinite(num(effective,"tone_strength",1))&&std::isfinite(num(effective,"color_strength",1))&&num(effective,"residual_limit",.18)>=0){
        tone=std::make_unique<PLImage>(w,h);
        rows(h,[&](int y){for(int x=0;x<w;x++){size_t i=size_t(y)*w+x;auto p=raw->pixels[i];tone->pixels[i]=gam(lum(p)>1e-7f?p:RGB{});}});
    }else tone.reset(style(raw.get(),effective,0));
#else
    tone.reset(style(raw.get(),effective,0));
#endif
    timings["baseline_ms"]=ms(tick);tick=Clock::now();
    #ifdef SSS_LIGHT
    raw.reset(); // SDR has no downstream gain-map source.
#endif
    std::unique_ptr<PLImage> styled(style(tone.get(),effective,1));tone.reset();timings["creative_ms"]=ms(tick);
    auto development=ms(start);
    fs::path folder=out/source.stem();if(!fs::create_directory(folder))throw std::runtime_error("Output stem already exists");
    tick=Clock::now();auto icc=srgbProfile();auto base=jpeg(styled.get(),ex,icc.data(),icc.size(),nullptr,0);timings["jpeg_ms"]=ms(tick);tick=Clock::now();
    fs::path scratch=folder/".base.jpg";writeBytes(scratch,base);metadata(source,scratch);base=readBytes(scratch);
    timings["metadata_ms"]=ms(tick);
#ifdef SSS_LIGHT
    auto result=std::move(base);
#else
    auto result=format=="jpeg_hdr"?hdr(raw.get(),styled.get(),effective,base):base;
#endif
    fs::remove(scratch);
    if(fs::file_size(source)!=bytes||fs::last_write_time(source)!=modified)throw std::runtime_error("Source changed during export");
    fs::path file=folder/(source.stem().string()+".jpg");writeBytes(file,result);
    fs::create_directory(folder/".photolab");fs::path side=folder/".photolab"/(file.filename().string()+".photolab.json");
    json receipt={{"source",source.filename().string()},{"selected_format",format},{"selected_bytes",result.size()},{"width",w},{"height",h},{"export_ms",ms(start)},{"raw_bytes",bytes}};
    if(!metering.is_null())receipt["auto_exposure"]=metering;
    receipt["stage_ms"]=timings;
    writeJSON(side,{{"photo_lab_sidecar_version",1},{"source_file",source.filename().string()},{"source_path",source.string()},{"output_file",file.filename().string()},{"pipeline_preset",preset},{"export_result",receipt}});
    json report={{"file",file.string()},{"sidecar",side.string()},{"folder",folder.string()},{"sizes",{{format,result.size()}}},{"development_ms",development},{"export_ms",ms(start)},{"original_bytes",bytes},{"target_width",w},{"target_height",h},{"engine","sss-linux-cpu"}};
    if(!metering.is_null())report["auto_exposure"]=metering;
    report["stage_ms"]=timings;
#ifdef SSS_LIGHT
    report["engine"]="sss-light-cpu";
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
                std::cout<<"Usage: sss-light-cli --preset JSON --source RAW [RAW ...] --out NEW_DIRECTORY [--threads 1-16] [--jobs 1-12] [--continue-on-error]\nLinux pilot / macOS CPU: CR2/CR3, SDR JPEG only, identity crop.\n";
#else
                std::cout<<"Usage: sss-cli --preset JSON --source RAW [RAW ...] --out NEW_DIRECTORY [--threads 1-16] [--jobs 1-12] [--continue-on-error]\nLinux pilot: CR2/CR3, JPEG SDR/Ultra HDR, identity crop only.\n";
#endif
                return 0;}
            if(a=="--preset"||a=="--out"||a=="--threads"||a=="--jobs"){if(++i==argc)throw std::runtime_error("Missing argument");if(a=="--preset")presetPath=argv[i];else if(a=="--out")out=argv[i];else if(a=="--threads")threads=std::stoi(argv[i]);else jobs=std::stoi(argv[i]);}
            else if(a=="--continue-on-error")continueOnError=true;
            else if(a=="--source"){while(i+1<argc&&std::string(argv[i+1]).rfind("--",0)!=0)sources.emplace_back(argv[++i]);}
            else throw std::runtime_error("Unknown argument "+a);
        }
        if(presetPath.empty()||out.empty()||sources.empty()||threads<1||threads>16||jobs<1||jobs>12||jobs*threads>std::max(1,omp_get_num_procs()))throw std::runtime_error("Missing/invalid arguments; use --help");
        std::ifstream f(presetPath);json doc;f>>doc;json preset=doc.contains("pipeline_preset")?doc["pipeline_preset"]:doc;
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
        if(available&&uint64_t(std::min(jobs,int(sources.size())))*1536*1024*1024+2ull*1024*1024*1024>available)
            throw std::runtime_error("Requested concurrency exceeds available memory budget");
        omp_set_dynamic(0);omp_set_num_threads(threads);
        if(fs::exists(out)||!fs::create_directories(out))throw std::runtime_error("Output directory already exists");
        if(jobs==1&&!continueOnError){
            for(auto& source:sources)std::cout<<exportOne(fs::absolute(source),fs::absolute(out),preset).dump()<<std::endl;
            return 0;
        }
        std::atomic<size_t> next{0};std::vector<json> results(sources.size());std::vector<std::thread> pool;
        for(int worker=0;worker<std::min(jobs,int(sources.size()));worker++)pool.emplace_back([&]{
            omp_set_dynamic(0);omp_set_num_threads(threads);
            while(true){
                size_t i=next.fetch_add(1);if(i>=sources.size())break;
                try{results[i]=exportOne(fs::absolute(sources[i]),fs::absolute(out),preset);}
                catch(const std::exception& e){results[i]={{"source_file",sources[i].filename().string()},{"error",e.what()},{"engine","sss-linux-cpu"}};}
            }
        });
        for(auto& worker:pool)worker.join();
        bool failed=false;for(auto& r:results){if(r.contains("error"))failed=true;std::cout<<r.dump()<<std::endl;}
        return failed&&!continueOnError?1:0;
    }catch(const std::exception& e){std::cerr<<"sss-cli: "<<e.what()<<'\n';return 1;}
}
