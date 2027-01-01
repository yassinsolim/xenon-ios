#include "xenos_format.hpp"

#include <algorithm>
#include <bit>
#include <cmath>
#include <cstring>

namespace xenon {
namespace {

constexpr std::array<xenon_format_info, 21> formats{{
    {XENON_FORMAT_8, 1, 1, 1, XENON_ENDIAN_NONE, false, "L8"},
    {XENON_FORMAT_1_5_5_5, 1, 1, 2, XENON_ENDIAN_8IN16, false, "A1R5G5B5"},
    {XENON_FORMAT_5_6_5, 1, 1, 2, XENON_ENDIAN_8IN16, false, "R5G6B5"},
    {XENON_FORMAT_8_8_8_8, 1, 1, 4, XENON_ENDIAN_8IN32, false, "A8R8G8B8"},
    {XENON_FORMAT_2_10_10_10, 1, 1, 4, XENON_ENDIAN_8IN32, false, "A2B10G10R10"},
    {XENON_FORMAT_8_8, 1, 1, 2, XENON_ENDIAN_8IN16, false, "A8L8"},
    {XENON_FORMAT_4_4_4_4, 1, 1, 2, XENON_ENDIAN_8IN16, false, "A4R4G4B4"},
    {XENON_FORMAT_DXT1, 4, 4, 8, XENON_ENDIAN_8IN16, false, "DXT1"},
    {XENON_FORMAT_DXT2_3, 4, 4, 16, XENON_ENDIAN_8IN16, false, "DXT3"},
    {XENON_FORMAT_DXT4_5, 4, 4, 16, XENON_ENDIAN_8IN16, false, "DXT5"},
    {XENON_FORMAT_24_8, 1, 1, 4, XENON_ENDIAN_8IN32, true, "D24S8"},
    {XENON_FORMAT_24_8_FLOAT, 1, 1, 4, XENON_ENDIAN_8IN32, true, "D24FS8"},
    {XENON_FORMAT_16_16, 1, 1, 4, XENON_ENDIAN_8IN16, false, "G16R16"},
    {XENON_FORMAT_16_16_16_16, 1, 1, 8, XENON_ENDIAN_8IN16, false, "A16B16G16R16"},
    {XENON_FORMAT_16_FLOAT, 1, 1, 2, XENON_ENDIAN_8IN16, false, "R16F"},
    {XENON_FORMAT_16_16_FLOAT, 1, 1, 4, XENON_ENDIAN_8IN16, false, "G16R16F"},
    {XENON_FORMAT_16_16_16_16_FLOAT, 1, 1, 8, XENON_ENDIAN_8IN16, false, "A16B16G16R16F"},
    {XENON_FORMAT_32_FLOAT, 1, 1, 4, XENON_ENDIAN_8IN32, false, "R32F"},
    {XENON_FORMAT_32_32_32_32_FLOAT, 1, 1, 16, XENON_ENDIAN_8IN32, false, "A32B32G32R32F"},
    {XENON_FORMAT_DXN, 4, 4, 16, XENON_ENDIAN_8IN16, false, "DXN"},
    {XENON_FORMAT_DXT5A, 4, 4, 8, XENON_ENDIAN_8IN16, false, "DXT5A"},
}};

constexpr std::uint32_t max_dimension = 8192;
constexpr std::uint64_t page_size = 4096;

constexpr std::uint32_t align32(std::uint32_t value) noexcept { return (value + 31) & ~31u; }

std::uint32_t load_le16(const std::uint8_t *bytes) noexcept {
    return static_cast<std::uint32_t>(bytes[0] | bytes[1] << 8);
}

// A palette and sixteen 2-bit indices. `opaque` is the four-color mode of DXT3 and DXT5, which ignores the order of
// the end points.
void decode_color(const std::uint8_t *block, bool opaque, std::uint8_t *rgba) noexcept {
    const std::uint32_t c0 = load_le16(block);
    const std::uint32_t c1 = load_le16(block + 2);
    std::uint32_t palette[4][4];
    const auto expand = [](std::uint32_t c, std::uint32_t *out) {
        const std::uint32_t r = c >> 11;
        const std::uint32_t g = c >> 5 & 63;
        const std::uint32_t b = c & 31;
        out[0] = r << 3 | r >> 2;
        out[1] = g << 2 | g >> 4;
        out[2] = b << 3 | b >> 2;
        out[3] = 255;
    };
    expand(c0, palette[0]);
    expand(c1, palette[1]);
    const bool four = opaque || c0 > c1;
    for (int i = 0; i < 3; ++i) {
        const std::uint32_t a = palette[0][i];
        const std::uint32_t b = palette[1][i];
        palette[2][i] = four ? (2 * a + b + 1) / 3 : (a + b) / 2;
        palette[3][i] = four ? (a + 2 * b + 1) / 3 : 0;
    }
    palette[2][3] = 255;
    palette[3][3] = four ? 255 : 0;
    const std::uint32_t indices = load_le16(block + 4) | load_le16(block + 6) << 16;
    for (std::size_t i = 0; i < 16; ++i) {
        const std::uint32_t *color = palette[indices >> (2 * i) & 3];
        for (std::size_t c = 0; c < 4; ++c) {
            rgba[4 * i + c] = static_cast<std::uint8_t>(color[c]);
        }
    }
}

// Two end points and sixteen 3-bit indices, written to every fourth byte.
void decode_channel(const std::uint8_t *block, std::uint8_t *out) noexcept {
    const std::uint32_t a = block[0];
    const std::uint32_t b = block[1];
    std::uint32_t palette[8]{a, b, 0, 0, 0, 0, 0, 255};
    const std::uint32_t steps = a > b ? 7 : 5;
    for (std::uint32_t i = 1; i < steps; ++i) {
        palette[i + 1] = ((steps - i) * a + i * b + steps / 2) / steps;
    }
    std::uint64_t indices = 0;
    for (int i = 5; i >= 0; --i) {
        indices = indices << 8 | block[2 + i];
    }
    for (std::size_t i = 0; i < 16; ++i) {
        out[4 * i] = static_cast<std::uint8_t>(palette[indices >> (3 * i) & 7]);
    }
}

bool valid_untile(const xenon_untile_params &p) noexcept {
    return p.width_blocks != 0 && p.height_blocks != 0 && p.width_blocks <= max_dimension &&
           p.height_blocks <= max_dimension && p.pitch_blocks >= p.width_blocks && p.pitch_blocks <= max_dimension &&
           p.log2_bytes_per_block <= 4 && p.endian <= XENON_ENDIAN_16IN32 && p.source_offset % 4 == 0 &&
           p.dest_row_bytes >= p.width_blocks << p.log2_bytes_per_block;
}

// Calls `move(tiled address, linear address, mask)` for every block. False when one is outside its buffer.
template <typename Move>
bool for_each_block(const xenon_untile_params &p, std::size_t linear_size, Move move) noexcept {
    if (!valid_untile(p)) {
        return false;
    }
    const std::uint32_t pitch = align32(p.pitch_blocks);
    const std::uint32_t bytes = 1u << p.log2_bytes_per_block;
    const std::uint64_t linear_end = std::uint64_t{p.dest_row_bytes} * (p.height_blocks - 1) +
                                     std::uint64_t{p.width_blocks} * bytes;
    if (linear_end > linear_size) {
        return false;
    }
    const std::uint32_t mask = endian_address_mask(p.endian);
    for (std::uint32_t y = 0; y < p.height_blocks; ++y) {
        for (std::uint32_t x = 0; x < p.width_blocks; ++x) {
            const std::uint64_t at =
                std::uint64_t{p.source_offset} + tiled_address_2d(x, y, pitch, p.log2_bytes_per_block);
            if (((at + bytes + 3) & ~std::uint64_t{3}) > p.source_size) {
                return false;
            }
            move(static_cast<std::size_t>(at), std::size_t{p.dest_row_bytes} * y + std::size_t{x} * bytes, bytes,
                 mask);
        }
    }
    return true;
}

} // namespace

std::span<const xenon_format_info> format_table() noexcept { return formats; }

const xenon_format_info *find_format(std::uint32_t gpu_format) noexcept {
    const auto found = std::ranges::find(formats, gpu_format, &xenon_format_info::gpu_format);
    return found == formats.end() ? nullptr : &*found;
}

std::optional<D3dFormat> decode_d3d_format(std::uint32_t value) noexcept {
    // Bits 0 to 5: the GPU's format, 6 and 7: endian mode, 8: tiled. Signs and swizzles above do not move bytes.
    const std::uint32_t format = value & 0x3F;
    if (find_format(format) == nullptr) {
        return std::nullopt;
    }
    return D3dFormat{format, static_cast<xenon_endian>(value >> 6 & 3), (value & 0x100) != 0};
}

std::optional<xenon_texture_layout> texture_layout(std::uint32_t gpu_format, std::uint32_t width, std::uint32_t height,
                                                   bool tiled) noexcept {
    const xenon_format_info *info = find_format(gpu_format);
    if (info == nullptr || width == 0 || height == 0 || width > max_dimension || height > max_dimension) {
        return std::nullopt;
    }
    xenon_texture_layout layout{};
    layout.width_blocks = (width + info->block_width - 1) / info->block_width;
    layout.height_blocks = (height + info->block_height - 1) / info->block_height;
    layout.pitch_blocks = align32(layout.width_blocks);
    if (!tiled) { // rows of linear textures are multiples of 256 bytes
        const std::uint32_t blocks = std::max(256 / info->bytes_per_block, 32u);
        layout.pitch_blocks = (layout.width_blocks + blocks - 1) / blocks * blocks;
    }
    layout.aligned_height_blocks = align32(layout.height_blocks);
    const std::uint64_t size =
        std::uint64_t{layout.pitch_blocks} * layout.aligned_height_blocks * info->bytes_per_block;
    layout.size_bytes = (size + page_size - 1) / page_size * page_size;
    return layout;
}

// A surface is made of macro tiles of 32x32 blocks, in rows. The rest of the address decides which memory bank and
// channel a block is in, and is spread over the address like this:
//
//   bits 0-3, 5, 8-10, 12 and up   linear part: macro tile, y[3:1], x[2:0], scaled by the size of a block
//   bit 4                          y[0]
//   bits 6-7                       channel: x[4:3], with y[3] added to its upper bit
//   bit 11                         bank: y[4]
std::uint32_t tiled_address_2d(std::uint32_t x, std::uint32_t y, std::uint32_t pitch_blocks,
                               std::uint32_t log2_bytes) noexcept {
    const std::uint32_t macro = (y >> 5) * (pitch_blocks >> 5) + (x >> 5);
    const std::uint32_t linear = (macro << 6 | (y >> 1 & 7) << 3 | (x & 7)) << log2_bytes;
    const std::uint32_t channel = (x >> 3 & 3) ^ (y >> 3 & 1) << 1;
    const std::uint32_t bank = y >> 4 & 1;
    return (linear & 15) | (y & 1) << 4 | (linear >> 4 & 1) << 5 | channel << 6 | (linear >> 5 & 7) << 8 |
           bank << 11 | linear >> 8 << 12;
}

BlockPosition tiled_position_2d(std::uint32_t address, std::uint32_t pitch_blocks, std::uint32_t log2_bytes) noexcept {
    const std::uint32_t linear =
        (address & 15) | (address >> 5 & 1) << 4 | (address >> 8 & 7) << 5 | address >> 12 << 8;
    const std::uint32_t block = linear >> log2_bytes;
    const std::uint32_t macro = block >> 6;
    const std::uint32_t macro_pitch = pitch_blocks >> 5;
    const std::uint32_t y31 = block >> 3 & 7;
    const std::uint32_t x43 = (address >> 6 & 3) ^ (y31 >> 2) << 1;
    return {(macro % macro_pitch) << 5 | x43 << 3 | (block & 7),
            (macro / macro_pitch) << 5 | (address >> 11 & 1) << 4 | y31 << 1 | (address >> 4 & 1)};
}

// The console's stand-in for sRGB: four straight pieces between 8-bit gamma and 10-bit linear values.
float gamma_to_linear(std::uint32_t gamma8) noexcept {
    const std::uint32_t g = std::min(gamma8, 255u);
    const std::uint32_t slope = g < 64 ? 1 : g < 96 ? 2 : g < 192 ? 4 : 8;
    const std::uint32_t start = g < 64 ? 0 : g < 96 ? 64 : g < 192 ? 256 : 1024;
    const std::uint32_t linear = g * slope - start;
    return static_cast<float>(linear + (linear * slope >> 10)) / 1023.0f;
}

float linear_to_gamma(float linear) noexcept {
    const float l = linear > 0.0f ? std::min(linear, 1.0f) * 1023.0f : 0.0f; // NaN is 0
    const float g = l < 64.0f    ? std::trunc(l)
                    : l < 128.0f ? std::trunc(l / 2.0f) + 32.0f
                    : l < 512.0f ? std::trunc(l / 4.0f) + 64.0f
                                 : std::trunc(l / 8.0f) + 128.0f;
    return g / 255.0f;
}

std::array<float, 4> edram_decode(std::uint32_t word, std::uint32_t format) noexcept {
    switch (format) {
    case XENON_EDRAM_8_8_8_8_GAMMA:
        return {gamma_to_linear(word & 255), gamma_to_linear(word >> 8 & 255), gamma_to_linear(word >> 16 & 255),
                static_cast<float>(word >> 24) / 255.0f};
    case XENON_EDRAM_2_10_10_10:
        return {static_cast<float>(word & 1023) / 1023.0f, static_cast<float>(word >> 10 & 1023) / 1023.0f,
                static_cast<float>(word >> 20 & 1023) / 1023.0f, static_cast<float>(word >> 30) / 3.0f};
    case XENON_EDRAM_2_10_10_10_FLOAT:
        return {xenon_float_7e3_decode(word), xenon_float_7e3_decode(word >> 10), xenon_float_7e3_decode(word >> 20),
                static_cast<float>(word >> 30) / 3.0f};
    default:
        return {static_cast<float>(word & 255) / 255.0f, static_cast<float>(word >> 8 & 255) / 255.0f,
                static_cast<float>(word >> 16 & 255) / 255.0f, static_cast<float>(word >> 24) / 255.0f};
    }
}

} // namespace xenon

using namespace xenon;

extern "C" {

bool xenon_format_describe(uint32_t gpu_format, xenon_format_info *out) {
    const xenon_format_info *info = find_format(gpu_format);
    if (info == nullptr || out == nullptr) {
        return false;
    }
    *out = *info;
    return true;
}

bool xenon_format_from_d3d(uint32_t d3d_format, uint32_t *gpu_format, xenon_endian *endian, bool *tiled) {
    const auto decoded = decode_d3d_format(d3d_format);
    if (!decoded || gpu_format == nullptr || endian == nullptr || tiled == nullptr) {
        return false;
    }
    *gpu_format = decoded->gpu_format;
    *endian = decoded->endian;
    *tiled = decoded->tiled;
    return true;
}

bool xenon_format_layout(uint32_t gpu_format, uint32_t width, uint32_t height, bool tiled, xenon_texture_layout *out) {
    const auto layout = texture_layout(gpu_format, width, height, tiled);
    if (!layout || out == nullptr) {
        return false;
    }
    *out = *layout;
    return true;
}

uint32_t xenon_tiled_offset_2d(uint32_t x, uint32_t y, uint32_t width_blocks, uint32_t bytes_per_block) {
    const auto log2 = static_cast<std::uint32_t>(std::countr_zero(bytes_per_block | 16u));
    return tiled_address_2d(x, y, align32(width_blocks), log2) >> log2;
}

void xenon_tiled_position_2d(uint32_t offset, uint32_t width_blocks, uint32_t bytes_per_block, uint32_t *x,
                             uint32_t *y) {
    const auto log2 = static_cast<std::uint32_t>(std::countr_zero(bytes_per_block | 16u));
    const BlockPosition position = tiled_position_2d(offset << log2, std::max(align32(width_blocks), 32u), log2);
    *x = position.x;
    *y = position.y;
}

bool xenon_untile_2d(const xenon_untile_params *params, const void *source, void *dest, size_t dest_size) {
    const auto *from = static_cast<const std::uint8_t *>(source);
    auto *to = static_cast<std::uint8_t *>(dest);
    return for_each_block(*params, dest_size,
                          [&](std::size_t tiled, std::size_t linear, std::uint32_t bytes, std::uint32_t mask) {
                              for (std::size_t i = 0; i < bytes; ++i) {
                                  to[linear + i] = from[(tiled + i) ^ mask];
                              }
                          });
}

bool xenon_tile_2d(const xenon_untile_params *params, const void *linear, size_t linear_size, void *tiled) {
    const auto *from = static_cast<const std::uint8_t *>(linear);
    auto *to = static_cast<std::uint8_t *>(tiled);
    return for_each_block(*params, linear_size,
                          [&](std::size_t at, std::size_t row, std::uint32_t bytes, std::uint32_t mask) {
                              for (std::size_t i = 0; i < bytes; ++i) {
                                  to[(at + i) ^ mask] = from[row + i];
                              }
                          });
}

void xenon_endian_swap(void *data, size_t size, xenon_endian endian) {
    auto *bytes = static_cast<std::uint8_t *>(data);
    const std::uint32_t mask = endian_address_mask(endian);
    if (mask == 0) {
        return;
    }
    for (std::size_t at = 0; at + 4 <= size; at += 4) {
        std::uint8_t word[4];
        std::memcpy(word, bytes + at, 4);
        for (std::uint32_t i = 0; i < 4; ++i) {
            bytes[at + i] = word[i ^ mask];
        }
    }
}

float xenon_float_7e3_decode(uint32_t bits) {
    const std::uint32_t exponent = bits >> 7 & 7;
    const std::uint32_t mantissa = bits & 127;
    if (exponent == 0) {
        return static_cast<float>(mantissa) / 512.0f;
    }
    return std::bit_cast<float>((exponent + 124) << 23 | mantissa << 16);
}

uint32_t xenon_float_7e3_encode(float value) {
    if (!(value > 0.0f)) { // NaN as well
        return 0;
    }
    if (value >= 31.875f) {
        return 0x3FF;
    }
    // Nearest, ties to even. A mantissa that overflows carries into the exponent, which is right.
    if (value < 0.25f) {
        const float scaled = value * 512.0f;
        auto whole = static_cast<std::uint32_t>(scaled);
        const float rest = scaled - static_cast<float>(whole);
        whole += rest > 0.5f || (rest == 0.5f && (whole & 1) != 0) ? 1 : 0;
        return whole;
    }
    const std::uint32_t bits = std::bit_cast<std::uint32_t>(value) - (124u << 23);
    return std::min((bits + 0x7FFF + (bits >> 16 & 1)) >> 16, 0x3FFu);
}

float xenon_float_20e4_decode(uint32_t bits) {
    const std::uint32_t exponent = bits >> 20 & 15;
    const std::uint32_t mantissa = bits & 0xFFFFF;
    if (exponent == 0) {
        return std::ldexp(static_cast<float>(mantissa), -34);
    }
    return std::bit_cast<float>((exponent + 112) << 23 | mantissa << 3);
}

bool xenon_bc_decode(uint32_t gpu_format, const uint8_t *block, size_t size, uint8_t rgba[64]) {
    const xenon_format_info *info = find_format(gpu_format);
    if (info == nullptr || info->block_width != 4 || size < info->bytes_per_block) {
        return false;
    }
    switch (gpu_format) {
    case XENON_FORMAT_DXT1:
        decode_color(block, false, rgba);
        break;
    case XENON_FORMAT_DXT2_3:
        decode_color(block + 8, true, rgba);
        for (std::size_t i = 0; i < 16; ++i) {
            rgba[4 * i + 3] = static_cast<std::uint8_t>((block[i / 2] >> (i % 2 * 4) & 15) * 17);
        }
        break;
    case XENON_FORMAT_DXT4_5:
        decode_color(block + 8, true, rgba);
        decode_channel(block, rgba + 3);
        break;
    default: // DXT5A is red, DXN red and green
        for (std::size_t i = 0; i < 16; ++i) {
            rgba[4 * i + 1] = rgba[4 * i + 2] = 0;
            rgba[4 * i + 3] = 255;
        }
        decode_channel(block, rgba);
        if (gpu_format == XENON_FORMAT_DXN) {
            decode_channel(block + 8, rgba + 1);
        }
        break;
    }
    return true;
}

uint32_t xenon_edram_pitch_tiles(uint32_t width, uint32_t log2_samples) {
    const std::uint32_t samples = log2_samples == 2 ? width * 2 : width;
    return (samples + XENON_EDRAM_TILE_WIDTH - 1) / XENON_EDRAM_TILE_WIDTH;
}

uint32_t xenon_edram_sample_index(const xenon_edram_resolve_params *params, uint32_t x, uint32_t y, uint32_t sample) {
    // 2x puts its samples below each other. 4x has 0 and 1 in the left column, 2 and 3 in the right one.
    const std::uint32_t sx = params->log2_samples == 2 ? x * 2 + (sample >> 1 & 1) : x;
    const std::uint32_t sy = params->log2_samples == 0 ? y : y * 2 + (sample & 1);
    const std::uint32_t tile = params->base_tile + sy / XENON_EDRAM_TILE_HEIGHT * params->pitch_tiles +
                               sx / XENON_EDRAM_TILE_WIDTH;
    return tile % XENON_EDRAM_TILE_COUNT * (XENON_EDRAM_TILE_WIDTH * XENON_EDRAM_TILE_HEIGHT) +
           sy % XENON_EDRAM_TILE_HEIGHT * XENON_EDRAM_TILE_WIDTH + sx % XENON_EDRAM_TILE_WIDTH;
}

bool xenon_edram_resolve(const xenon_edram_resolve_params *params, const uint32_t *edram, float *rgba,
                         size_t rgba_count) {
    const xenon_edram_resolve_params &p = *params;
    if (p.log2_samples > 2 || p.format > XENON_EDRAM_2_10_10_10_FLOAT || p.pitch_tiles == 0 ||
        p.width > max_dimension || p.height > max_dimension ||
        rgba_count < std::uint64_t{p.width} * p.height * 4) {
        return false;
    }
    const std::uint32_t all = (1u << (1u << p.log2_samples)) - 1;
    const std::uint32_t mask = (p.sample_mask & all) != 0 ? p.sample_mask & all : all;
    const float scale = std::ldexp(1.0f / static_cast<float>(std::popcount(mask)), p.exponent_bias);
    const float alpha_scale = 1.0f / static_cast<float>(std::popcount(mask));
    for (std::uint32_t y = 0; y < p.height; ++y) {
        for (std::uint32_t x = 0; x < p.width; ++x) {
            std::array<float, 4> sum{};
            for (std::uint32_t sample = 0; sample < 4; ++sample) {
                if ((mask >> sample & 1) != 0) {
                    const auto color = edram_decode(edram[xenon_edram_sample_index(params, x, y, sample)], p.format);
                    for (std::size_t c = 0; c < 4; ++c) {
                        sum[c] += color[c];
                    }
                }
            }
            for (std::size_t c = 0; c < 3; ++c) {
                const float value = sum[c] * scale;
                *rgba++ = p.encode_gamma != 0 ? linear_to_gamma(value) : value;
            }
            *rgba++ = sum[3] * alpha_scale;
        }
    }
    return true;
}

} // extern "C"
