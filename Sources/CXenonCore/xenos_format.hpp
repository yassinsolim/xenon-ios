// Xenos surface formats, 2D tiling, block compression and the eDRAM, on the CPU. Shaders/XenosMetal.metal does the
// same on the GPU; the tests hold one against the other.
#pragma once

#include "xenon_ios_core.h"

#include <array>
#include <cstdint>
#include <optional>
#include <span>

namespace xenon {

struct D3dFormat {
    std::uint32_t gpu_format;
    xenon_endian endian;
    bool tiled;
};

std::span<const xenon_format_info> format_table() noexcept;
const xenon_format_info *find_format(std::uint32_t gpu_format) noexcept;
std::optional<D3dFormat> decode_d3d_format(std::uint32_t value) noexcept;
std::optional<xenon_texture_layout> texture_layout(std::uint32_t gpu_format, std::uint32_t width, std::uint32_t height,
                                                   bool tiled) noexcept;

// Byte address of a block in a 2D-tiled surface. `pitch_blocks` is a multiple of 32.
std::uint32_t tiled_address_2d(std::uint32_t x, std::uint32_t y, std::uint32_t pitch_blocks,
                               std::uint32_t log2_bytes) noexcept;

struct BlockPosition {
    std::uint32_t x;
    std::uint32_t y;
};

BlockPosition tiled_position_2d(std::uint32_t address, std::uint32_t pitch_blocks, std::uint32_t log2_bytes) noexcept;

// The endian modes only move bytes within a 32-bit word, so byte `a` of the swapped memory is byte `a ^ mask`.
constexpr std::uint32_t endian_address_mask(std::uint32_t endian) noexcept {
    constexpr std::array<std::uint32_t, 4> masks{0, 1, 3, 2};
    return masks[endian & 3];
}

std::array<float, 4> edram_decode(std::uint32_t word, std::uint32_t format) noexcept;
float gamma_to_linear(std::uint32_t gamma8) noexcept;
float linear_to_gamma(float linear) noexcept;

} // namespace xenon
