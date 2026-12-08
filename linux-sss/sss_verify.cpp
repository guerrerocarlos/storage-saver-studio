// Portable independent validation for RAW-derived Ultra HDR JPEG.
// Does not render the RAW, and never modifies either input.
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <iomanip>
#include <memory>
#include <stdexcept>
#include <vector>
#include <setjmp.h>
#include <libraw/libraw.h>
#include <jpeglib.h>
#include "ultrahdr_api.h"
static int even(double x,int cap){return std::max(2,std::min(int(2*nearbyint(x/2)),cap/2*2));}
static void check(uhdr_error_info_t e){if(e.error_code!=UHDR_CODEC_OK)throw std::runtime_error(e.has_detail?e.detail:"HDR decode failure");}
struct Error {jpeg_error_mgr base;jmp_buf jump;char message[JMSG_LENGTH_MAX];};
static void jpegError(j_common_ptr c){auto e=reinterpret_cast<Error*>(c->err);(*c->err->format_message)(c,e->message);longjmp(e->jump,1);}
static void decodeJPEG(const std::vector<unsigned char>& bytes,int w,int h){
    jpeg_decompress_struct c{};Error err{};c.err=jpeg_std_error(&err.base);err.base.error_exit=jpegError;
    unsigned char *row=nullptr;unsigned char *icc=nullptr;unsigned int iccSize=0;
    if(setjmp(err.jump)){free(row);free(icc);jpeg_destroy_decompress(&c);throw std::runtime_error(err.message);}
    jpeg_create_decompress(&c);jpeg_mem_src(&c,bytes.data(),bytes.size());jpeg_save_markers(&c,JPEG_APP0+2,65535);
    jpeg_read_header(&c,TRUE);
    if(c.image_width!=unsigned(w)||c.image_height!=unsigned(h)||!jpeg_read_icc_profile(&c,&icc,&iccSize)||!iccSize){
        free(icc);jpeg_destroy_decompress(&c);throw std::runtime_error("JPEG dimensions or ICC mismatch");
    }
    free(icc);icc=nullptr;c.out_color_space=JCS_RGB;jpeg_start_decompress(&c);
    row=static_cast<unsigned char*>(malloc(size_t(c.output_width)*c.output_components));
    if(!row){jpeg_destroy_decompress(&c);throw std::bad_alloc();}
    while(c.output_scanline<c.output_height){JSAMPROW p=row;jpeg_read_scanlines(&c,&p,1);}
    jpeg_finish_decompress(&c);free(row);bool warn=err.base.num_warnings!=0;jpeg_destroy_decompress(&c);if(warn)throw std::runtime_error("JPEG decode warning");
}
static float half(uint16_t v){
    unsigned e=(v>>10)&31,m=v&1023;
    if(e==31)return m?NAN:(v&32768?-INFINITY:INFINITY);
    float a=e?std::ldexp(float(1024+m),int(e)-25):std::ldexp(float(m),-24);
    return v&32768?-a:a;
}
int main(int argc,char **argv){
    try{
        if(argc!=5)throw std::runtime_error("Usage: sss-verify RAW JPEG BOX_WIDTH BOX_HEIGHT");
        int bw=std::stoi(argv[3]),bh=std::stoi(argv[4]);if(bw<2||bh<2)throw std::runtime_error("Invalid target box");
        auto raw=std::make_unique<LibRaw>();if(raw->open_file(argv[1])!=LIBRAW_SUCCESS)throw std::runtime_error("Cannot probe source RAW");
        auto s=raw->imgdata.sizes;int w=s.width,h=s.height;
        auto crop=s.raw_inset_crops[0];if(s.flip==0&&crop.cwidth&&crop.cheight){int x=int(crop.cleft)-s.left_margin,y=int(crop.ctop)-s.top_margin;if(x>=0&&y>=0&&x+crop.cwidth<=w&&y+crop.cheight<=h){w=crop.cwidth;h=crop.cheight;}}
        else if(s.flip==5||s.flip==6)std::swap(w,h);
        if(w<2||h<2)throw std::runtime_error("Invalid RAW geometry");
        double scale=std::min({1.,double(bw)/w,double(bh)/h});w=even(w*scale,std::min(w,bw));h=even(h*scale,std::min(h,bh));raw.reset();
        std::ifstream f(argv[2],std::ios::binary);if(!f)throw std::runtime_error("Cannot open JPEG");
        std::vector<unsigned char> bytes{std::istreambuf_iterator<char>(f),std::istreambuf_iterator<char>()};
        if(bytes.empty())throw std::runtime_error("Empty JPEG");
        decodeJPEG(bytes,w,h);
        auto dec=std::unique_ptr<uhdr_codec_private_t,decltype(&uhdr_release_decoder)>(uhdr_create_decoder(),uhdr_release_decoder);
        if(!dec)throw std::runtime_error("Cannot create decoder");
        uhdr_compressed_image_t input{};input.data=bytes.data();input.data_sz=input.capacity=bytes.size();input.cg=UHDR_CG_UNSPECIFIED;input.ct=UHDR_CT_UNSPECIFIED;input.range=UHDR_CR_UNSPECIFIED;
        check(uhdr_dec_set_image(dec.get(),&input));check(uhdr_dec_set_out_img_format(dec.get(),UHDR_IMG_FMT_64bppRGBAHalfFloat));check(uhdr_dec_set_out_color_transfer(dec.get(),UHDR_CT_LINEAR));check(uhdr_dec_set_out_max_display_boost(dec.get(),100.f));check(uhdr_dec_probe(dec.get()));
        if(uhdr_dec_get_image_width(dec.get())!=w||uhdr_dec_get_image_height(dec.get())!=h||!uhdr_dec_get_gainmap_image(dec.get()))throw std::runtime_error("Missing HDR gain map or incorrect dimensions");
        check(uhdr_decode(dec.get()));auto image=uhdr_get_decoded_image(dec.get());
        if(!image||!image->planes[0]||image->w!=unsigned(w)||image->h!=unsigned(h))throw std::runtime_error("Invalid decoded HDR geometry");
        auto pixels=static_cast<const uint16_t*>(image->planes[0]);float peak=0;
        // Same stride-8 validation sample as the existing production verifier.
        for(int y=0;y<h;y+=8)for(int x=0;x<w;x+=8)for(int c=0;c<3;c++){float v=half(pixels[(size_t(y)*image->stride[0]+x)*4+c]);if(!std::isfinite(v))throw std::runtime_error("Nonfinite HDR pixel");peak=std::max(peak,v);}
        std::cout<<"{\"width\":"<<w<<",\"height\":"<<h<<",\"hdr_peak\":"<<std::setprecision(9)<<peak<<",\"bytes\":"<<bytes.size()<<"}\n";return 0;
    }catch(const std::exception& e){std::cerr<<"sss-verify: "<<e.what()<<'\n';return 1;}
}
