// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
#import "HelloA2aProcessor.h"
#import "MagentaAudioFile.h"
#include <iostream>
#include "WarpProbe.h"
#include <fstream>
using namespace hello_a2a;
int main(int argc, char **argv) {
 @autoreleasepool {
    if(argc!=8 && argc!=9) {std::cerr<<"home input source reference-or-dash mode seconds output [callback-samples]\n";return 1;}
    HelloA2aProcessor p;
    HelloA2aProcessor::Config c;
    c.model_dir=std::string(argv[1])+"/models/mrt3_base";
    c.resources_dir=std::string(argv[1])+"/resources";
    c.audio_encoder_path=c.resources_dir+"/spectrostream/spectrostream_encoder_step.mlxfn";
    c.input_file_path=argv[2]; c.role_conditioning=true; c.dad_alpha=true; c.distilled=true;
    std::string mode=argv[5];
    p.io_offset_frames()=6; p.paused()=true; p.force_silence()=false;
    p.target_role()=2;
    if(mode=="plain") {
        p.warpPatch.fixed=false; p.set_style_resolution(4); p.coarse_style()=-.7;
        p.fine_style()=-.7; p.cfg_role()=3.6; p.cfg_musiccoca()=1.4; p.temperature()=1;
    } else if(mode=="model") {p.warpPatch.bite=0;p.warpPatch.alloy=0;}
    else if(mode=="hard") {p.warpPatch.bite=.63;p.warpPatch.alloy=.58;p.fine_style()=-1;}
    if (mode=="bend" || mode=="bend-paced") p.warpPatch.latent=.46f;
    p.live_input_style()=0;
    auto err=mode=="map"?std::string{}:p.init(c);
    if(!err.empty()){std::cerr<<err;return 2;}
    magentart::core::MLXEngine engine;
    if(!engine.init_assets(c.resources_dir.c_str(),"musiccoca")) return 3;
    std::vector<int> a,b;
    std::vector<float> audio;
    auto read=[&](const char* path,std::vector<int>& tok){
        return MagentaReadAudioPromptSamples([NSURL fileURLWithPath:[NSString stringWithUTF8String:path]],audio)
            && warp::encode(engine,audio,tok);
    };
    warp::Modes m{};
    if (std::string(argv[3]).starts_with("text:")) {
        engine.set_use_musiccoca_mapper(false);
        engine.set_text_prompt(argv[3]+5);
        for (int k=0;k<1000 && engine.get_text_encoder_status()!=2;++k) {
            if(engine.get_text_encoder_status()==3)return 16;
            std::this_thread::sleep_for(std::chrono::milliseconds(20));
        }
        a=engine.get_musiccoca_tokens();
        if(!warp::validCodes(a))return 17;
    } else if (std::string(argv[3]).ends_with(".json")) {
        NSData* data=[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[3]]];
        if (!data) return 4;
        NSDictionary* preset=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        for (NSNumber* token in preset[@"tokens"]) a.push_back(token.intValue);
        if (a.size()!=12) return 4;
    } else {
        if(!read(argv[3],a)) return 4;
        m=warp::analyse(audio);
    }
    p.warpPatch.setModes(m);
    std::cout<<"MODES "<<m[0]<<" "<<m[1]<<" "<<m[2]<<std::endl;
    if(std::string(argv[4])!="-"){
        if(!read(argv[4],b))return 5;
        p.warpPatch.setReference(b);
        std::cout<<"CONTRAST ";for(int t:b) std::cout<<t<<" "; std::cout<<std::endl;
    }
    warp::Codes luckyCodes;
    if (mode=="map" || mode.starts_with("probe") || mode.starts_with("lucky")) {
        NSString* folder=[[NSString stringWithUTF8String:argv[2]] stringByDeletingLastPathComponent];
        NSString* path=[folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"presets/presets.json"];
        NSData* data=[NSData dataWithContentsOfFile:path];
        if(!data)return 11;
        NSArray* groups=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        std::vector<warp::Codes> library;
        std::vector<std::string> titles;
        for(NSDictionary* group in groups) for(NSDictionary* item in group[@"presets"]) {
            warp::Codes codes;
            for(NSNumber* n in item[@"tokens"])codes.push_back(n.intValue);
            library.push_back(codes);
            titles.emplace_back([item[@"title"] UTF8String]);
        }
        if (mode=="map" || mode.starts_with("probe")) {
            int id=mode=="map"?0:atoi(mode.c_str()+5);
            if(id<0 || id>9)return 18;
            std::cout<<"A "; for(int n:a)std::cout<<n<<" ";std::cout<<std::endl;
            for(int i=1;i<=9;++i) {
                if(id && i!=id) continue;
                auto result=warp::probe(engine,a,library,b,12,(i-1)/3,(i-1)%3+1);
                if(result.codes.empty()) {std::cerr<<"Unavailable "<<i<<std::endl;return 19;}
                std::cout<<"PROBE "<<i<<" "<<result.similarity<<" "<<result.guide;
                for(int n:result.codes)std::cout<<" "<<n;
                std::cout<<std::endl;
                luckyCodes=result.codes;
            }
            if(mode=="map")return 0;
            p.warpPatch.bite=0;
            p.warpPatch.alloy=0;
        } else {
            std::vector<warp::Codes> recent;
            int rolls=std::clamp(atoi(mode.c_str()+5),1,6);
            for(int i=1;i<=rolls;i++) {
                auto r=warp::lucky(engine,a,library,recent,12,633+i);
                if(r.codes.empty())return 12;
                std::cout<<"LUCKY "<<i<<" "<<titles[r.index]<<" cosine="<<r.similarity<<std::endl;
                luckyCodes=r.codes;
                recent.push_back(r.codes);
            }
        }
        p.warpPatch.setLucky(a,luckyCodes);
    }
    p.set_style_tokens(a);
    p.set_style_variant(0);
    const bool paced=mode=="paced" || mode=="bend-paced";
    const size_t callback=argc==9 ? std::atoi(argv[8]) : 480;
    if (!callback || callback>1920 || 1920%callback) return 14;
    std::vector<float> playback;
    if (paced) playback.reserve(2*48000);
    if(paced) p.start_and_prime(); else p.start();
    p.paused()=false;
    float buffer[1920]; std::vector<double> times;
    int seconds=atoi(argv[6]);
    auto start=std::chrono::steady_clock::now();
    size_t underruns=0,tick=0;
    while(p.export_seconds()<(size_t)seconds) {
        if (paced) {
            const auto deadline=start+std::chrono::nanoseconds(tick*callback*1000000000ULL/48000);
            std::this_thread::sleep_until(deadline);
            ++tick;
            if (p.ring_L().available()>=callback && p.ring_R().available()>=callback) {
                p.ring_L().read(buffer,callback);p.ring_R().read(buffer,callback);
                if (playback.size()+callback<=playback.capacity())
                    playback.insert(playback.end(),buffer,buffer+callback);
                if (tick%(1920/callback)==0) times.push_back(p.metrics().frame_ms.load());
            } else ++underruns;
            if(tick*callback>size_t(seconds+4)*48000) return 7;
            continue;
        }
        if(p.ring_L().available()>=1920 && p.ring_R().available()>=1920) {
            p.ring_L().read(buffer,1920); p.ring_R().read(buffer,1920);
            times.push_back(p.metrics().frame_ms.load());
        } else std::this_thread::sleep_for(std::chrono::microseconds(400));
        if(std::chrono::duration<double>(std::chrono::steady_clock::now()-start).count()>seconds*4+10) return 6;
    }
    p.paused()=true;
    std::vector<const float*> il,ir,ol,orr;
    size_t n=p.export_snapshot(il,ir,ol,orr);
    if (paced && n>=48000) {
        // File playback sends the mono model mix to R. Ignore priming
        // frames, then verify the recorder heard that exact performance.
        bool matched=false;
        for (size_t skip=0; skip+48000<=playback.size() && !matched; skip+=1920) {
            matched=true;
            for (size_t i=0; i<48000; ++i) {
                if (playback[i+skip] != .5f*(ol[0][i]+orr[0][i])) { matched=false; break; }
            }
        }
        if (!matched) { std::cerr<<"Playback/export mismatch\n"; return 15; }
        std::cout<<"PLAYBACK MATCHES EXPORT, callback="<<callback<<std::endl;
    }
    std::ofstream out(argv[7],std::ios::binary);
    for(size_t i=0;i<std::min(n,(size_t)seconds*48000);++i) {
       size_t k=i/p.kExportBlockSamples,s=i%p.kExportBlockSamples;
       float row[3]={il[k][s],ol[k][s],orr[k][s]};out.write((char*)row,sizeof(row));
    }
    out.close();
    std::sort(times.begin(),times.end());
    std::cout<<"STATS n="<<n<<" median_ms="<<times[times.size()/2]<<" p95_ms="<<times[times.size()*95/100]<<" max_ms="<<times.back()<<" reference="<<b.size()<<" underruns="<<underruns<<" stable="<<(p.get_preset_tokens()==a)<<std::endl;
    std::vector<int> active,encoded;
    p.get_current_mulan_tokens(active,encoded);
    std::cout<<"ACTIVE ";for (auto v:active) std::cout<<v<<" ";std::cout<<std::endl;
    if(p.warpPatch.latent!=0 && (p.warpPatch.latentStatus!=1 || active==a)) return 10;
    if(!luckyCodes.empty() && (active!=luckyCodes || p.get_preset_tokens()!=a))return 13;
    p.stop();return 0;
 }
}
