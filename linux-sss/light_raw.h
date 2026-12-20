#pragma once
#include "light_gpu.h"
#include <libraw/libraw.h>
#include <algorithm>
#include <mutex>
#include <climits>

// LibRaw still owns sensor decoding, calibration, algorithm selection and the
// order of its processing steps. Override only loops with matching semantics.
class LightRaw final : public LibRaw {
    std::mutex &deviceLock;
    RawStages &stages;

    template<class F> bool run(const char *name,F operation) {
        if(!stages.failure.empty())return false;
        try {
            std::lock_guard<std::mutex> lock(deviceLock);
            operation();
        }catch(const GpuFailure& e){
            stages.failure=e.what();
            return false;
        }catch(const std::bad_alloc&){
            stages.failure="Insufficient memory for GPU RAW staging";
            return false;
        }
        stages.completed.emplace_back(name);
        return true;
    }

    void scale_colors_loop(float gain[4]) override {
        auto &s=imgdata.sizes;
        auto &black=imgdata.color.cblack;
        // Keep repeating sensor-specific black maps in the original loop.
        if(!(black[4] && black[5])){
            RawGPU::Scale scale{};
            std::copy_n(gain,4,scale.gain);
            std::copy_n(black,4,scale.black);
            if(run("scale",[&]{
                RawGPU::scale(imgdata.image,size_t(s.iwidth)*s.iheight,scale);
            }))return;
        }
        LibRaw::scale_colors_loop(gain);
    }

    bool bayerPattern(RawGPU::Bayer &tile) {
        if(imgdata.idata.filters<=1000 || imgdata.idata.colors!=3)return false;
        for(int y=0;y<8;++y)for(int x=0;x<2;++x){
            int &channel=tile.color[(y%2)*2+x];
            if(y<2)channel=fcol(y,x);
            else if(channel!=fcol(y,x))return false;
        }
        // RGGB, BGGR, GRBG or GBRG, including cropped sensor origins.
        for(int red=0;red<4;++red)
            if(tile.color[red]==0 && tile.color[red^3]==2 &&
               tile.color[red^1]==1 && tile.color[red^2]==1)return true;
        return false;
    }

    void lin_interpolate_loop(int *code,int size) override {
        auto &s=imgdata.sizes;
        RawGPU::Bayer tile{};
        if(bayerPattern(tile) && run("bilinear",[&]{
            RawGPU::interpolate(imgdata.image,s.width,s.height,tile);
        }))return;
        LibRaw::lin_interpolate_loop(code,size);
    }

    RawFilter filter{0,65535,LIBRAW_MINOR_VERSION==22};
    bool blend=false;

    // LibRaw calls this in place of median_filter, immediately before its
    // highlight pass. Only defer work when no geometric or ICC operation
    // intervenes. Both filters then share the camera RGB upload and readback.
    void postInterpolate() {
        auto &p=imgdata.params;
        bool median=!imgdata.idata.is_foveon && imgdata.idata.colors==3 && p.med_passes>0;
        auto *data=get_internal_data_pointer();
        if(imgdata.idata.colors!=3 || data->internal_output_params.fuji_width ||
           p.camera_profile || p.highlight>2 || !stages.failure.empty()){
            if(median)median_filter();
            return;
        }
        if(median)filter.passes=p.med_passes;
        if(p.highlight==2){
            for(int c=0;c<3;++c){
                float gain=imgdata.color.pre_mul[c];
                if(!(gain>=0)){
                    if(median)median_filter();
                    filter.passes=0;
                    return;
                }
                if(gain<1)filter.limit=std::min(filter.limit,int(65535.f*gain));
            }
            blend=true;
            p.highlight=0;
        }
    }

    void convert_to_rgb_loop(float matrix[3][4]) override {
        if(blend)imgdata.params.highlight=2;
        auto *data=get_internal_data_pointer();
        auto histogram=data->output_data.histogram;
        static_assert(LIBRAW_HISTOGRAM_SIZE==RawGPU::bins);
        if(histogram && imgdata.idata.colors==3 && !data->internal_output_params.raw_color){
            RawGPU::Matrix transform{};
            for(int i=0;i<3;++i)std::copy_n(matrix[i],3,transform.row[i]);
            auto &s=imgdata.sizes;
            if(run("camera_rgb",[&]{
                RawGPU::convert(imgdata.image,s.width,s.height,filter,transform,histogram);
            })){
                if(filter.passes)stages.completed.insert(stages.completed.end()-1,"median");
                if(blend)stages.completed.insert(stages.completed.end()-1,"highlight_blend");
                return;
            }
        }
        // Device failures leave the unfiltered image intact.
        if(filter.passes)median_filter();
        if(blend)blend_highlights();
        LibRaw::convert_to_rgb_loop(matrix);
    }
public:
    // Match LibRaw copy_mem_image's white point, then apply its 16-bit LUT on
    // the GPU. Leave rotations, exotic sensor geometry and formats to LibRaw.
    bool prepareDirect() {
        auto &s=imgdata.sizes;
        auto &params=imgdata.params;
        auto *internal=get_internal_data_pointer();
        auto hist=internal->output_data.histogram;
        if(!hist || !imgdata.image || imgdata.idata.colors!=3 || params.output_bps!=16 ||
           s.flip!=0 || internal->internal_output_params.fuji_width || s.pixel_aspect!=1 ||
           !s.width || !s.height || size_t(s.width)*s.height>INT_MAX)return false;
        int white=RawGPU::bins;
        if(!params.no_auto_bright && !(params.highlight & ~2)){
            int threshold=int(s.width*s.height*params.auto_bright_thr);
            white=32;
            for(int c=0;c<3;++c){
                int tail=0;
                for(int i=RawGPU::bins-1;i>white;--i){
                    tail+=hist[c][i];
                    if(tail>threshold){white=i;break;}
                }
            }
        }
        gamma_curve(params.gamm[0],params.gamm[1],2,int((white*8)/params.bright));
        return true;
    }

    LightRaw(std::mutex &lock,RawStages &report):deviceLock(lock),stages(report){
#if LIBRAW_MAJOR_VERSION == 0 && (LIBRAW_MINOR_VERSION == 21 || LIBRAW_MINOR_VERSION == 22)
        callbacks.post_interpolate_cb=[](void *ctx){
            static_cast<LightRaw*>(static_cast<LibRaw*>(ctx))->postInterpolate();
        };
#endif
    }
};
