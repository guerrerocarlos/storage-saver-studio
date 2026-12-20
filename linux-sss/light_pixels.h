#ifdef __METAL_VERSION__
#include <metal_stdlib>
using namespace metal;
inline float cbrtf(float x) { return pow(x,1.f/3.f); }
#define exp2f exp2
#define powf pow
#define fmaxf max
#define sqrtf sqrt
#else
#pragma once
#include <cmath>
#include <cstddef>
#include <vector>

#endif

// CPU, Metal and CUDA use the same Lanczos coefficients, tone table and pixel math.
struct RGB { float r,g,b; };
struct Weight { int index; float w; };
#ifndef __METAL_VERSION__
std::vector<std::vector<Weight>> weights(int a,int b);
#endif

#ifdef __CUDACC__
#define SSS_PIXEL __host__ __device__ inline
#else
#define SSS_PIXEL inline
#endif

SSS_PIXEL float unit(float x) { return x<0 ? 0 : (x>1 ? 1 : x); }
SSS_PIXEL float lum(RGB v) { return .2126f*v.r+.7152f*v.g+.0722f*v.b; }
SSS_PIXEL RGB mul(RGB v,float f) { return {v.r*f,v.g*f,v.b*f}; }
SSS_PIXEL RGB labLinear(RGB v) {
    float l=cbrtf(.4122214708f*v.r+.5363325363f*v.g+.0514459929f*v.b);
    float m=cbrtf(.2119034982f*v.r+.6806995451f*v.g+.1073969566f*v.b);
    float s=cbrtf(.0883024619f*v.r+.2817188376f*v.g+.6299787005f*v.b);
    return {.2104542553f*l+.7936177850f*m-.0040720468f*s,
            1.9779984951f*l-2.4285922050f*m+.4505937099f*s,
            .0259040371f*l+.7827717662f*m-.8086757660f*s};
}

// Mode 2 preserves brightness while compressing chroma to the clipped
// pixel's chroma. LibRaw 0.22 truncates each forward matrix product.
struct RawFilter { int passes,limit,truncateProducts; };
SSS_PIXEL RGB blendClipped(RGB v,RawFilter filter) {
    float limit=filter.limit;
    if(v.r<=limit && v.g<=limit && v.b<=limit)return v;
    float r=v.r>limit?limit:v.r,g=v.g>limit?limit:v.g,b=v.b>limit?limit:v.b;
    float x=1.7320508f*v.r,y=1.7320508f*v.g,cx=1.7320508f*r,cy=1.7320508f*g;
    float a=filter.truncateProducts?float(int(x)-int(y)):x-y;
    float ca=filter.truncateProducts?float(int(cx)-int(cy)):cx-cy;
    float z=2*v.b-v.r-v.g,cz=2*b-r-g;
    float norm=a*a+z*z;
    if(norm==0)return v;
    float factor=sqrtf((ca*ca+cz*cz)/norm);
    float l=v.r+v.g+v.b,t=.8660254f*(a*factor),u=z*factor;
    return {float(int((l+t-.5f*u)/3)),float(int((l-t-.5f*u)/3)),float(int((l+u)/3))};
}

struct StyleParameters {
    float ev,wr,wg,wb,shadow,highlight,contrast,sat,vib,hi,scale;
};
struct LightStyle {
    StyleParameters params;
#ifndef __METAL_VERSION__
    static constexpr int toneSize=32768, gammaSize=16384;
    static constexpr float lo=.002f;
#endif
#ifdef __METAL_VERSION__
    const device float *tone,*gamma;
#else
    const float *tone,*gamma;
#endif

    SSS_PIXEL float ratio(float y) const {
        float x=unit(y), t=y*exp2f(params.shadow*powf(1-x,3.f)+params.highlight*x*x);
        t=.18f*powf(fmaxf(t/.18f,1e-7f),params.contrast);
        return y>1e-7f?t/y:0.f;
    }
    SSS_PIXEL float encode(float x) const {
#ifdef __METAL_VERSION__
        constexpr int gammaSize=16384;
#endif
        float u=unit(x)*gammaSize;
        if(!(u>0))return gamma[0];
        if(u>=gammaSize)return gamma[gammaSize];
        int i=int(u);
        return gamma[i]+(u-i)*(gamma[i+1]-gamma[i]);
    }
    SSS_PIXEL RGB apply(RGB v) const {
#ifdef __METAL_VERSION__
        constexpr int toneSize=32768;
        constexpr float lo=.002f;
#endif
        auto a=lum(v)>1e-7f?mul(v,params.ev):RGB{};
        a={a.r*params.wr,a.g*params.wg,a.b*params.wb};
        float y=lum(a),gain;
        // Low luminance needs the exact path where derivatives become steep.
        if(y<lo||y>=params.hi)gain=ratio(y);
        else {
            float u=(y-lo)*params.scale;
            int i=int(u)<toneSize?int(u):toneSize-1;
            gain=tone[i]+(u-i)*(tone[i+1]-tone[i]);
        }
        RGB b={unit(a.r*gain),unit(a.g*gain),unit(a.b*gain)};
        if(params.sat||params.vib){
            auto z=labLinear(b);
            float c=sqrtf(z.g*z.g+z.b*z.b),factor=1+unit(c/.018f)*(params.sat+params.vib*unit(1-c/.20f));
            z.g*=factor;z.b*=factor;
            float q=z.r+.3963377774f*z.g+.2158037573f*z.b,m=z.r-.1055613458f*z.g-.0638541728f*z.b,t=z.r-.0894841775f*z.g-1.2914855480f*z.b;
            q=q*q*q;m=m*m*m;t=t*t*t;
            b={4.0767416621f*q-3.3077115913f*m+.2309699292f*t,-1.2684380046f*q+2.6097574011f*m-.3413193965f*t,-.0041960863f*q-.7034186147f*m+1.7076147010f*t};
        }
        return {encode(b.r),encode(b.g),encode(b.b)};
    }
};
#undef SSS_PIXEL
