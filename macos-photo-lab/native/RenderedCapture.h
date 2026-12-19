#pragma once
#include "RawCapture.h"
#include <avif/avif.h>
#include <fstream>
#include <memory>
#include <vector>

namespace capture {
// ImageIO can round rational values and omit environmental measurements.
// Read just IFD0's ExifIFD and reuse the RAW tag allowlist and validation.
inline void collectExif(NSMutableDictionary *fields,const uint8_t *data,size_t size) {
    if (size<8) return;
    const bool little=data[0]=='I' && data[1]=='I';
    if (!little && !(data[0]=='M' && data[1]=='M')) return;
    auto word=[&](size_t p)->unsigned {
        return little ? data[p]+256u*data[p+1] : data[p+1]+256u*data[p];
    };
    auto number=[&](size_t p)->unsigned {
        return little ? word(p)+(word(p+2)<<16) : word(p+2)+(word(p)<<16);
    };
    if (word(2)!=42) return;
    size_t offset=number(4);
    LibRaw_buffer_datastream stream(data,size);
    for (int depth=0;depth<2;depth++) {
        if (offset<8 || offset>size-2) return;
        const auto n=word(offset);
        if (n>(size-offset-2)/12) return;
        size_t child=0;
        for (size_t i=0;i<n;i++) {
            const size_t entry=offset+2+i*12;
            const auto id=word(entry),type=word(entry+2),count=number(entry+4);
            if (!depth) {
                if (id==0x8769 && type==4 && count==1) child=number(entry+8);
                continue;
            }
            if (!count || count>256) continue;
            const size_t unit=type==2 || type==7 ? 1 : type==3 ? 2 : type==4 ? 4 : 8;
            const size_t length=count*unit;
            const size_t pos=length<=4 ? entry+8 : number(entry+8);
            if (pos>size || length>size-pos || stream.seek(pos,SEEK_SET)!=0) continue;
            tag((__bridge void *)fields,id,type,count,little?0x4949:0x4d4d,&stream,0);
        }
        offset=child;
    }
}

// Only inspect container headers. Read the original XMP packet separately
// because ImageIO can replace explicit rights and creators with TIFF values.
inline void collectJPEG(NSMutableDictionary *fields,NSMutableDictionary *info,const char *path) {
    static const char xmp[]="http://ns.adobe.com/xap/1.0/";
    bool foundExif=false;
    std::ifstream file(path,std::ios::binary);
    if (file.get()!=255 || file.get()!=0xd8) return;
    while (file.get()==255) {
        int marker=file.get();
        while (marker==255) marker=file.get();
        if (marker<=0 || marker==0xda || marker==0xd9) return;
        const int high=file.get(),low=file.get();
        const int length=high*256+low-2;
        if (low<0 || length<0) return;
        if (marker!=0xe1 || length<14) {file.seekg(length,std::ios::cur);continue;}
        std::vector<uint8_t> payload(length);
        if (!file.read((char *)payload.data(),length)) return;
        if (!foundExif && !memcmp(payload.data(),"Exif\0\0",6)) {
            collectExif(fields,payload.data()+6,length-6);
            foundExif=true;
        } else if (!info[@"XMP"] && payload.size()>sizeof(xmp) && !memcmp(payload.data(),xmp,sizeof(xmp))) {
            info[@"XMP"]=[NSData dataWithBytes:payload.data()+sizeof(xmp) length:payload.size()-sizeof(xmp)];
        }
        if (foundExif && info[@"XMP"]) return;
    }
}

inline void collectAVIF(NSMutableDictionary *fields,NSMutableDictionary *info,const char *path) {
    std::unique_ptr<avifDecoder,decltype(&avifDecoderDestroy)> decoder(avifDecoderCreate(),avifDecoderDestroy);
    if (!decoder) return;
    if (avifDecoderSetIOFile(decoder.get(),path)!=AVIF_RESULT_OK ||
        avifDecoderParse(decoder.get())!=AVIF_RESULT_OK || !decoder->image) return;
    const auto &xmp=decoder->image->xmp;
    if (xmp.data && xmp.size && xmp.size<=4*1024*1024)
        info[@"XMP"]=[NSData dataWithBytes:xmp.data length:xmp.size];
    const auto &exif=decoder->image->exif;
    size_t offset=0;
    if (exif.data && avifGetExifTiffHeaderOffset(exif.data,exif.size,&offset)==AVIF_RESULT_OK && offset<exif.size)
        collectExif(fields,exif.data+offset,exif.size-offset);
}
}
