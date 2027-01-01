// Xenos GPU work that Metal has no fixed function for: untiling, endian swaps, block decompression, eDRAM resolves,
// and the final pass to the display. Metal 3.0, without includes, so that it also compiles from source at run time.
//
// The parameter blocks are those of Sources/CXenonCore/include/xenon_ios_shader_types.h. The CPU versions in
// xenos_format.cpp are the reference; the tests compare both.
#include <metal_stdlib>

using namespace metal;

// ---- parameters ----

struct UntileParams {
    uint width_blocks;
    uint height_blocks;
    uint pitch_blocks;
    uint log2_bytes_per_block;
    uint endian;
    uint source_offset;
    uint source_size;
    uint dest_row_bytes;
};

struct EndianSwapParams {
    uint word_count;
    uint endian;
};

struct BcnParams {
    uint width;
    uint height;
    uint source_row_bytes;
    uint gpu_format;
};

struct EdramResolveParams {
    uint base_tile;
    uint pitch_tiles;
    uint log2_samples;
    uint format;
    uint sample_mask;
    uint width;
    uint height;
    int exponent_bias;
    uint encode_gamma;
};

struct PresentUniforms {
    packed_float2 clip_scale;
    packed_float2 uv_scale;
    packed_float2 uv_offset;
    packed_float2 source_size;
    float exposure;
    float headroom;
    float sharpness;
    float crt;
    uint tonemap;
    uint source_gamma_encoded;
};

constant uint format_dxt1 = 18;
constant uint format_dxt3 = 19;
constant uint format_dxt5 = 20;
constant uint format_dxn = 49;

// ---- memory ----

static uint swap_word(uint word, uint endian) {
    switch (endian) {
    case 1: // 8 in 16
        return (word >> 8 & 0x00FF00FFu) | (word & 0x00FF00FFu) << 8;
    case 2: // 8 in 32
        word = (word >> 8 & 0x00FF00FFu) | (word & 0x00FF00FFu) << 8;
        return word >> 16 | word << 16;
    case 3: // 16 in 32
        return word >> 16 | word << 16;
    default:
        return word;
    }
}

// Byte address of a block in a 2D-tiled surface; explained in xenos_format.cpp.
static uint tiled_address(uint2 at, uint pitch_blocks, uint log2_bytes) {
    const uint macro = (at.y >> 5) * (pitch_blocks >> 5) + (at.x >> 5);
    const uint linear = (macro << 6 | (at.y >> 1 & 7) << 3 | (at.x & 7)) << log2_bytes;
    const uint channel = (at.x >> 3 & 3) ^ (at.y >> 3 & 1) << 1;
    const uint bank = at.y >> 4 & 1;
    return (linear & 15) | (at.y & 1) << 4 | (linear >> 4 & 1) << 5 | channel << 6 | (linear >> 5 & 7) << 8 |
           bank << 11 | linear >> 8 << 12;
}

// A block of up to 16 bytes, in the low bits. Zero outside the buffer.
static uint4 load_block(device const uint *source, constant UntileParams &p, uint2 at) {
    const uint pitch = (p.pitch_blocks + 31) & ~31u;
    const uint address = p.source_offset + tiled_address(at, pitch, p.log2_bytes_per_block);
    const uint bytes = 1u << p.log2_bytes_per_block;
    const uint words = max(bytes >> 2, 1u);
    const uint first = address >> 2;
    if (first + words > p.source_size >> 2) {
        return uint4(0);
    }
    uint4 block = uint4(0);
    for (uint i = 0; i < words; ++i) {
        block[i] = swap_word(source[first + i], p.endian);
    }
    if (bytes < 4) {
        block.x = block.x >> ((address & 3) * 8) & ((1u << bytes * 8) - 1);
    }
    return block;
}

// Tiled guest memory to a texture of the same bits: R8Uint, R16Uint, R32Uint, RG32Uint or RGBA32Uint by block size.
// A view in the real format, such as RGBA8Unorm or RGB10A2Unorm, shows the colors.
kernel void xenos_untile_2d(device const uint *source [[buffer(0)]],
                            constant UntileParams &params [[buffer(1)]],
                            texture2d<uint, access::write> dest [[texture(0)]],
                            uint2 at [[thread_position_in_grid]]) {
    if (at.x >= params.width_blocks || at.y >= params.height_blocks) {
        return;
    }
    dest.write(load_block(source, params, at), at);
}

// The same to rows in a buffer, for compressed blocks: Metal cannot write those to a texture from a shader, so they
// are copied with a blit, or decompressed by xenos_bcn_unpack_rgba8 on GPUs without BC formats.
kernel void xenos_untile_2d_buffer(device const uint *source [[buffer(0)]],
                                   constant UntileParams &params [[buffer(1)]],
                                   device uint *dest [[buffer(2)]],
                                   uint2 at [[thread_position_in_grid]]) {
    if (at.x >= params.width_blocks || at.y >= params.height_blocks || params.log2_bytes_per_block < 2) {
        return;
    }
    const uint4 block = load_block(source, params, at);
    const uint words = 1u << (params.log2_bytes_per_block - 2);
    const uint first = at.y * (params.dest_row_bytes >> 2) + at.x * words;
    for (uint i = 0; i < words; ++i) {
        dest[first + i] = block[i];
    }
}

// Vertex and index data. Both buffers may be the same.
kernel void xenos_endian_swap_u32(device const uint *source [[buffer(0)]],
                                  constant EndianSwapParams &params [[buffer(1)]],
                                  device uint *dest [[buffer(2)]],
                                  uint at [[thread_position_in_grid]]) {
    if (at < params.word_count) {
        dest[at] = swap_word(source[at], params.endian);
    }
}

// ---- block compression ----

static uint3 expand_565(uint c) {
    const uint r = c >> 11 & 31;
    const uint g = c >> 5 & 63;
    const uint b = c & 31;
    return uint3(r << 3 | r >> 2, g << 2 | g >> 4, b << 3 | b >> 2);
}

static uint4 decode_color(uint2 block, uint texel, bool opaque) {
    const uint c0 = block.x & 0xFFFF;
    const uint c1 = block.x >> 16;
    const uint3 a = expand_565(c0);
    const uint3 b = expand_565(c1);
    const bool four = opaque || c0 > c1;
    switch (block.y >> (2 * texel) & 3) {
    case 0:
        return uint4(a, 255);
    case 1:
        return uint4(b, 255);
    case 2:
        return uint4(four ? (2 * a + b + 1) / 3 : (a + b) / 2, 255);
    default:
        return four ? uint4((a + 2 * b + 1) / 3, 255) : uint4(0);
    }
}

static uint decode_channel(uint2 block, uint texel) {
    const uint a = block.x & 255;
    const uint b = block.x >> 8 & 255;
    const ulong indices = (ulong(block.y) << 32 | ulong(block.x)) >> 16;
    const uint index = uint(indices >> (3 * texel)) & 7;
    if (index < 2) {
        return index == 0 ? a : b;
    }
    const uint steps = a > b ? 7 : 5;
    if (index > steps) { // only with five steps: 0 and 255
        return index == 6 ? 0 : 255;
    }
    return ((steps - index + 1) * a + (index - 1) * b + steps / 2) / steps;
}

// One thread for each block.
kernel void xenos_bcn_unpack_rgba8(device const uint *source [[buffer(0)]],
                                   constant BcnParams &params [[buffer(1)]],
                                   texture2d<float, access::write> dest [[texture(0)]],
                                   uint2 at [[thread_position_in_grid]]) {
    const uint2 size = uint2(params.width, params.height);
    if (any(at * 4 >= size)) {
        return;
    }
    const bool small = params.gpu_format == format_dxt1 || params.gpu_format > format_dxn;
    const uint words = small ? 2 : 4;
    const uint first = at.y * (params.source_row_bytes >> 2) + at.x * words;
    const uint2 low = uint2(source[first], source[first + 1]);
    const uint2 high = small ? uint2(0) : uint2(source[first + 2], source[first + 3]);
    for (uint texel = 0; texel < 16; ++texel) {
        const uint2 position = at * 4 + uint2(texel & 3, texel >> 2);
        if (any(position >= size)) {
            continue;
        }
        uint4 color;
        switch (params.gpu_format) {
        case format_dxt1:
            color = decode_color(low, texel, false);
            break;
        case format_dxt3:
            color = decode_color(high, texel, true);
            color.a = (low[texel >> 3] >> ((texel & 7) * 4) & 15) * 17;
            break;
        case format_dxt5:
            color = decode_color(high, texel, true);
            color.a = decode_channel(low, texel);
            break;
        case format_dxn:
            color = uint4(decode_channel(low, texel), decode_channel(high, texel), 0, 255);
            break;
        default: // DXT5A
            color = uint4(decode_channel(low, texel), 0, 0, 255);
            break;
        }
        dest.write(float4(color) / 255.0f, position);
    }
}

// ---- eDRAM ----

constant uint edram_tile_count = 2048;
constant uint edram_tile_width = 80;
constant uint edram_tile_height = 16;

// The console's own gamma curve, four straight pieces from 8-bit to 10-bit linear.
static float gamma_to_linear(uint g) {
    const uint slope = g < 64 ? 1 : g < 96 ? 2 : g < 192 ? 4 : 8;
    const uint start = g < 64 ? 0 : g < 96 ? 64 : g < 192 ? 256 : 1024;
    const uint linear = g * slope - start;
    return float(linear + (linear * slope >> 10)) / 1023.0f;
}

static float3 linear_to_gamma(float3 linear) {
    const float3 l = saturate(linear) * 1023.0f;
    float3 g = trunc(l / 8.0f) + 128.0f;
    g = select(g, trunc(l / 4.0f) + 64.0f, l < 512.0f);
    g = select(g, trunc(l / 2.0f) + 32.0f, l < 128.0f);
    g = select(g, trunc(l), l < 64.0f);
    return g / 255.0f;
}

// 3 exponent and 7 mantissa bits: 0 to 31.875.
static float decode_7e3(uint bits) {
    const uint exponent = bits >> 7 & 7;
    const uint mantissa = bits & 127;
    return exponent == 0 ? float(mantissa) / 512.0f : as_type<float>((exponent + 124) << 23 | mantissa << 16);
}

static float4 decode_edram(uint word, uint format) {
    switch (format) {
    case 1:
        return float4(gamma_to_linear(word & 255), gamma_to_linear(word >> 8 & 255), gamma_to_linear(word >> 16 & 255),
                      float(word >> 24) / 255.0f);
    case 2:
        return float4(float3(word & 1023, word >> 10 & 1023, word >> 20 & 1023) / 1023.0f, float(word >> 30) / 3.0f);
    case 3:
        return float4(decode_7e3(word), decode_7e3(word >> 10), decode_7e3(word >> 20), float(word >> 30) / 3.0f);
    default:
        return float4(uint4(word, word >> 8, word >> 16, word >> 24) & 255) / 255.0f;
    }
}

// Averages the samples of each pixel as light, whatever the eDRAM holds them as. `dest` is RGBA16Float, or RGBA8Unorm
// with `encode_gamma`.
kernel void xenos_edram_msaa_resolve(device const uint *edram [[buffer(0)]],
                                     constant EdramResolveParams &params [[buffer(1)]],
                                     texture2d<float, access::write> dest [[texture(0)]],
                                     uint2 at [[thread_position_in_grid]]) {
    if (at.x >= params.width || at.y >= params.height) {
        return;
    }
    const uint all = (1u << (1u << params.log2_samples)) - 1;
    const uint mask = (params.sample_mask & all) != 0 ? params.sample_mask & all : all;
    float4 sum = float4(0.0f);
    for (uint sample = 0; sample < 4; ++sample) {
        if ((mask >> sample & 1) == 0) {
            continue;
        }
        // 2x: below each other. 4x: 0 and 1 in the left column, 2 and 3 in the right one.
        const uint x = params.log2_samples == 2 ? at.x * 2 + (sample >> 1) : at.x;
        const uint y = params.log2_samples == 0 ? at.y : at.y * 2 + (sample & 1);
        const uint tile = params.base_tile + y / edram_tile_height * params.pitch_tiles + x / edram_tile_width;
        const uint word = tile % edram_tile_count * (edram_tile_width * edram_tile_height) +
                          y % edram_tile_height * edram_tile_width + x % edram_tile_width;
        sum += decode_edram(edram[word], params.format);
    }
    sum /= float(popcount(mask));
    sum.rgb = ldexp(sum.rgb, int3(params.exponent_bias));
    if (params.encode_gamma != 0) {
        sum.rgb = linear_to_gamma(sum.rgb);
    }
    dest.write(sum, at);
}

// ---- display ----

struct PresentVertex {
    float4 position [[position]];
    float2 uv;
};

// Four vertices of a triangle strip, without a vertex buffer.
vertex PresentVertex xenos_present_tonemap_vertex(uint index [[vertex_id]],
                                          constant PresentUniforms &uniforms [[buffer(0)]]) {
    const float2 corner = float2(index & 1, index >> 1);
    PresentVertex out;
    out.position = float4((corner * 2.0f - 1.0f) * float2(uniforms.clip_scale) * float2(1.0f, -1.0f), 0.0f, 1.0f);
    out.uv = corner * float2(uniforms.uv_scale) + float2(uniforms.uv_offset);
    return out;
}

static float3 srgb_to_linear(float3 c) {
    return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f);
}

static float3 sample_color(texture2d<float> source, float2 uv, constant PresentUniforms &uniforms) {
    constexpr sampler bilinear(filter::linear, address::clamp_to_edge);
    const float3 color = max(source.sample(bilinear, uv, level(0.0f)).rgb, 0.0f);
    return uniforms.source_gamma_encoded != 0 ? srgb_to_linear(color) : color;
}

// The usual rational fit of the ACES filmic curve.
static float3 aces(float3 x) {
    return saturate(x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f));
}

// Writes linear light: the drawable is an _srgb format, or RGBA16Float in extended linear sRGB for HDR.
fragment float4 xenos_present_tonemap_fragment(PresentVertex in [[stage_in]],
                                       constant PresentUniforms &uniforms [[buffer(0)]],
                                       texture2d<float> source [[texture(0)]]) {
    const float2 texel = 1.0f / float2(uniforms.source_size);
    float3 color = sample_color(source, in.uv, uniforms);

    if (uniforms.sharpness > 0.0f) {
        // Contrast against the four neighbors, held inside their range so that edges get no halo.
        const float3 n = sample_color(source, in.uv - float2(0.0f, texel.y), uniforms);
        const float3 s = sample_color(source, in.uv + float2(0.0f, texel.y), uniforms);
        const float3 w = sample_color(source, in.uv - float2(texel.x, 0.0f), uniforms);
        const float3 e = sample_color(source, in.uv + float2(texel.x, 0.0f), uniforms);
        const float3 low = min(color, min(min(n, s), min(w, e)));
        const float3 high = max(color, max(max(n, s), max(w, e)));
        color = clamp(color + (color - (n + s + w + e) * 0.25f) * uniforms.sharpness, low, high);
    }

    color *= uniforms.exposure;
    const float headroom = max(uniforms.headroom, 1.0f);
    color = uniforms.tonemap != 0 ? aces(color / headroom) * headroom : min(color, headroom);

    if (uniforms.crt > 0.0f) {
        const float line = 0.5f + 0.5f * cos(in.uv.y * uniforms.source_size[1] * 2.0f * M_PI_F);
        const float2 centered = in.uv * 2.0f - 1.0f;
        const float vignette = 1.0f - 0.25f * dot(centered * centered, centered * centered);
        color *= mix(1.0f, (0.75f + 0.25f * line) * vignette, uniforms.crt);
    }
    return float4(color, 1.0f);
}
