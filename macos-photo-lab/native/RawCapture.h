#pragma once
#import <Foundation/Foundation.h>
#include <libraw/libraw.h>
#include <algorithm>
#include <cmath>

namespace capture {
// LibRaw calls us while the original file is already open. Keep standard
// capture values only. Never follow TIFF offsets or save MakerNote payloads.
// Each value starts with the TIFF type, followed by big-endian components.
inline void tag(void *context,int id,int type,int count,unsigned order,void *stream,INT64) {
    if (!stream || count<1 || count>256 || (order!=0x4949 && order!=0x4d4d)) return;
    int expected=0, elements=1;
    switch (id) {
        case 0x9000: case 0xa000: expected=7; elements=4; break; // EXIF and Flashpix version
        case 0x9003: case 0x9004: expected=2; elements=20; break; // original and digitized dates
        case 0x9010: case 0x9011: case 0x9012: expected=2; elements=7; break; // UTC offsets
        case 0x9290: case 0x9291: case 0x9292: // fractions of a second
        case 0x8824: case 0xa420: case 0xa430: case 0xa431: // sensitivity, identifiers
        case 0xa433: case 0xa434: case 0xa435: // lens make, model and serial
            expected=2; elements=count; break;
        case 0x8822: case 0x8827: case 0x8830: // exposure program, ISO, sensitivity type
        case 0x9207: case 0x9208: case 0x9209: // metering, light source, flash
        case 0xa210: case 0xa217: // focal plane units, sensing method
        case 0xa402: case 0xa403: case 0xa405: case 0xa406: case 0xa407:
        case 0xa408: case 0xa409: case 0xa40a: case 0xa40c: case 0xa460:
            expected=3; break;
        case 0x8831: case 0x8832: case 0x8833: case 0x8834: case 0x8835:
            expected=4; break;
        case 0xa432: expected=5; elements=4; break; // lens specification
        case 0x829a: case 0x829d: case 0x9202: case 0x9205: case 0x9206: case 0x920a:
        case 0x9401: case 0x9402: case 0x9404: // humidity, pressure, acceleration
        case 0xa20b: case 0xa20e: case 0xa20f: case 0xa215: case 0xa404:
            expected=5; break;
        case 0x9201: case 0x9203: case 0x9204: // shutter, brightness, exposure bias
        case 0x9400: case 0x9403: case 0x9405: // temperature, depth, camera elevation
            expected=10; break;
        default: return;
    }
    if (type!=expected || count!=elements) return;
    NSMutableDictionary *fields=(__bridge NSMutableDictionary *)context;
    if (fields[@(id)]) return;
    auto file=static_cast<LibRaw_abstract_datastream *>(stream);
    const int unit=(type==2 || type==7)?1:type==3?2:4;
    const int length=count*(type==5 || type==10?8:unit);
    uint8_t data[257]={(uint8_t)type};
    auto pos=file->tell();
    if (pos<0) return;
    int read=file->read(data+1,1,length);
    file->seek(pos,SEEK_SET);
    if (read!=length) return;
    if (type==7) {
        for (int i=1;i<=length;i++) if (data[i]<'0' || data[i]>'9') return;
    } else if (type==2) {
        if (data[length]!=0 || !data[1]) return;
        for (int i=1;i<length;i++) if (data[i]<32 || data[i]>126) return;
        if (id>=0x9010 && id<=0x9012) {
            if ((data[1]!='+' && data[1]!='-') || data[4]!=':') return;
            for (int i : {2,3,5,6}) if (data[i]<'0' || data[i]>'9') return;
            if (data[5]>'5' || (data[2]-'0')*10+data[3]-'0'>23) return;
        }
    } else if (order==0x4949) {
        for (int i=1;i<=length;i+=unit) std::reverse(data+i,data+i+unit);
    }
    if (type==5 || type==10) {
        for (int i=5;i<=length;i+=8) if (!(data[i]|data[i+1]|data[i+2]|data[i+3])) return;
    }
    fields[@(id)]=[NSData dataWithBytes:data length:length+1];
}

template<size_t N> static NSString *text(const char (&field)[N]) {
    return [[NSString alloc] initWithBytes:field length:strnlen(field,N) encoding:NSUTF8StringEncoding] ?: @"";
}

inline NSDictionary *properties(const libraw_data_t &raw,NSDictionary *entries) {
    const auto &info=raw.idata;
    const auto &other=raw.other;
    const auto &lens=raw.lens;
    NSMutableDictionary *result=[@{@"Entries":entries,
        @"{TIFF}":@{@"Make":text(info.make),@"Model":text(info.model),
                    @"Artist":text(other.artist),@"ImageDescription":text(other.desc)},
        @"{Exif}":@{@"LensMake":text(lens.LensMake),@"LensModel":text(lens.Lens),
                    @"LensSerialNumber":text(lens.LensSerial),@"BodySerialNumber":text(raw.shootinginfo.BodySerial)}
    } mutableCopy];
    const auto &gps=other.parsed_gps;
    if (gps.gpsparsed && (gps.latref=='N'||gps.latref=='S') && (gps.longref=='E'||gps.longref=='W')) {
        auto degrees=[](const float *v){return v[0]+v[1]/60.+v[2]/3600.;};
        double lat=degrees(gps.latitude),lon=degrees(gps.longitude);
        if (lat>=0 && lat<=90 && lon>=0 && lon<=180)
            result[@"{GPS}"]=@{@"Latitude":@(lat),@"Longitude":@(lon),
                @"LatitudeRef":gps.latref=='N'?@"N":@"S",@"LongitudeRef":gps.longref=='E'?@"E":@"W"};
    }
    if (info.xmpdata && info.xmplen && info.xmplen<=4*1024*1024)
        result[@"XMP"]=[NSData dataWithBytes:info.xmpdata length:strnlen(info.xmpdata,info.xmplen)];
    return result;
}
}
