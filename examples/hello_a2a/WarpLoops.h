// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
#pragma once
#import <AVFoundation/AVFoundation.h>
#include <algorithm>
#include <cmath>
#include <vector>

// The recorder and pads share a canonical little-endian 24-bit stereo WAV.
// Each pad gets a private copy. Reverse, speed and edge fades never touch disk.
namespace warp {
static NSMutableData* wave(size_t frames, int rate=48000) {
    uint32_t bytes=uint32_t(frames*6);
    NSMutableData* data=[NSMutableData dataWithLength:44+bytes];
    uint32_t h[]={0x46464952,36+bytes,0x45564157,0x20746d66,16,0x20001,
                  uint32_t(rate),uint32_t(rate*6),0x180006,0x61746164,bytes};
    memcpy(data.mutableBytes,h,44);
    return data;
}
static void put24(uint8_t* dst, int32_t x) {
    dst[0]=x;dst[1]=x>>8;dst[2]=x>>16;
}
static NSData* stereo(const std::vector<float>& left,const std::vector<float>& right) {
    auto data=wave(left.size());
    auto dst=(uint8_t*)data.mutableBytes+44;
    for(size_t i=0;i<left.size();++i) {
        for(float x:{left[i],right[i]}) {
            put24(dst,std::lround(8388607*std::clamp(x,-1.f,1.f)));
            dst+=3;
        }
    }
    return data;
}
static NSArray* peaks(NSData* data) {
    if(data.length<50)return @[];
    auto src=(const uint8_t*)data.bytes+44;
    size_t n=(data.length-44)/6;
    NSMutableArray* levels=[NSMutableArray array];
    for(size_t bin=0;bin<320;bin++){
        int peak=0;
        for(size_t i=n*bin/320;i<n*(bin+1)/320;i++) for(int c:{0,3}){
            auto p=src+i*6+c;
            peak=std::max(peak,std::abs(p[0]+256*p[1]+65536*int8_t(p[2])));
        }
        [levels addObject:@(std::lround(100*std::sqrt(peak/8388608.)))];
    }
    return levels;
}
static NSData* chop(NSData* data, int pad, bool reverse, int rate, double start=0, double end=0) {
    if(data.length<44+6*8 || pad<0 || pad>8) return nil;
    size_t n=(data.length-44)/6;
    size_t a=pad?n*(pad-1)/8:0, b=pad?n*pad/8:n;
    if(pad && start>=0 && end<=1 && end>start) {
        a=std::lround(start*n);b=std::lround(end*n);
        if(b<=a+1)return nil;
    }
    auto result=wave(b-a,rate);
    auto src=(const uint8_t*)data.bytes+44;
    auto dst=(uint8_t*)result.mutableBytes+44;
    for(size_t i=0;i<b-a;++i) {
        auto p=src+6*(reverse?b-1-i:a+i);
        size_t edge=std::min(i,b-a-1-i);
        if(edge>=120) memcpy(dst,p,6);
        else for(int ch:{0,3}) {
            int32_t x=p[ch]+256*p[ch+1]+65536*int8_t(p[ch+2]);
            put24(dst+ch,int32_t(x*double(edge)/120));
        }
        dst+=6;
    }
    return result;
}
}
