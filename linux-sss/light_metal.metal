// build-light.sh prepends light_pixels.h so the three backends share LightStyle.
kernel void scaleSamples(device ushort4 *image,constant float4 &gain,constant uint4 &black,
                         uint i [[thread_position_in_grid]]) {
    ushort4 v=image[i];
    float4 scaled=clamp((float4(v)-float4(black))*gain,0.f,65535.f);
    image[i]=select(ushort4(scaled),ushort4(0),v==0);
}

kernel void bilinear(const device ushort4 *src,device ushort4 *dst,constant uint2 &size,
                     constant int4 &tile,uint i [[thread_position_in_grid]]) {
    uint w=size.x,x=i%w,y=i/w;
    ushort4 v=src[i];
    if(x && y && x+1<w && y+1<size.y){
        int phase=(y%2)*2+x%2,center=tile[phase];
        uint4 horizontal=uint4(src[i-1])+uint4(src[i+1]);
        uint4 vertical=uint4(src[i-w])+uint4(src[i+w]);
        if(center==1){
            int h=tile[phase^1],k=tile[phase^2];
            v[h]=horizontal[h]/2;
            v[k]=vertical[k]/2;
        }else{
            int k=2-center;
            v[1]=(horizontal[1]+vertical[1])/4;
            v[k]=(uint(src[i-w-1][k])+src[i-w+1][k]+src[i+w-1][k]+src[i+w+1][k])/4;
        }
    }
    dst[i]=v;
}

kernel void medianChroma(const device ushort4 *src,device ushort4 *dst,constant uint2 &size,
                         uint i [[thread_position_in_grid]]) {
    uint w=size.x,x=i%w,y=i/w;
    ushort4 v=src[i];
    if(x && y && x+1<w && y+1<size.y){
        int2 values[9];
        int n=0;
        for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx){
            ushort4 p=src[i+dy*w+dx];
            int2 t=int2(p.rb)-int(p.g);
            for(int k=0;k<n;++k){
                int2 small=min(values[k],t);
                t=max(values[k],t);
                values[k]=small;
            }
            values[n++]=t;
        }
        v.rb=ushort2(clamp(values[4]+int(v.g),0,65535));
    }
    dst[i]=v;
}

kernel void cameraRGB(device ushort4 *image,constant float4 *matrix,device atomic_uint *hist,
                      constant RawFilter &filter,
                      uint i [[thread_position_in_grid]]) {
    float3 raw=float3(image[i].xyz);
    RGB v=blendClipped(RGB{raw.x,raw.y,raw.z},filter);
    for(int c=0;c<3;++c){
        float4 m=matrix[c];
        ushort n=ushort(clamp(m.x*v.r+m.y*v.g+m.z*v.b,0.f,65535.f));
        image[i][c]=n;
        atomic_fetch_add_explicit(hist+c*8192+(n>>3),1u,memory_order_relaxed);
    }
}

kernel void linearRGB(const device ushort *src,device packed_float3 *dst,const device ushort *curve,
                      constant uint3 &dims,uint i [[thread_position_in_grid]]) {
    uint j=(i/dims.x*dims.y+i%dims.x)*dims.z;
    ushort3 v=ushort3(src[j],src[j+1],src[j+2]);
    if(dims.z==4)v=ushort3(curve[v.x],curve[v.y],curve[v.z]);
    dst[i]=float3(v)/65535.f;
}

kernel void resample(const device packed_float3 *src,device packed_float3 *dst,
                     const device int *offsets,const device Weight *taps,constant uint3 &dims,
                     uint i [[thread_position_in_grid]]) {
    uint x=i%dims.x,y=i/dims.x,axis=dims.z?y:x;
    float3 sum=0;
    for(int k=offsets[axis];k<offsets[axis+1];++k){
        Weight t=taps[k];
        sum+=float3(src[dims.z?t.index*dims.y+x:y*dims.y+t.index])*t.w;
    }
    dst[i]=dims.z?saturate(sum):sum;
}

kernel void sampleMeter(const device packed_float3 *src,device float2 *points,
                        constant uint3 &dims,uint i [[thread_position_in_grid]]) {
    uint step=dims.z,x=step/2+(i%dims.y)*step,y=step/2+(i/dims.y)*step;
    float3 v=src[y*dims.x+x];
    points[i]=saturate(float2(lum(RGB{v.r,v.g,v.b}),max(v.r,max(v.g,v.b))));
}

inline packed_uchar3 packRGB(float3 v) { return uchar3(rint(saturate(v)*255.f)); }

kernel void stylePixels(device packed_float3 *image,device packed_uchar3 *packed,
                       constant StyleParameters &settings,const device float *tone,
                       const device float *gamma,constant uint &detail,uint i [[thread_position_in_grid]]) {
    LightStyle style;
    style.params=settings;
    style.tone=tone;
    style.gamma=gamma;
    float3 v=image[i];
    RGB b=style.apply(RGB{v.r,v.g,v.b});
    v=float3(b.r,b.g,b.b);
    if(detail)image[i]=v;
    else packed[i]=packRGB(v);
}

kernel void detailPixels(const device packed_float3 *image,device packed_uchar3 *packed,
                         constant uint2 &size,constant float &amount,uint i [[thread_position_in_grid]]) {
    uint w=size.x,x=i%w,y=i/w;
    float3 v=image[i],a=image[y?i-w:i],b=image[y+1<size.y?i+w:i];
    float3 c=image[x?i-1:i],d=image[x+1<w?i+1:i];
    packed[i]=packRGB(v+amount*(v-(a+b+c+d+4*v)/8));
}
