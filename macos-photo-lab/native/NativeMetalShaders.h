// Runtime-compiled Metal source so source builds need no separate Metal compiler installation.
static const char *metalShaders = R"MSL(
#include <metal_stdlib>
using namespace metal;
static constant float3 LUMA=float3(.2126f,.7152f,.0722f);
float3 gammaRGB(float3 x) {
    x=clamp(x,0.0f,1.0f);
    return select(1.055f*pow(x,float3(1.f/2.4f))-.055f,12.92f*x,x<=.0031308f);
}
float3 linearRGB(float3 x) {
    return select(pow((x+.055f)/1.055f,float3(2.4f)),x/12.92f,x<=.04045f);
}
float3 toLab(float3 v) {
    v=linearRGB(v);
    float3 x=float3(dot(v,float3(.4122214708f,.5363325363f,.0514459929f)),
                    dot(v,float3(.2119034982f,.6806995451f,.1073969566f)),
                    dot(v,float3(.0883024619f,.2817188376f,.6299787005f)));
    x=pow(max(x,0.0f),float3(1.f/3.f));
    return float3(dot(x,float3(.2104542553f,.7936177850f,-.0040720468f)),
                  dot(x,float3(1.9779984951f,-2.4285922050f,.4505937099f)),
                  dot(x,float3(.0259040371f,.7827717662f,-.8086757660f)));
}
float3 fromLab(float3 v) {
    float3 x=float3(dot(v,float3(1,.3963377774f,.2158037573f)),
                    dot(v,float3(1,-.1055613458f,-.0638541728f)),
                    dot(v,float3(1,-.0894841775f,-1.2914855480f)));
    x=x*x*x;
    return gammaRGB(float3(dot(x,float3(4.0767416621f,-3.3077115913f,.2309699292f)),
                  dot(x,float3(-1.2684380046f,2.6097574011f,-.3413193965f)),
                  dot(x,float3(-.0041960863f,-.7034186147f,1.7076147010f))));
}
float hueValue(device const float *v,uint n,float angle) {
    if(n==0)return 0;
    float pos=(angle<0?angle+6.28318530718f:angle)*float(n)/6.28318530718f;
    uint i=uint(pos)%n;float f=fract(pos);return mix(v[i],v[(i+1)%n],f);
}
float curveValue(device const float2 *knots,uint n,float x) {
    if(x<=knots[0].x)return knots[0].y;
    if(x>=knots[n-1].x)return knots[n-1].y;
    uint lo=0,hi=n-1;
    while(hi-lo>1){uint m=(lo+hi)/2;if(knots[m].x<=x)lo=m;else hi=m;}
    float2 a=knots[lo],b=knots[hi];return mix(a.y,b.y,(x-a.x)/(b.x-a.x));
}
struct BaselineParams {uint count,knots,hueCount;float tone,strength,limit;};
kernel void baseline(device const packed_float3 *src [[buffer(0)]],device packed_float3 *dst [[buffer(1)]],
                     device const float2 *knots [[buffer(2)]],device const packed_float3 *coeff [[buffer(3)]],
                     device const float *hue [[buffer(4)]],constant BaselineParams& p [[buffer(5)]],
                     uint i [[thread_position_in_grid]]) {
    if(i>=p.count)return;
    float3 a=src[i];float l=dot(a,LUMA),target=max(0.f,l+(curveValue(knots,p.knots,l)-l)*p.tone);
    float3 b=gammaRGB(a*(l>1e-7f?target/l:0.f));l=dot(b,LUMA);
    float3 c=b-l;float f[13]={1,l,l*l,c.r,c.g,c.b,c.r*l,c.g*l,c.b*l,c.r*c.r,c.g*c.g,c.b*c.b,c.r*c.b};
    float3 d=0;for(uint k=0;k<13;k++)d+=f[k]*float3(coeff[k]);
    b=clamp(b+clamp(d*p.strength,-p.limit,p.limit),0.f,1.f);
    if(p.hueCount){float3 z=toLab(b);float c=length(z.yz);float g=1+(hueValue(hue,p.hueCount,atan2(z.z,z.y))-1)*clamp((c-.012f)/.035f,0.f,1.f);z.yz*=g;b=fromLab(z);}
    dst[i]=packed_float3(b);
}
struct EditParams {uint count,ns,nl,nr;float ev,wr,wg,wb,shadow,highlight,contrast,sat,vib;};
kernel void edit(device const packed_float3 *src [[buffer(0)]],device packed_float3 *dst [[buffer(1)]],
                 device const float *hs [[buffer(2)]],device const float *hl [[buffer(3)]],device const float *hr [[buffer(4)]],
                 constant EditParams& p [[buffer(5)]],uint i [[thread_position_in_grid]]) {
    if(i>=p.count)return;
    float3 a=linearRGB(src[i])*p.ev*float3(p.wr,p.wg,p.wb);
    float l=dot(a,LUMA),x=clamp(l,0.f,1.f),t=l*exp2(p.shadow*pow(1-x,3.f)+p.highlight*x*x);
    t=.18f*pow(max(t/.18f,1e-7f),p.contrast);
    float3 b=gammaRGB(a*(l>1e-7f?t/l:0.f));
    if(p.sat||p.vib){float3 z=toLab(b);float c=length(z.yz);z.yz*=1+clamp(c/.018f,0.f,1.f)*(p.sat+p.vib*clamp(1-c/.20f,0.f,1.f));b=fromLab(z);}
    if(p.ns||p.nl||p.nr){float3 z=toLab(b);float c=length(z.yz),ang=atan2(z.z,z.y),gate=clamp(c/.035f,0.f,1.f);
        c*=max(0.f,1+gate*hueValue(hs,p.ns,ang));z.x=clamp(z.x+gate*hueValue(hl,p.nl,ang),0.f,1.f);
        ang+=gate*hueValue(hr,p.nr,ang)*.0174532925199433f;z.yz=c*float2(cos(ang),sin(ang));b=fromLab(z);}
    dst[i]=packed_float3(b);
}
struct DetailParams {uint w,h;float amount;};
kernel void detail(device const packed_float3 *src [[buffer(0)]],device packed_float3 *dst [[buffer(1)]],
                   constant DetailParams& p [[buffer(2)]],uint i [[thread_position_in_grid]]) {
    if(i>=p.w*p.h)return;uint x=i%p.w,y=i/p.w;
    float3 v=src[i],a=src[(y?y-1:0)*p.w+x],b=src[min(p.h-1,y+1)*p.w+x],
        c=src[y*p.w+(x?x-1:0)],d=src[y*p.w+min(p.w-1,x+1)];
    dst[i]=packed_float3(clamp(v+p.amount*(v-(a+b+c+d+4*v)/8),0.f,1.f));
}
struct Weight {uint index;float w;};
struct ResizeParams {uint srcW,dstW,dstH,vertical;};
kernel void resizePass(device const packed_float3 *src [[buffer(0)]],device packed_float3 *dst [[buffer(1)]],
                       device const uint *offsets [[buffer(2)]],device const Weight *weights [[buffer(3)]],
                       constant ResizeParams& p [[buffer(4)]],uint i [[thread_position_in_grid]]) {
    if(i>=p.dstW*p.dstH)return;uint x=i%p.dstW,y=i/p.dstW,k=p.vertical?y:x;
    float3 value=0;for(uint j=offsets[k];j<offsets[k+1];j++){Weight a=weights[j];uint index=p.vertical?a.index*p.srcW+x:y*p.srcW+a.index;value+=float3(src[index])*a.w;}
    dst[i]=packed_float3(p.vertical?clamp(value,0.f,1.f):value);
}
struct HDRParams {uint count;float cap,scale,threshold,transition,strength;};
kernel void hdrPixels(device const packed_float3 *raw [[buffer(0)]],device const packed_float3 *styled [[buffer(1)]],
                      device uchar4 *sdr [[buffer(2)]],device half4 *hdr [[buffer(3)]],
                      constant HDRParams& p [[buffer(4)]],uint i [[thread_position_in_grid]]) {
    if(i>=p.count)return;float3 v=styled[i],l=linearRGB(v);
    float light=dot(l,LUMA),scene=dot(float3(raw[i]),LUMA)*p.scale,w=clamp((scene-p.threshold)/max(p.transition,1e-6f),0.f,1.f);
    w=w*w*(3-2*w);float gain=clamp((light+p.strength*w*max(scene-light,0.f))/max(light,1e-5f),1.f,p.cap);
    sdr[i]=uchar4(uchar3(rint(clamp(v,0.f,1.f)*255.f)),255);
    hdr[i]=half4(half3(clamp(l*gain,0.f,p.cap)),half(1));
}
)MSL";
