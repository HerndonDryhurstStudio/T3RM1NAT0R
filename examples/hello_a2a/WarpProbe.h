// Copyright 2026 Herndon Dryhurst Studio. SPDX-License-Identifier: Apache-2.0
#pragma once
#include "WarpLucky.h"

namespace warp {

// Style codes are categorical. Do all geometry on the unit sphere, then
// measure what survived RVQ at the resolution the performer actually uses.
struct ProbePoint {
    Codes codes;
    float similarity = 1;
    int guide = -1;
};

inline void subtractProjection(Direction& v, const Direction& unit) {
    const float d = cosine(v, unit);
    for (size_t j=0; j<v.size(); ++j) v[j] -= d * unit[j];
}

inline ProbePoint probe(magentart::core::MLXEngine& engine, const Codes& root,
                        const std::vector<Codes>& library, const Codes& pin,
                        int resolution, int axis, int step) {
    if (resolution<1 || resolution>12 || axis<0 || axis>2 || step<1 || step>3) return {};
    auto audible = [&](const Codes& c, Direction& v) {
        return validCodes(c) && engine.dequantize_musiccoca_tokens(c.data(),resolution,v.data()) && normalize(v);
    };
    Direction a{}, centre{}, anchor{};
    if (!audible(root,a)) return {};
    struct Peer {int index; float dot; Direction v;};
    std::vector<Peer> peers;
    for (int i=0; i<(int)library.size(); ++i) {
        Direction v{};
        if (!audible(library[i],v)) continue;
        for (size_t j=0;j<v.size();++j) centre[j]+=v[j];
        const float sim=cosine(a,v);
        if (sim<.999f) peers.push_back({i,sim,v});
    }
    if (!normalize(centre) || peers.size()<2) return {};
    std::stable_sort(peers.begin(),peers.end(),[](auto& l,auto& r){return l.dot>r.dot;});

    // Outlier moves away from the factory centroid. Repel uses a pinned
    // prompt or the nearest distinct factory style. Sideways uses a local
    // difference, orthogonal to the radial and centroid directions.
    int guide=-1;
    Direction tangent{};
    if (axis<2) {
        if (axis==0) anchor=centre;
        else if (!pin.empty()) {
            if (!audible(pin,anchor) || cosine(a,anchor)>.999f) return {};
        } else {
            anchor=peers[0].v;
            guide=peers[0].index;
        }
        for (size_t j=0;j<a.size();++j) tangent[j]=-anchor[j];
        subtractProjection(tangent,a);
    } else {
        subtractProjection(centre,a);
        if (!normalize(centre)) return {};
        for (size_t j=0;j<a.size();++j) tangent[j]=peers[0].v[j]-peers[1].v[j];
        subtractProjection(tangent,a);
        subtractProjection(tangent,centre);
    }
    if (!normalize(tangent)) return {};

    // Walk the same ray from the origin every time. Skip quantization
    // plateaus, backwards steps and candidates that lose the intended move.
    constexpr float thresholds[]={.975f,.83f,.62f};
    float prevA=1, prevGuide=cosine(a,anchor), prevAdvance=0;
    int found=0;
    for (int k=0;k<16;++k) {
        float angle=.16f+k*.078f;
        Direction p{}, decoded{};
        for (size_t j=0;j<p.size();++j)
            p[j]=std::cos(angle)*a[j]+std::sin(angle)*tangent[j];
        Codes tokens;
        if (!engine.quantize_musiccoca_embedding(p.data(),tokens) || !audible(tokens,decoded)) continue;
        const float sim=cosine(a,decoded), away=cosine(anchor,decoded), advance=cosine(tangent,decoded);
        if (sim>thresholds[found] || sim>prevA-.022f || sim<.18f || advance<prevAdvance+.012f) continue;
        if (axis<2 && away>prevGuide-.008f) continue;
        if (++found==step) return {std::move(tokens),sim,guide};
        prevA=sim;
        prevGuide=away;
        prevAdvance=advance;
    }
    return {};
}
} // namespace warp
