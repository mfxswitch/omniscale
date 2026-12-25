"""Fuse V.B20 pair and phase passes for the MetalFX no-camera-matrix contract."""

import hashlib
import json
import re
from string import Template


# Pin the generated SSA and binding layout together. prepare.py separately
# verifies all three program archives. Never specialize only part of the graph.
_ENTRIES = "k2 k5 k7 k8 k9 k10 k11 k12 k13 k14 k19 k20 k22 k26".split()
_LAYOUT = "48e68f843383603a4a74ebfbcd49f5990cd135e08b46ce2cb2e712c04fbef5d8"

# Slots from trust_phase_neither that are not already in phase_gather.
_LANDING = ((0, "device _36", "holes"), (13, "const device _41", "colors"),
            (14, "device _41", "warps"), (15, "device _37", "missing"))


def _bind(meta, sources, entry, name, pointer):
    kernel = meta[entry]
    slot = kernel["slot_count"]
    kernel["slot_count"] += 1
    kernel["bindings"].append(dict(slot=slot, kind="buffer", name=name, r32uint=False,
                                   writable=not pointer.startswith("const ")))
    text = sources[entry]["source"]
    end = text.index("};", text.index("struct spvDescriptorSetBuffer0"))
    sources[entry]["source"] = text[:end] + f"    {pointer}* {name} [[id({slot})]];\n" + text[end:]


def _depth(text, linear):
    # Without matrices, both occlusion corrections are zero. The reverse
    # depth is the current depth. Only the global minimum still needs work.
    flags = "(*spvDescriptorSet0.m_3)._m0[8u]" if linear else "_optFlags"
    text = text.replace(f"if (({flags} & 128u) == 0u)", "if (false)")
    motion, previous, current = (2065, 387, 365) if linear else (2055, 389, 367)
    store = ("(*spvDescriptorSet0.m_19)._m0[_385] = _2056;" if linear else
             "(*spvDescriptorSet0.m_18)._m0[_387] = _2046;")
    text = text.replace(f"float2 _{motion};", f"float2 _{motion};\n        float minDepth = 3e38f;")
    text = text.replace(store, f"minDepth = precise::min(precise::max(_{previous}, 1e-6f), "
                               f"precise::max(_{current}, 1e-6f));")
    # Bin bounds and subsequent gathers must see exactly the same motion.
    # Clamp out-of-frame sentinels before conversion to keep them finite.
    slot, index, flow = (10, 385, 971) if linear else (8, 387, 961)
    text = text.replace(f"(*spvDescriptorSet0.m_{slot})._m0[_{index}] = _{flow};",
                        f"""const half2 stored = half2(clamp(_{flow}, -65504.f, 65504.f));
                    ((device half2*)spvDescriptorSet0.m_{slot}->_m0)[_{index}] = stored;
                    _{flow} = float2(stored);""")
    # Share the existing barrier and SIMD32 layout with the log-depth reduction.
    text = text.replace("const float2 depths = simd_sum", """threadgroup float minRows[8];
        const float rowMin = simd_min(minDepth);
        if ((tid & 31u) == 0u) minRows[strip] = rowMin;
        const float2 depths = simd_sum""")
    return text.replace("bool inBounds = false;", """const float groupMin = simd_min(tid < 8u ? minRows[tid] : 3e38f);
            if (tid == 0u && groupMin < 1e38f) {
                device atomic_uint *peak = (device atomic_uint *)spvDescriptorSet0.depthPeak->_m0;
                const uint bits = ~as_type<uint>(groupMin);
                if (bits > atomic_load_explicit(peak, memory_order_relaxed))
                    atomic_fetch_max_explicit(peak, bits, memory_order_relaxed);
            }
            bool inBounds = false;""")


def _motion(text):
    # push0 and pair_inputs cover the same 16x16 tile. Reconstruct the
    # unpacked motion once, retaining its store for the later phase gather.
    start = text.index("float2 _265;")
    end = text.index("float2 _346;", start)
    text = text[:start] + """constant auto& u = *spvDescriptorSet0.m_37;
            const uint2 dim(u._m54, u._m53);
            const float2 uv = clamp(float2(gl_GlobalInvocationID.xy) * 0.5f - 0.25f, 0.f, float2(dim - 1u));
            const uint2 lo = uint2(uv), hi = min(lo + 1u, dim - 1u);
            const float2 f = uv - float2(lo);
            const device float2 *grid = spvDescriptorSet0.coarse->_m0;
            const float2 coarseFlow = mix(
                mix(grid[lo.y * dim.x + lo.x], grid[lo.y * dim.x + hi.x], f.x),
                mix(grid[hi.y * dim.x + lo.x], grid[hi.y * dim.x + hi.x], f.x), f.y);
            const uint2 fine = ((const device uint2*)spvDescriptorSet0.fine->_m0)[_231];
            const float3 fineFlow = float3(float2(as_type<half2>(fine.x)), as_type<float>(fine.y));
            const float2 _265 = fineFlow.xy * fineFlow.z + coarseFlow * (1.0f - fineFlow.z);
            const half2 storedFlow = half2(_265);
            ((device half2*)spvDescriptorSet0.m_7->_m0)[_231] = storedFlow;
            """ + text[end:]
    text = text.replace("(*spvDescriptorSet0.m_10)._m0[_231]",
                        "float2(((const device half2*)spvDescriptorSet0.m_10->_m0)[_231])")
    # No matrix-derived displacements can expand the push0 bounds.
    text = text.replace("((*spvDescriptorSet0.m_15)._m0[_231] & 16u) != 0u", "false")
    text = text.replace("((*spvDescriptorSet0.m_16)._m0[_231] & 8u) != 0u", "false")
    start = text.index("float4 _886;")
    end = text.index("_887 = _886;", start) + len("_887 = _886;")
    text = text[:start] + "_887 = float4(half4(storedFlow, storedFlow));" + text[end:]
    return re.sub(r"(\(\*spvDescriptorSet0.m_26\)._m0\[_1020\] = )float4\(.*?;", r"\1_959;", text)


def _compact_motion(sources):
    # Keep the original buffer capacities (some storage is reused by other
    # passes). Only the stride changes. Reverse flow and its FP32 weight
    # occupy two words instead of three. Keep all depth and final flow FP32.
    reverse = sources["k7"]["source"]
    reverse = reverse.replace("return d.m_26->_m0[index];",
                              "return float2(((const device half2*)d.m_26->_m0)[index]);")
    start = reverse.index("        const uint byteIndex = index * 12u;")
    end = reverse.index("    }", start)
    sources["k7"]["source"] = reverse[:start] + """        ((device uint2*)d.m_11->_m0)[index] = uint2(as_type<uint>(half2(flow)), as_type<uint>(weight));
""" + reverse[end:]

    phase = sources["k2"]["source"]
    for slot in (5, 8):
        motion = f"((const device half2*)d.m_{slot}->_m0)"
        phase = phase.replace(f"return d.m_{slot}->_m0[index];", f"return float2({motion}[index]);")
        phase = phase.replace(f"), spvDescriptorSet0.m_{slot}->_m0);",
                              f"), (const device half2*)spvDescriptorSet0.m_{slot}->_m0);")
    start = phase.index("            spvDescriptorSet0.m_27->_m0[2u * index]")
    end = phase.index("        }", start)
    sources["k2"]["source"] = phase[:start] + """            ((device half2*)spvDescriptorSet0.m_27->_m0)[index] = half2(firstConfidence, secondConfidence);
""" + phase[end:]

    # Both the tiled interpolator and the sparse silhouette repair read
    # the same coverage pair. Expand before validity checks and blending.
    for entry, slot in (("k12", 19), ("k13", 15), ("k14", 15)):
        source = sources[entry]["source"]
        source = source.replace(f"tap.trust = args.m_{slot}->_m0[index];",
                                f"tap.trust = float2(((const device half2*)args.m_{slot}->_m0)[index]);")
        # Separate arrays avoid padding a 24-byte tap to float4 alignment.
        source = source.replace("threadgroup MotionTap tile[18 * 6];", """threadgroup float4 flowTile[108];
    threadgroup half2 trustTile[108];
    threadgroup uint validTile[108];""")
        source = source.replace("tile[linear] = motionTap", "const MotionTap tap = motionTap")
        source = source.replace("src.x, false, 0.0f);", """src.x, false, 0.0f);
        flowTile[linear] = tap.flow;
        trustTile[linear] = half2(tap.trust);
        validTile[linear] = tap.valid;""")
        source = re.sub(r"        MotionTap taps.*?;\n", "", source)
        for tap, offset in enumerate((0, 1, 18, 19)):
            source = source.replace(f"taps[{tap}].flow", f"flowTile[i + {offset}u]")
            source = source.replace(f"taps[{tap}].trust", f"float2(trustTile[i + {offset}u])")
            source = source.replace(f"taps[{tap}].valid", f"validTile[i + {offset}u]")
        sources[entry]["source"] = source
    for entry, slot in (("k9", 20), ("k10", 18), ("k11", 18)):
        sources[entry]["source"] = re.sub(
            rf"\(\*spvDescriptorSet0\.m_{slot}\)\._m0\[(_\d+)\]",
            rf"float2(((const device half2*)spvDescriptorSet0.m_{slot}->_m0)[\1])",
            sources[entry]["source"])


def _compatible_motion(variant, kernels):
    # Pair weights can be reused only if all phases use the same depth
    # normalization, scale, and unpacked motion and confidence buffers.
    def stages(rows):
        return {kernels[s["kernel"]]["entry"]: s for s in rows}

    def uniforms(stage):
        return {offset // 4: value for offset, _, value in stage["uniforms"]}

    def buffer(stage, slot):
        name = kernels[stage["kernel"]]["bindings"][slot]["name"]
        return stage["buffers"][name]

    pair = stages(variant["stages"]["pair"])
    if not {"k7", "k23", "k26"} <= pair.keys():
        return False
    inputs = pair["k26"]
    params = uniforms(inputs)
    if uniforms(pair["k7"]).get(10) != 0 or params.get(28) != 0 or params.get(40) != 1:
        return False
    for name, rows in variant["stages"].items():
        if name == "pair":
            continue
        phase = stages(rows)
        if not {"k2", "k18"} <= phase.keys():
            return False
        gather = phase["k2"]
        if (25 not in params or uniforms(gather).get(21) != params[25]
                or buffer(pair["k23"], 1) != buffer(gather, 2)
                or any(buffer(inputs, i) != buffer(gather, j) for i, j in ((11, 1), (15, 12), (16, 14)))):
            return False
        # Silhouette repair must read the same pair buffers as the gather.
        repairs = [s for s in rows if kernels[s["kernel"]]["entry"] in ("k9", "k10", "k11")]
        if len(repairs) != 1 or any(buffer(inputs, i) != buffer(repairs[0], j) for i, j in ((15, 12), (16, 14))):
            return False
        features = phase["k18"]
        u = uniforms(features)
        if (features["threads"] != [64, 1, 1] or features["groups"][1:] != [1, 1]
                or u.get(1) != 64 or u.get(27) != 16 or 3 not in u):
            return False
    return True


def _pair_weights(text):
    # Slot 7 previously supplied affine motion parameters. The pinned
    # unpacked path uses it for the second depth reference instead.
    start = text.index("            float2 _346;")
    end = text.index("            uint _369;", start)
    text = text[:start] + """            const float2 _346 = float2(((const device half2*)spvDescriptorSet0.m_10->_m0)[_231]);
""" + text[end:]
    start = text.index("            if ((*spvDescriptorSet0.m_37)._m40 != 0u)")
    end = text.index("            float _774 =", start)
    # With zero matrix corrections, neither the bias nor the sigmoid
    # depends on time. The gather and silhouette passes rebuild log depth
    # from the depth buffers, so store both weights as one float2 instead of
    # two. Keep them FP32: rounding shifts averaged depths and breaks ties.
    return text[:start] + """            const float bias = u._m25 * (_698 - spvDescriptorSet0.m_9->_m0[2]);
            const float2 logits = (float2(_745, _748) - bias) * 0.06666667014360428f;
            spvDescriptorSet0.m_17->_m0[_231] = precise::exp(30.f * (1.f - 2.f / (precise::exp(clamp(logits, -30.f, 30.f)) + 1.f)));
""" + text[end:]


# This must match the pair pass exactly: quantizing depth reorders ties in
# the silhouette search and changes entire pixels. The mean is constant 2.
_LOG_DEPTH = """
inline float log_depth(const device void *depth, const device void *mean, uint index) {
    return log(fast::max(((const device float*)depth)[index], 9.9999999747524270787835121154785e-07f))
         - ((const device float*)mean)[2];
}

"""


def _silhouette_depth(text, entry):
    first, mean, second = (11, 12, 13) if entry == "k9" else (9, 10, 11)
    text, count = re.subn(rf"\(\*spvDescriptorSet0\.m_({first}|{second})\)\._m0\[(_\d+)\]\.y",
                          rf"log_depth(spvDescriptorSet0.m_\1, spvDescriptorSet0.m_{mean}, \2)", text)
    if count != 32:
        raise ValueError(f"unexpected silhouette depth reads in {entry}: {count}")
    marker = f"kernel void {entry}("
    return text.replace(marker, _LOG_DEPTH + marker)


def _weighted_gather(text):
    start = text.index("    constant auto &params", text.index("inline float2 phase_motion"))
    end = text.index("inline void phase_scatter_sample", start)
    text = text[:start] + """    if (PASS == 0) return float2(((const device half2*)d.m_5->_m0)[index]);
    return float2(((const device half2*)d.m_8->_m0)[index]);
}
""" + _LOG_DEPTH + """
template<int PASS>
inline PhaseSampleValue phase_sample(constant spvDescriptorSetBuffer0 &d, uint index, float) {
    const float time = d.m_35->_m8;
    const float2 motion = phase_motion<PASS>(d, index) * (PASS == 0 ? time : 1.f - time);
    const float weight = ((const device float2*)d.m_10->_m0)[index][PASS];
    const float depth = log_depth(PASS == 0 ? d.m_9->_m0 : d.m_11->_m0, d.m_21->_m0, index);
    return {motion, depth, weight};
}

""" + text[end:]
    start = text.index("    const float depthA =")
    end = text.index("    float4 firstAccum", start)
    return text[:start] + "    constexpr float depthBias = 0.f;\n" + text[end:]


# Share each bilinear footprint between motion-warped colors, gain and
# both banks of network features. Only the color statistics need a halo.
_PHASE_FEATURES = """
inline float feature_luma(float3 rgb) {
    return dot(fast::sinh(rgb), float3(.299f, .587f, .114f)) * 1023.f;
}

kernel void k18(constant spvDescriptorSetBuffer0 &d [[buffer(0)]],
                uint3 group [[threadgroup_position_in_grid]],
                uint tid [[thread_index_in_threadgroup]]) {
    constant auto &p = *d.m_18;
    const uint2 size(p._m25, p._m24);
    const uint plane = size.x * size.y;
    const uint2 origin = uint2(group.x % p._m2, group.x / p._m2) * 8u;
    const uint2 local(tid % 8u, tid / 8u);
    const uint2 pixel = origin + local;
    const uint center = (local.y + 1u) * 10u + local.x + 1u;
    threadgroup float4 differences[100], magnitudes[100];
    const device packed_float3 *colors = (const device packed_float3 *)d.m_4->_m0;
    const device half4 *features = (const device half4 *)d.m_15->_m0;
    device half4 *output = (device half4 *)d.m_14->_m0;
    // Each lane owns one interior pixel and up to one halo pixel.
    #pragma clang loop unroll(full)
    for (uint pass = 0; pass < 2u; ++pass) {
        if (pass && tid >= 36u) continue;
        const uint halo = tid < 20u ? tid % 10u + 90u * (tid / 10u)
                                    : (tid / 2u - 9u) * 10u + 9u * (tid & 1u);
        const uint i = pass ? halo : center;
        const uint2 pos = origin + uint2(i % 10u, i / 10u) - 1u;
        float4 diff = 0.f, mag = 0.f;
        if (all(pos < size)) {
            const uint index = pos.y * size.x + pos.x;
            const float4 motion = d.m_3->_m0[index];
            float3 rgb[2];
            float2 warpedGain = 0.f;
            #pragma clang loop unroll(full)
            for (uint side = 0; side < 2u; ++side) {
                const float2 flow = side ? motion.zw : motion.xy;
                const float2 coord = clamp(float2(pos) + flow * .25f, 0.f, float2(size - 1u));
                const uint2 lo = uint2(coord), hi = min(lo + 1u, size - 1u);
                const float2 f = coord - float2(lo), g = 1.f - f;
                const float4 w(g.x*g.y, f.x*g.y, g.x*f.y, f.x*f.y);
                const uint4 taps = uint4(lo.x, hi.x, lo.x, hi.x) + size.x * uint4(lo.y, lo.y, hi.y, hi.y);
                float3 color = 0.f;
                float4 sums[4] = {};
                #pragma clang loop unroll(full)
                for (uint j = 0; j < 4u; ++j) {
                    const uint src = side * plane + taps[j];
                    color += float3(colors[src]) * w[j];
                    if (!pass) {
                        if (side) warpedGain += d.m_11->_m0[taps[j]] * w[j];
                        #pragma clang loop unroll(full)
                        for (uint c = 0; c < 4u; ++c)
                            sums[c] += float4(features[src * 4u + c]) * w[j];
                    }
                }
                rgb[side] = color;
                if (!pass) {
                    for (uint c = 0; c < 4u; ++c)
                        output[index * 16u + side * 4u + c] = half4(sums[c]);
                }
            }
            const float a = feature_luma(colors[index]), b = feature_luma(colors[plane + index]);
            const float x = feature_luma(rgb[0]), y = feature_luma(rgb[1]);
            diff = float4(a-x, b-x, a-y, b-y);
            mag = float4(abs(float3(a-b, x-b, a-y)), a-b);
            if (!pass) {
                const float4 v = motion * .0625f;
                const float4 h = copysign(log(abs(v) + sqrt(v*v + 1.f)), v);
                const float4 first = d.m_9->_m0[index], second = d.m_9->_m0[plane + index];
                device half4 *out = output + index * 16u + 8u;
                out[0] = half4(float4(rgb[0], rgb[1].x));
                out[1] = half4(float4(rgb[1].yz, h.xy));
                out[2] = half4(float4(h.zw, d.m_10->_m0[index]));
                out[3] = half4(float4(p._m28, first.xyz));
                out[4] = half4(float4(first.w, second.w, d.m_13->_m0[index], warpedGain.x));
                out[5] = half4(float4(warpedGain.y, second.xyz));
            }
        }
        differences[i] = diff;
        magnitudes[i] = mag;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (any(pixel >= size)) return;
    float4 delta = 0.f, magnitude = 0.f;
    #pragma clang loop unroll(full)
    for (uint j = 0; j < 9u; ++j) {
        const uint i = center - 11u + j % 3u + 10u * (j / 3u);
        delta += differences[i];
        magnitude += magnitudes[i];
    }
    const uint2 extent = min(pixel + 2u, size) - max(pixel, 1u) + 1u;
    const float count = float(extent.x * extent.y);
    delta /= count;
    magnitude /= count;
    const float4 signedLog = copysign(log(1.f + abs(delta)), delta);
    device half4 *out = output + (pixel.y * size.x + pixel.x) * 16u;
    out[14] = half4(float4(log(1.f + magnitude.xyz), signedLog.x));
    out[15] = half4(float4(signedLog.yzw, copysign(log(1.f + abs(magnitude.w)), magnitude.w)));
}
"""


def _silhouette(text):
    # The two sides share the same 3x3 footprint. Read each float2 once.
    # Keep the original visit order and strict comparisons for depth ties.
    if hashlib.sha256(text.encode()).hexdigest() != "652a7cbaa52ee279bdb2c6c5da48a9ba2a01f7da55afd6ec1b08857811b3f364":
        return text
    start = text.index("        uint _192;")
    end = text.index("                _223 = (_214 + _212)", start)
    return text[:start] + """        constexpr int offset[3] = {0, -1, 1};
        const int center = (_114.y + 1) * 18 + _114.x + 1;
        const float inf = as_type<float>(0x7f800000u);
        float2 low = inf, high = -inf;
        uint2 nearTap = 0, farTap = 0;
        #pragma clang loop unroll(full)
        for (uint i = 0; i < 9; ++i) {
            const float2 z = _3[center + offset[i % 3] + 18 * offset[i / 3]];
            const bool2 smaller = z < low;
            const bool2 larger = (z < inf) & (z > high);
            nearTap = select(nearTap, uint2(i), smaller);
            farTap = select(farTap, uint2(i), larger);
            low = select(low, z, smaller);
            high = select(high, z, larger);
        }
        uint _192 = 0, _195 = 0;
        uint _193, _196, _198;
        #pragma clang loop unroll(full)
        for (uint _197 = 0; _197 < 2u;) {
            float _223;
            uint _432;
            do {
                const uint _207 = farTap[_197], _210 = nearTap[_197];
                const float _212 = high[_197], _214 = low[_197];
""" + text[end:]


def _landing(gather, landing):
    # The two kernels cover the same pixels. Each gather thread already
    # holds both displacements and coverages for two vertically adjacent
    # pixels. Reduce three more values with the existing 4x4 mip sums.
    helpers = (landing[landing.index("struct Footprint"):landing.index("inline float2 sample_packed")]
               + landing[landing.index("inline float landing_log"):landing.index("kernel void")])
    head, tail = gather.split("inline void phase_write_mip_stats")
    head = head.replace("float partial[7 * 128]", "float partial[10 * 128]")
    tail = tail.replace("[7]", "[10]").replace("component < 7;", "component < 10;")
    tail = tail.replace(" * 7u;", " * 10u;")
    tail = tail.replace("spvDescriptorSet0.m_20->_m0[0] = 0u;", """spvDescriptorSet0.m_20->_m0[0] = 0u;
        spvDescriptorSet0.holes->_m0[0] = 0u;""")
    start = tail.index("        const float values[10]")
    end = tail.index("        #pragma", start)
    tail = tail[:start] + """        const uint2 size(params._m1, params._m0);
        const float2 prev = sample_motion(footprint(float2(pixel) + outFirst, size), spvDescriptorSet0.m_5->_m0);
        const float2 curr = sample_motion(footprint(float2(pixel) + outSecond, size), spvDescriptorSet0.m_8->_m0);
        const float values[10] = {
            outFirst.x, outFirst.y, outSecond.x, outSecond.y, firstConfidence, secondConfidence, 1.0f,
            fast::length(outFirst + prev * params._m8),
            fast::length(outSecond + curr * (1.0f - params._m8)),
            (1.0f - firstCoverage) * (1.0f - secondCoverage)
        };
""" + tail[end:]
    # Use the local coarse displacement directly. No other threadgroup
    # needs to finish writing the mip before we can sample the color grid.
    start = tail.index("        }\n        if (params._m22 == 0u)")
    end = tail.index("\n    }\n}", start)
    tail = tail[:start] + """            const uint2 size(params._m17, params._m16);
            const float2 motion = float2(sum[2], sum[3]) / sum[6];
            const Footprint color = footprint(float2(pos) + motion * 0.25f, size);
            float3 warped = 0.0f;
            #pragma clang loop unroll(full)
            for (uint tap = 0; tap < 4; ++tap) {
                warped += d.colors->_m0[color.indices[tap]].xyz * color.weights[tap];
            }
            d.warps->_m0[dst] = float4(warped, landing_log(sum[7] / sum[6]));
            d.warps->_m0[size.x * size.y + dst] = float4(d.colors->_m0[dst].xyz, landing_log(sum[8] / sum[6]));
            d.missing->_m0[dst] = sum[9] / sum[6];
        }""" + tail[end:]
    return head + helpers + "inline void phase_write_mip_stats" + tail


def _capture_cut_samples(text):
    # Each 2x2 input footprint contains at most one scene-cut sample
    # (minimum frame size 640x360). Invert the 320x180 grid at the
    # footprint center, then verify the exact integer sample coordinate.
    text = text.replace("uint _377 = 0u;", """const uint2 grid(320, 180);
            const uint2 size((*spvDescriptorSet0.m_37)._m21, (*spvDescriptorSet0.m_37)._m20);
            const uint2 start = 2u * gl_GlobalInvocationID.xy;
            const uint2 cell = uint2(float2(start + 1u) * (float2(grid) / float2(size)));
            const uint2 spot = ((2u * cell + 1u) * size) / (grid * 2u);
            const uint tap = all(spot / 2u == gl_GlobalInvocationID.xy) && all(cell < grid)
                ? (spot.x & 1u) + 2u * (spot.y & 1u) : 4u;
            float4 cutData = 0.f;
            uint _377 = 0u;""")
    text = text.replace("float _558 = _556.x;", """if (_377 == tap) {
                        cutData = float4(dot(saturate(_458), float3(.2126f, .7152f, .0722f)), _556.xy, 0.f);
                    }
                    float _558 = _556.x;""")
    return text.replace("uint _387 =", """if (tap < 4u) spvDescriptorSet0.cutSamples[cell.y * 320u + cell.x] = cutData;
            uint _387 =""")


def _stage_inputs(text):
    # Issue the independent reads together. At odd edges clamp speculative
    # reads to the active rectangle and skip the absent taps in the reduction.
    start = text.index("            uint _377 = 0u;")
    color = text.index("                    float3 _436 =", start)
    motion = text.index("                    float2 _542 =", color)
    cut = text.index("                    if (_377 == tap)", motion)
    depth = text.index("                    float4 _776 =", cut)
    depth_use = text.index("                    float _777 =", depth)
    end = text.index("                    break;", text.index("_368 = fast::min", depth_use))
    update = text.index("                _358 = _359;", end)
    step = text.index("                _377 = _378;", update)
    tail = text.index("            if (tap < 4u)", step)
    body = (text[color:motion] + "                    const float2 _556 = motion[_377];\n"
            + text[cut:depth] + text[depth_use:end].replace("_776.x", "depth[_377]"))
    return text[:start].replace("            uint _378;\n", "") + """            const uint2 motionSize(_354, _356), depthSize(_350, _352);
            float3 rgb[4];
            float2 motion[4];
            float depth[4];
            #pragma clang loop unroll(full)
            for (uint i = 0; i < 4u; ++i) {
                const uint2 pos = min(start + uint2(i & 1u, i >> 1u), size - 1u);
                const float2 uv = (float2(pos) + 0.5f) * float2(_optInvW, _optInvH);
                const uint2 m = min(uint2(uv * float2(motionSize)), motionSize - 1u);
                const uint2 z = min(uint2(uv * float2(depthSize)), depthSize - 1u);
                rgb[i] = spvDescriptorSet0.m_11.read(pos + uint2(_334)).xyz;
                motion[i] = spvDescriptorSet0.m_13.read(m + uint2(_348)).xy;
                depth[i] = spvDescriptorSet0.m_14.read(z + uint2(_341)).x;
            }
            #pragma clang loop unroll(full)
            for (uint _377 = 0; _377 < 4u; ++_377) {
                const uint _406 = start.x + (_377 & 1u);
                const uint _410 = start.y + (_377 >> 1u);
                if (_406 >= size.x || _410 >= size.y) continue;
                const float3 _431 = rgb[_377];
""" + re.sub(r"^    ", "", body, flags=re.M) + text[update:step] + "            }\n" + text[tail:]


def _vector_inputs(text):
    # Validate motion and linearize the four depths as vectors. PQ10 input
    # needs no transfer function, and away from odd edges all four taps are
    # present, so give that case its own loop without those branches.
    start = text.index("            #pragma clang loop unroll(full)", text.index("            float depth[4];"))
    end = text.index("            if (tap < 4u)", start)
    code = text[start:end]
    motion = code.index("                float _558")
    depth = code.index("                float _777")
    use = code.index("                _297[_377]")
    code = (code[:motion] + """                const float2 _584 = all((as_type<uint2>(_556) & 0x7fffffffu) < as_type<uint>(1.e8f)) ? _556 : float2(0);
                const float2 scaled = _584 * _optMvScale;
                const float2 _762 = ((_optFlags & 16u) ? scaled + _optMvOff : scaled) * ratio;
                const float _788 = rawZ[_377];
                const float _913 = linearZ[_377];
""" + code[use:])
    reduce = code.index("            #pragma", code.index("depth[i] ="))
    code = """            const float2 ratio = precise::divide(float2(size), float2(motionSize));
""" + code[:reduce] + """            const bool reversed = (_optFlags & 1u) != 0u;
            const bool infiniteFar = (_optFlags & 2u) != 0u;
            const float4 z4(depth[0], depth[1], depth[2], depth[3]);
            const float4 rawZ = select(z4, float4(reversed ? 0.f : 1.f),
                                       (as_type<uint4>(z4) & 0x7f800000u) == 0x7f800000u);
            const float4 scaledZ = rawZ * (_optFar - _optNear);
            const float4 denominator = infiniteFar ? (reversed ? rawZ : 1.f - rawZ)
                                                   : (reversed ? _optNear + scaledZ : _optFar - scaledZ);
            const float4 linearZ = clamp((infiniteFar ? _optNear : _optNear * _optFar) / max(denominator, 1.e-12f),
                                         _optNear, 1.e8f * _optNear);
""" + code[reduce:]
    interior = code.replace("min(start + uint2(i & 1u, i >> 1u), size - 1u)", "start + uint2(i & 1u, i >> 1u)")
    interior = interior.replace("                if (_406 >= size.x || _410 >= size.y) continue;\n", "")
    decode = interior.index("                float3 _436")
    store = interior.index("                spvDescriptorSet0.m_12.write")
    interior = interior[:decode] + """                const float3 _458 = _431;
                const float3 _522 = round(saturate(_458) * 1023.f) * (1.f / 1023.f);
""" + interior[store:]
    return (text[:start] + "            if ((*spvDescriptorSet0.m_37)._m36 == 2u && all(start + 1u < size)) {\n"
            + interior + "            } else {\n" + code + "            }\n" + text[end:])


def _simd_rows(text):
    # Assign logical pixels by lane, so the ballot directly encodes one
    # 32-pixel row regardless of how Metal maps physical threads to lanes.
    # Keep the shared-memory mask fallback for other SIMD widths.
    start = text.index("    // Publish mapping checks")
    end = text.index("    threadgroup spvUnsafeArray", start)
    text = text[:start] + text[end:]
    start = text.index("    bool rows = simdWidth")
    end = text.index("        rowMask = uint", start)
    text = text[:start] + "    if (simdWidth == 32u) {\n" + text[end:]
    start = text.index("kernel void ")
    end = text.index("{", start) + 1
    signature = text[start:end].replace("uint3 gl_GlobalInvocationID [[thread_position_in_grid]], ", "")
    signature = signature.replace("gl_LocalInvocationID", "localId")
    return text[:start] + signature + """
    const uint3 gl_LocalInvocationID = simdWidth == 32u ? uint3(lane, subgroup, 0u) : localId;
    const uint3 gl_GlobalInvocationID = gl_WorkGroupID * uint3(32, 8, 1) + gl_LocalInvocationID;
""" + text[end:]


def _native_history(text):
    # PQ10 and SDR use native UNORM textures. Write the same quantized RGB
    # that feeds the network, without packing a uint or using a format view.
    text = text.replace("texture2d<uint, access::write> m_12", "texture2d<float, access::write> m_12")
    start = text.index("uint3 _463 =")
    end = text.index("float2 _542 =", start)
    text = text[:start] + """const float codes = _439 ? 255.0f : 1023.0f;
                    const float3 _522 = round(saturate(_458) * codes) * (_439 ? (1.0f/255.0f) : (1.0f/1023.0f));
                    spvDescriptorSet0.m_12.write(float4(_522, 1.0f), uint2(_406, _410));
                    """ + text[end:]
    # The matrix pass was the only reader of the raw depth history.
    text = text.replace("(*spvDescriptorSet0.m_17)._m0[_387] = _363;", "")
    return text.replace("(*spvDescriptorSet0.m_37)._m32", "0u")


def _native_final(text, linear):
    # The scRGB shader numbers the same grid variables 138 slots later.
    def grid_ids(code):
        if not linear:
            return code
        return re.sub(r"_(\d+)\b", lambda match: "_" + str(int(match[1]) + 138), code)

    # In the pinned texture graph, motion is ceil(size / 2), features are
    # ceil(size / 8), and each 32x8 group stages a one-cell halo. The sample
    # position at scale S is (pixel + 0.5) / S - 0.5. At the leading edge
    # keep the adjacent tap for the finite checks even with zero weight.
    start = text.index("    const bool packed =")
    end = text.index("    const uint linear =", start)
    text = text[:start] + text[end:]
    start = text.index("    const bool staged =")
    end = text.index("    threadgroup MotionTap", start)
    text = text[:start] + text[end:]
    text = text.replace("if (staged && linear <", "if (linear <")
    text = text.replace("src.x, packed, scale);", "src.x, false, 0.0f);")
    start = text.index(grid_ids("        uint _310;"))
    end = text.index(grid_ids("        float2 _399 ="), start)
    text = text[:start] + grid_ids("""        const uint2 pixel = gl_GlobalInvocationID.xy;
        const uint2 local = gl_LocalInvocationID.xy;
        const uint2 origin = select((local + 1u) >> 1u, uint2(1), pixel == 0u);
        const uint i = origin.y * 18u + origin.x;
        const float2 fraction = select(float2(0.75f), float2(0.25f), (pixel & 1u) != 0u);
        const float2 w = select(fraction, float2(0), (pixel == 0u) | (pixel + 1u >= 2u * flowSize));
        const float _344 = (1.f-w.x)*(1.f-w.y), _345 = w.x*(1.f-w.y);
        const float _346 = (1.f-w.x)*w.y, _347 = w.x*w.y;
        MotionTap taps[4] = {tile[i], tile[i+1u], tile[i+18u], tile[i+19u]};
""") + text[end:]
    start = text.index(grid_ids("        uint _694;"))
    end = text.index("        uint _886 =" if linear else "        uint _745 =", start)
    tail = text[end:]
    text = text[:start] + grid_ids("""        const uint2 featureSize(params._m25, params._m24);
        const uint2 base = select((local + 4u) >> 3u, uint2(1), pixel < 4u);
        const uint _737 = base.y * 6u + base.x;
        const uint _739 = _737 + 1u, _741 = _737 + 6u, _742 = _741 + 1u;
        const float2 f = (float2((pixel + 4u) & 7u) + 0.5f) * 0.125f;
        const float2 g = select(f, float2(0), (pixel < 4u) | (pixel + 4u >= 8u * featureSize));
        const float _722 = (1.f-g.x)*(1.f-g.y), _723 = g.x*(1.f-g.y);
        const float _724 = (1.f-g.x)*g.y, _725 = g.x*g.y;
""")
    if linear:
        # The scRGB gain cache has already interpolated the vertical axis.
        return text + """        const uint2 _883 = uint2(gl_LocalInvocationID.y * 6u + base.x) + uint2(0, 1);
        const float _857 = g.x;
""" + tail
    text += tail
    # The final target performs UNORM conversion on store. Invalid blends
    # already took the finite fallback above. Retain the hole mask.
    start = text.index("        bool _1179 =")
    end = text.index("        _1205 = _1191;", start)
    return text[:start] + """        const bool _1191 = !_1157 && !(_1139 > 1.e-8f);
        if (!_1191) {
            spvDescriptorSet0.m_3.write(float4(saturate(_1176), 1.f), pixel);
        }
""" + text[end:]


def _vertical_blend(text):
    # Every pixel in a row shares the vertical feature weights. Interpolate
    # that axis once per row and column, leaving one horizontal mix per pixel.
    start = text.index("    threadgroup spvUnsafeArray<half4")
    end = text.index("    threadgroup_barrier", start)
    text = text[:start] + """    threadgroup float4 shifts[48], blends[48];
    threadgroup uint finite[48];
    uint gl_SubgroupSize = 32;
    bool _179 = all(gl_GlobalInvocationID.xy < fullSize);
    bool _184 = gl_LocalInvocationID.x == 0u;
    if (linear < 48u) {
        const uint width = params._m25, height = params._m24;
        const uint x = clamp(int(gl_WorkGroupID.x * 4u + linear % 6u) - 1, 0, int(width) - 1);
        const uint y = 8u * gl_WorkGroupID.y + linear / 6u;
        const uint y0 = max(y + 4u, 8u) / 8u - 1u;
        const uint y1 = min(y0 + 1u, height - 1u);
        const float w = y < 4u || y + 4u >= height * 8u ? 0.f : (float((y + 4u) & 7u) + 0.5f) * 0.125f;
        const device uint4 *features = (const device uint4*)spvDescriptorSet0.m_8->_m0;
        const uint4 a = features[2u * (x + y0 * width)], b = features[2u * (x + y1 * width)];
        shifts[linear] = mix(float4(as_type<half4>(a.xy)), float4(as_type<half4>(b.xy)), w);
        blends[linear] = mix(float4(as_type<half4>(a.zw)), float4(as_type<half4>(b.zw)), w);
        // Test the source texels even if their weight is zero.
        const uint4 bits = ((~a & 0x7c007c00u) + 0x7fff7fffu) & ((~b & 0x7c007c00u) + 0x7fff7fffu);
        finite[linear] = bits.x & bits.y & bits.z & bits.w;
    }
""" + text[end:]
    start = text.index("        const float _722")
    end = text.index("        float2 _848", start)
    text = text[:start] + """        const uint column = local.y * 6u + base.x;
        const float4 shift = mix(shifts[column], shifts[column + 1u], g.x);
        const float4 blend = mix(blends[column], blends[column + 1u], g.x);
        const uint _745 = validTile[i] & validTile[i + 1u] & validTile[i + 18u] & validTile[i + 19u]
                        & finite[column] & finite[column + 1u];
""" + text[end:]
    for ids, name in (((749, 767, 792, 817), "shift"), ((753, 771, 796, 821), "blend")):
        for c in "xyzw":
            a, b, d, e = (f"_{i}.{c}" for i in ids)
            text = text.replace(f"(({a} + {b}) + {d}) + {e}", f"{name}.{c}")
    return text.replace("(((_745 & _10[_739]) & _10[_741]) & _10[_742])", "_745")


def _compatible_images(variant, kernels):
    # The hash-pinned V.B20 program archives fix the dimension expressions.
    # Check their use in each dispatch before removing the generic paths.
    pair = variant["stages"]["pair"]
    if len(pair) < 2 or kernels[pair[1]["kernel"]]["entry"] not in ("k19", "k20"):
        return False
    src = {offset // 4: value for offset, _, value in pair[1]["uniforms"]}
    if src.get(32) != 0 or src.get(49) != 1:
        return False
    for name, phase in variant["stages"].items():
        if name == "pair":
            continue
        finals = [s for s in phase if kernels[s["kernel"]]["entry"] in ("k12", "k13", "k14")]
        if len(finals) != 1 or finals[0].get("threads") != [32, 8, 1]:
            return False
        dst = {offset // 4: value for offset, _, value in finals[0]["uniforms"]}
        time = dst.get(28)
        if dst.get(48) != 0 or not isinstance(time, (int, float)) or not 0 < time < 1:
            return False
        if any(n not in src or src[n] != dst.get(n) for n in range(20, 26)):
            return False
    return True


def _compatible_phase(stages, kernels):
    if [kernels[s["kernel"]]["entry"] for s in stages[2:4]] != ["k2", "k8"]:
        return False
    # Both source flows, output flow, confidence and the motion mip must
    # be the same buffers the landing pass would have used.
    gather, landing = ([stage["buffers"].get(b["name"]) for b in kernels[stage["kernel"]]["bindings"]]
                       for stage in stages[2:4])
    if any(gather[i] is None or gather[i] != landing[j]
           for i, j in ((8, 6), (11, 9), (21, 2), (22, 11), (23, 12))):
        return False
    a, b = ({offset // 4: value for offset, _, value in s["uniforms"]} for s in stages[2:4])
    # Unpacked motion and confidence, no second mip, matching grids and time.
    return (all(a.get(i) == 0 for i in (10, 11, 15)) and a.get(22) == 1
            and all(b.get(i) == 0 for i in (28, 29, 44))
            and all(i in a and a[i] == b.get(j) for i, j in ((0, 18), (1, 19), (8, 24), (16, 20), (17, 21))))


# Both gathers splat onto four neighbors. If every contributing motion has
# the same integer displacement, each bin has at most one source. Invert
# that displacement and keep the original fractional taps and confidence.
_DIRECT_TAP = Template("""
${template}inline DirectTap projected_tap(constant spvDescriptorSetBuffer0 &d, int2 base,
                               int2 delta, $argument) {
    constant auto &params = *d.$params;
    const int2 src = base - delta;
    if (all(uint2(src) < uint2(params._m24, params._m23))) {
        const uint index = uint(src.y) * params._m1 + uint(src.x);
        const auto sample = $sample;
        const float2 pos = float2(src) + sample.motion;
        // The inverse may point into a block outside the tile list.
        if (all(floor(pos) == float2(base))) {
            return {float4(-sample.motion * sample.weight, sample.weight, $depth), pos - float2(base)};
        }
    }
    return {float4(0.f), float2(-1.f)};
}

""")


_DIRECT_BATCH = Template("""    // Reduce at most one SIMD group's worth of block bounds. The global
    // overflow list can contain other contributors, so always defer to
    // the ordinary gather when that list is populated.
    constexpr int mixed = 99999;
    if (tid < 32u) {
        float2 lo = float2(1e30f), hi = float2(-1e30f);
        if (tid < count) {
            const uint block = d.$blocks->_m0[tileIndex * 128u + tid];
            const float4 bounds = d.$bounds->_m0[$side * params._m25 * params._m26 + block];
            const float factor = $factor;
            lo = bounds.xy * factor;
            hi = bounds.zw * factor;
        }
        lo = simd_min(lo);
        hi = simd_max(hi);
        if (tid == 0u) {
            const uint overflow = d.$counts->_m0[2u * params._m27 * params._m28 + $side];
            const float2 cell = floor(lo);
            // Leave room for rounding when adding a pixel coordinate.
            // At |position| < 16384, one float ULP is at most 1/1024.
            const bool fixed = all(abs(cell) < 8192.f) && all(lo <= hi)
                            && all(hi - cell < 0.999f);
            storage.shift = count && count <= 32u && !overflow && fixed ? int2(cell) : int2(mixed);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    const int2 delta = storage.shift;
    if (delta.x != mixed) {
        const int2 origin = int2(gl_WorkGroupID.xy * 32u);
        if (tid < 33u) {
            storage.halo[tid] = $tap(d, origin + int2(-1, int(tid) - 1), delta, $value);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        // One SIMD group spans two output rows. Share the middle source
        // row and shuffle the left neighbor, preserving the bin tap order.
        const int x = int(tid & 31u);
        const int y = 2 * int(tid >> 5);
        #pragma clang loop unroll(full)
        for (int row = 2; row >= 0; --row) {
            const DirectTap tap = $tap(d, origin + int2(x, y + row - 1), delta, $value);
            const float4 left = simd_shuffle_up(tap.payload, 1u);
            const float2 leftFrac = simd_shuffle_up(tap.frac, 1u);
            #pragma clang loop unroll(full)
            for (int dx = 0; dx < 2; ++dx) {
                float4 v = dx ? left : tap.payload;
                float2 f = dx ? leftFrac : tap.frac;
                if (dx && !x) {
                    v = storage.halo[y + row].payload;
                    f = storage.halo[y + row].frac;
                }
                const float wx = dx ? f.x : 1.f - f.x;
                #pragma clang loop unroll(full)
                for (int r = 0; r < 2; ++r) {
                    if (row == r || row == r + 1) {
                        const float w = wx * (row == r ? f.y : 1.f - f.y);
                        if (f.x >= 0.f && w != 0.f) {
                            accum[r] += float4(v.xyz, 1.f) * w;$add_depth
                        }
                    }
                }
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        return;
    }
""")


def _direct_gather(source, phase):
    if phase:
        # As in reverse gather, read the immutable count directly. The
        # overflow scan initializes its own shared counter on each chunk.
        start = source.index("    if (tid == 0u) {\n        scanCount = d.m_15")
        end = source.index("    const bool shortList", start)
        source = source[:start] + "    const uint count = d.m_15->_m0[tileIndex];\n" + source[end:]
    # Keep shift outside the union so the first halo/bin writes need
    # no extra barrier while other SIMD groups are still reading shift.
    start = source.index("union GatherTile {")
    end = source.index("};", start)
    members = source[start:end].splitlines()[1:]
    source = source[:start] + """struct DirectTap {
    float4 payload;
    float2 frac;
};

struct GatherTile {
    int2 shift;
    union {
        DirectTap halo[33];
""" + "".join(f"    {line}\n" for line in members) + "    };\n" + source[end:]
    template = "template<int PASS>\n" if phase else ""
    marker = template + ("inline void phase_fast_batch" if phase else "inline void reverse_fast_batch")
    helper = _DIRECT_TAP.substitute(
        template=template, params="m_35" if phase else "m_29",
        argument="float depthBias" if phase else "MotionCodec codec",
        sample="phase_sample<PASS>(d, index, depthBias)" if phase else "reverse_sample(d, index, codec)",
        depth="sample.depth * sample.weight" if phase else "0.f")
    batch = _DIRECT_BATCH.substitute(
        blocks="m_17" if phase else "m_7", bounds="m_19" if phase else "m_9",
        counts="m_15" if phase else "m_5", side="uint(PASS)" if phase else "1u",
        factor="PASS == 0 ? params._m8 : 1.f - params._m8" if phase else "1.f",
        tap="projected_tap<PASS>" if phase else "projected_tap",
        value="depthBias" if phase else "codec",
        add_depth="\n                            depth[r] += v.w * w;" if phase else "")
    start = source.index(marker)
    bins = source.index("    threadgroup auto &bins", start)
    return source[:start] + helper + source[start:bins] + batch + source[bins:]


def specialize(kernels, sources, programs):
    if not all(key in sources for key in _ENTRIES):
        return False
    layout = json.dumps([kernels, {k: sources[k] for k in _ENTRIES}], sort_keys=True, separators=(",", ":"))
    if hashlib.sha256(layout.encode()).hexdigest() != _LAYOUT:
        return False
    if not all(_compatible_images(v, kernels) for p in programs.values() for v in p["variants"]):
        return False
    phases = [stages for program in programs.values() for variant in program["variants"]
              for name, stages in variant["stages"].items() if name != "pair"]
    if not all(_compatible_phase(stages, kernels) for stages in phases):
        return False
    features = sources.get("k18", {}).get("source", "")
    if hashlib.sha256(features.encode()).hexdigest() != "885c1402f06d0f65412b048f9ab08bb0b8c09a8bb56cfac575eaf333efbe06d7":
        return False
    if not all(_compatible_motion(v, kernels) for p in programs.values() for v in p["variants"]):
        return False
    sources["k18"]["source"] = features[:features.index("kernel void")] + _PHASE_FEATURES
    meta = {k["entry"]: k for k in kernels.values()}
    for entry, pointer in (("k19", "device _43"), ("k20", "device _42")):
        _bind(meta, sources, entry, "depthPeak", pointer)
        sources[entry]["source"] = _depth(sources[entry]["source"], entry == "k19")
    _bind(meta, sources, "k26", "fine", "const device _40")
    _bind(meta, sources, "k26", "coarse", "const device _41")
    sources["k26"]["source"] = _motion(sources["k26"]["source"])
    meta["k20"]["bindings"][3]["r32uint"] = False
    _bind(meta, sources, "k20", "cutSamples", "device float4")
    history = _native_history(sources["k20"]["source"])
    sources["k20"]["source"] = _vector_inputs(_stage_inputs(_capture_cut_samples(history)))
    for entry in ("k12", "k13", "k14"):
        sources[entry]["source"] = _simd_rows(_native_final(sources[entry]["source"], entry == "k12"))

    # Remove every consumer of the two zero log corrections, including
    # silhouette repair for each encoding. Leave the descriptor ABI intact.
    sources["k2"]["source"] = re.sub(r"d\.m_1[02]->_m0\[index\]", "0.0f", sources["k2"]["source"])
    for _, pointer, name in _LANDING:
        _bind(meta, sources, "k2", name, pointer)
    sources["k2"]["source"] = _landing(sources["k2"]["source"], sources["k8"]["source"])
    for entry in ("k2", "k7"):
        sources[entry]["source"] = _direct_gather(sources[entry]["source"], entry == "k2")
    for phase in phases:
        gather, landing = phase[2:4]
        for slot, _, name in _LANDING:
            gather["buffers"][name] = landing["buffers"][meta["k8"]["bindings"][slot]["name"]]
        # The original tail groups warped the 32 feature channels separately.
        # Uniform 3 counts just the 8x8 tiles, now producing all 64 channels.
        features = next(s for s in phase if kernels[s["kernel"]]["entry"] == "k18")
        features["groups"][0] = next(v for offset, _, v in features["uniforms"] if offset == 12)
        del phase[3]
    for entry in ("k9", "k10", "k11"):
        fields = "1[24]" if entry == "k9" else "1[02]"
        sources[entry]["source"] = re.sub(fr"\(\*spvDescriptorSet0\.m_{fields}\)._m0\[_\d+\]",
                                          "0.0f", sources[entry]["source"])
        sources[entry]["source"] = _silhouette_depth(sources[entry]["source"], entry)

    _compact_motion(sources)
    for entry in ("k13", "k14"):
        sources[entry]["source"] = _vertical_blend(sources[entry]["source"])
    sources["k26"]["source"] = _pair_weights(sources["k26"]["source"])
    sources["k2"]["source"] = _weighted_gather(sources["k2"]["source"])
    reverse = sources["k7"]["source"]
    start = reverse.index("    constant auto &params", reverse.index("inline float2 reverse_motion"))
    end = reverse.index("    return float2(((const device half2*)d.m_26", start)
    sources["k7"]["source"] = reverse[:start] + reverse[end:]
    if "k27" in sources:
        sources["k27"]["source"] = _silhouette(sources["k27"]["source"])

    for encoding, program in programs.items():
        trust = "k19" if encoding == "scrgb16" else "k20"
        for variant in program["variants"]:
            if trust == "k20":
                for name in ("tex.color0", "tex.color1"):
                    variant["textures"][name].pop("storage_format", None)
            pair = variant["stages"]["pair"]
            stages = {kernels[r["kernel"]]["entry"]: r for r in pair}

            def buffer(entry, slot):
                return stages[entry]["buffers"][meta[entry]["bindings"][slot]["name"]]

            if trust == "k20":
                # An external helper consumes this buffer after input preparation.
                # Keep it out of the internal scratch alias planner.
                index = len(variant["buffers"])
                variant["buffers"].append(dict(name="cutSamples", index=index, size=320 * 180 * 16,
                                               kind="persistent"))
                stages[trust]["buffers"]["cutSamples"] = index
            stages[trust]["buffers"]["depthPeak"] = buffer("k22", 14)
            stages["k7"]["buffers"][meta["k7"]["bindings"][7]["name"]] = buffer("k22", 5)
            stages["k26"]["buffers"].update(fine=buffer("k5", 2), coarse=buffer("k5", 3))
            stages["k26"]["buffers"][meta["k26"]["bindings"][7]["name"]] = buffer("k23", 1)
            # The two unused log corrections make room for the weights and mean.
            for name, rows in variant["stages"].items():
                if name == "pair":
                    continue
                for stage in rows:
                    entry = kernels[stage["kernel"]]["entry"]
                    if entry not in ("k2", "k9", "k10", "k11"):
                        continue
                    slots = {12: buffer("k26", 10), 14: buffer("k26", 12),
                             13: buffer("k26", 15 if entry == "k2" else 11)}
                    stage["buffers"].update((meta[entry]["bindings"][s]["name"], b) for s, b in slots.items())
            pair.remove(stages["k22"])
            pair.remove(stages["k5"])
    return True
