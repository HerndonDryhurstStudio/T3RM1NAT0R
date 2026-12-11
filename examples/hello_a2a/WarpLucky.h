// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
#pragma once
#include <magentart/mlx_engine.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <numeric>
#include <random>
#include <vector>

namespace warp {
using Codes = std::vector<int>;
using Direction = std::array<float, 768>;

inline bool validCodes(const Codes& c) {
    return c.size()==12 && std::all_of(c.begin(), c.end(), [](int t){ return t>=0 && t<1024; });
}
inline float cosine(const Direction& a, const Direction& b) {
    return std::inner_product(a.begin(), a.end(), b.begin(), 0.f);
}
inline bool normalize(Direction& v) {
    float norm=std::sqrt(cosine(v,v));
    if (!(norm>1e-6f) || !std::isfinite(norm)) return false;
    for (float& x:v) x/=norm;
    return true;
}
inline bool direction(magentart::core::MLXEngine& engine, const Codes& c, Direction& v) {
    return validCodes(c) && engine.dequantize_musiccoca_tokens(c.data(),c.size(),v.data()) && normalize(v);
}

struct LuckyResult {
    Codes codes;
    size_t index=0;
    float similarity=0;
};

// Called only on the source worker. Always start at A, even after many rolls.
// Codebook IDs have no metric ordering. Compare reconstructed directions,
// then check the quantized result is still close to A and moved toward its guide.
inline LuckyResult lucky(magentart::core::MLXEngine& engine, const Codes& root,
                         const std::vector<Codes>& library, const std::vector<Codes>& recent,
                         int resolution, uint32_t seed) {
    Direction a;
    if (resolution<1 || !direction(engine,root,a)) return {};
    struct Guide {size_t index; float score;};
    std::vector<Guide> guides;
    for(size_t i=0;i<library.size();++i) {
        Direction v;
        if(!direction(engine,library[i],v)) continue;
        float sim=cosine(a,v);
        if(sim>.998f || std::any_of(guides.begin(),guides.end(),
            [&](auto g){return library[g.index]==library[i];})) continue;
        guides.push_back({i,sim});
    }
    std::sort(guides.begin(),guides.end(),[](auto l,auto r){return l.score>r.score;});
    if(guides.size()>8) guides.resize(8);
    std::mt19937 rng(seed);
    std::shuffle(guides.begin(),guides.end(),rng);
    const int count=std::min(resolution,12);
    for(auto guide:guides) {
        Direction b;
        if(!direction(engine,library[guide.index],b)) continue;
        for(float amount:{.32f,.41f,.25f}) {
            Direction point;
            for(size_t j=0;j<a.size();j++)point[j]=(1-amount)*a[j]+amount*b[j];
            Codes c;
            Direction result;
            if(!normalize(point) || !engine.quantize_musiccoca_embedding(point.data(),c) ||
               !direction(engine,c,result)) continue;
            auto same=[&](const Codes& t){
                return validCodes(t) && std::equal(t.begin(),t.begin()+count,c.begin());
            };
            if(same(root)) continue;
            // Do not immediately reroll the same guide at a slightly different strength.
            if(std::any_of(recent.begin(),recent.end(),same)) break;
            const float nearA=cosine(a,result), nearGuide=cosine(b,result);
            if(nearA>=.82f && nearA>nearGuide && nearGuide>guide.score+.01f)
                return {std::move(c),guide.index,nearA};
        }
    }
    return {};
}
} // namespace warp
