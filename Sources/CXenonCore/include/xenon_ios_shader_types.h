// Parameter blocks of Shaders/XenosMetal.metal. Every field is 32 bits wide, so C, Swift and MSL agree on the layout
// without padding; the shader declares the same structures.
#ifndef XENON_IOS_SHADER_TYPES_H
#define XENON_IOS_SHADER_TYPES_H

#include <stdint.h>

// xenos_untile_2d and xenos_untile_2d_buffer. Sizes are in blocks: texels, or 4x4 texels for the DXT formats.
typedef struct xenon_untile_params {
    uint32_t width_blocks;
    uint32_t height_blocks;
    uint32_t pitch_blocks;         // rounded up to 32 by the shader
    uint32_t log2_bytes_per_block; // 0 to 4
    uint32_t endian;               // xenon_endian
    uint32_t source_offset;        // bytes, a multiple of 4
    uint32_t source_size;          // bytes of the source buffer that may be read
    uint32_t dest_row_bytes;       // xenos_untile_2d_buffer only, a multiple of 4
} xenon_untile_params;

// xenos_endian_swap_u32.
typedef struct xenon_endian_swap_params {
    uint32_t word_count;
    uint32_t endian;
} xenon_endian_swap_params;

// xenos_bcn_unpack_rgba8. The source is linear and already in little-endian order.
typedef struct xenon_bcn_params {
    uint32_t width;
    uint32_t height;
    uint32_t source_row_bytes;
    uint32_t gpu_format; // XENON_FORMAT_DXT1, _DXT2_3, _DXT4_5, _DXT5A or _DXN
} xenon_bcn_params;

// xenos_edram_msaa_resolve.
typedef struct xenon_edram_resolve_params {
    uint32_t base_tile;    // in 5120-byte eDRAM tiles
    uint32_t pitch_tiles;  // xenon_edram_pitch_tiles()
    uint32_t log2_samples; // 0: 1x, 1: 2x, 2: 4x
    uint32_t format;       // xenon_edram_format
    uint32_t sample_mask;  // samples that are averaged; 0 means all
    uint32_t width;
    uint32_t height;
    int32_t exponent_bias; // the color is scaled by 2 to this power
    uint32_t encode_gamma; // 1: write with the console's piecewise gamma curve
} xenon_edram_resolve_params;

// xenos_present_tonemap_vertex and xenos_present_tonemap_fragment.
typedef struct xenon_present_uniforms {
    float clip_scale[2]; // size of the image on the drawable, 1 is all of it
    float uv_scale[2];   // part of the image that is shown
    float uv_offset[2];
    float source_size[2]; // pixels
    float exposure;
    float headroom;  // brightest value of the display relative to SDR white; 1 for SDR
    float sharpness; // 0 to 1
    float crt;       // 0 to 1
    uint32_t tonemap;             // 0: clamp, 1: filmic ACES
    uint32_t source_gamma_encoded; // 1: the source holds sRGB-encoded values in a format without _srgb
} xenon_present_uniforms;

#endif
