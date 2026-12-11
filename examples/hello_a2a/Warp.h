// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
#pragma once
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>
#include <atomic>
#include <mutex>
#include <numbers>
#include <magentart/mlx_engine.h>

namespace warp {
using Modes = std::array<float, 3>;
constexpr float tau = 2 * std::numbers::pi_v<float>;

// Analyse on the prompt worker only. Find persistent peaks in three bands
// using a tapered, overlapped bank of Goertzel filters. Never track the mic.
inline Modes analyse(const std::vector<float>& audio) {
    constexpr int n = 2048;
    Modes peaks{};
    float edges[] = {64, 340, 1280, 5400};
    std::array<float,n> win;
    for (int i=0;i<n;++i) win[i] = 0.5f - 0.5f*std::cos(tau*i/(n-1));
    for (int band=0;band<3;++band) {
        double best=0;
        for (double hz=edges[band];hz<edges[band+1];hz*=std::exp2(1./48)) {
            const double coeff=2*std::cos(tau*hz/16000);
            double sum=0;
            for (size_t j=0;j+n<=audio.size();j+=n/2) {
                double a=0,b=0;
                for (int i=0;i<n;++i) {
                    const double v=audio[j+i]*win[i]+coeff*a-b;
                    b=a; a=v;
                }
                sum+=std::log1p(std::max(0.,a*a+b*b-coeff*a*b));
            }
            if(sum>best) { best=sum; peaks[band]=hz; }
        }
    }
    return peaks;
}

inline bool encode(magentart::core::MLXEngine& engine, const std::vector<float>& audio,
                   std::vector<int>& tokens) {
    float embedding[magentart::core::kMusicCoCaEmbeddingDim];
    double energy=0;
    for(float x:audio) energy+=x*x;
    return !audio.empty() && std::isfinite(energy) && energy/audio.size()>1e-10
        && engine.encode_audio_embedding(audio.data(), audio.size(), embedding)
        && engine.quantize_musiccoca_embedding(embedding, tokens) && tokens.size()==12;
}

struct Patch {
    std::atomic<bool> fixed{true};
    std::atomic<float> latent{0};
    std::atomic<int> latentStatus{1};
    std::atomic<float> bite{0.25f}, alloy{0.21f};
    std::atomic<unsigned> revision{1};
    std::mutex lock;
    std::vector<int> reference = std::vector<int>(12,-1);
    std::vector<int> luckyRoot, luckyCodes;
    void setLucky(const std::vector<int>& root,const std::vector<int>& codes) {
        std::lock_guard guard(lock);
        luckyRoot=root;
        luckyCodes=codes;
        ++revision;
    }
    Modes modes{};
    void setReference(const std::vector<int>& tokens) {
        std::lock_guard guard(lock);
        reference = tokens.size()==12 ? tokens : std::vector<int>(12,-1);
        ++revision;
    }
    void setModes(Modes m) {
        std::lock_guard guard(lock);
        modes=m;
        ++revision;
    }
};

// Stereo-coherent, sideband-rich parallel path. No envelope follower, random
// process, delay or recirculation. Oscillators add no sound to silence.
class Imprint {
    Modes phase{}, increment{};
    float mix=0, drive=0, low[2]={};
    unsigned revision=0;
public:
    void process(Patch& patch,float* left,float* right,int count) {
        const auto rev=patch.revision.load();
        if (revision!=rev) {
            std::lock_guard guard(patch.lock);
            for (int i=0;i<3;i++) increment[i]=tau*patch.modes[i]/48000;
            revision=rev;
        }
        const float wet=(patch.fixed && increment[0]>0) ? patch.alloy.load() : 0;
        const float grit=patch.fixed ? patch.bite.load() : 0;
        if(!wet && !grit && !mix && !drive) return;
        for(int i=0;i<count;++i) {
            mix+=.002f*(wet-mix);
            drive+=.002f*(grit-drive);
            const float metal=0.82f*std::sin(phase[0]) + 0.59f*std::sin(phase[1]) + 0.42f*std::sin(phase[2]);
            for(int j=0;j<3;j++) {
                phase[j]+=increment[j];
                if(phase[j]>=tau) phase[j]-=tau;
            }
            for (int c=0;c<2;++c) {
                float& x=c?right[i]:left[i];
                low[c]+=.083f*(x-low[c]);
                float edge=x-low[c];
                float abrasion=.20f*std::tanh(12.f*edge + drive*40.f*edge);
                float y=x*(1-.46f*mix-.19f*drive)+mix*metal*x+drive*abrasion;
                if(std::abs(y)>.85f) y=std::copysign(.85f+.14f*std::tanh((std::abs(y)-.85f)/.14f),y);
                x=y;
            }
        }
        if(!wet && mix<1e-6f) mix=0;
        if(!grit && drive<1e-6f) drive=0;
    }
};
}
