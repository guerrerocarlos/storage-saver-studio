#pragma once
#include "light_cuda.h"
#include <libraw/libraw.h>
#include <algorithm>
#include <mutex>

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
        }catch(const CudaFailure& e){
            stages.failure=e.what();
            return false;
        }catch(const std::bad_alloc&){
            stages.failure="Insufficient memory for CUDA RAW staging";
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
            RawCuda::Scale scale{};
            std::copy_n(gain,4,scale.gain);
            std::copy_n(black,4,scale.black);
            if(run("scale",[&]{
                RawCuda::scale(imgdata.image,size_t(s.iwidth)*s.iheight,scale);
            }))return;
        }
        LibRaw::scale_colors_loop(gain);
    }

    bool bayerPattern(RawCuda::Bayer &tile) {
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
        RawCuda::Bayer tile{};
        if(bayerPattern(tile) && run("bilinear",[&]{
            RawCuda::interpolate(imgdata.image,s.width,s.height,tile);
        }))return;
        LibRaw::lin_interpolate_loop(code,size);
    }

    void convert_to_rgb_loop(float matrix[3][4]) override {
        auto *data=get_internal_data_pointer();
        auto histogram=data->output_data.histogram;
        static_assert(LIBRAW_HISTOGRAM_SIZE==RawCuda::bins);
        if(histogram && imgdata.idata.colors==3 && !data->internal_output_params.raw_color){
            RawCuda::Matrix transform{};
            for(int i=0;i<3;++i)std::copy_n(matrix[i],3,transform.row[i]);
            auto &s=imgdata.sizes;
            if(run("camera_rgb",[&]{
                RawCuda::convert(imgdata.image,size_t(s.width)*s.height,transform,histogram);
            }))return;
        }
        LibRaw::convert_to_rgb_loop(matrix);
    }
public:
    LightRaw(std::mutex &lock,RawStages &report):deviceLock(lock),stages(report){}
};
