// C interface of the runtime core: Xenos formats and tiling, guest memory, content package headers.
#ifndef XENON_IOS_CORE_H
#define XENON_IOS_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "xenon_ios_shader_types.h"

#ifdef __cplusplus
extern "C" {
#endif

// ---- formats ----

// How the GPU reorders the bytes of each 32-bit word it reads from big-endian memory.
typedef enum xenon_endian {
    XENON_ENDIAN_NONE = 0,
    XENON_ENDIAN_8IN16 = 1,
    XENON_ENDIAN_8IN32 = 2,
    XENON_ENDIAN_16IN32 = 3
} xenon_endian;

// Xenos texture format numbers, as in the low six bits of a console D3DFORMAT.
enum {
    XENON_FORMAT_8 = 2,                  // D3DFMT_L8, A8
    XENON_FORMAT_1_5_5_5 = 3,            // D3DFMT_A1R5G5B5
    XENON_FORMAT_5_6_5 = 4,              // D3DFMT_R5G6B5
    XENON_FORMAT_8_8_8_8 = 6,            // D3DFMT_A8R8G8B8
    XENON_FORMAT_2_10_10_10 = 7,         // D3DFMT_A2B10G10R10
    XENON_FORMAT_8_8 = 10,               // D3DFMT_A8L8
    XENON_FORMAT_4_4_4_4 = 15,           // D3DFMT_A4R4G4B4
    XENON_FORMAT_DXT1 = 18,              // D3DFMT_DXT1
    XENON_FORMAT_DXT2_3 = 19,            // D3DFMT_DXT3
    XENON_FORMAT_DXT4_5 = 20,            // D3DFMT_DXT5
    XENON_FORMAT_24_8 = 22,              // D3DFMT_D24S8
    XENON_FORMAT_24_8_FLOAT = 23,        // D3DFMT_D24FS8
    XENON_FORMAT_16_16 = 25,             // D3DFMT_G16R16
    XENON_FORMAT_16_16_16_16 = 26,       // D3DFMT_A16B16G16R16
    XENON_FORMAT_16_FLOAT = 30,          // D3DFMT_R16F
    XENON_FORMAT_16_16_FLOAT = 31,       // D3DFMT_G16R16F
    XENON_FORMAT_16_16_16_16_FLOAT = 32, // D3DFMT_A16B16G16R16F
    XENON_FORMAT_32_FLOAT = 36,          // D3DFMT_R32F
    XENON_FORMAT_32_32_32_32_FLOAT = 38, // D3DFMT_A32B32G32R32F
    XENON_FORMAT_DXN = 49,               // D3DFMT_DXN, BC5
    XENON_FORMAT_DXT5A = 59              // D3DFMT_DXT5A, BC4
};

typedef struct xenon_format_info {
    uint32_t gpu_format;
    uint32_t block_width;
    uint32_t block_height;
    uint32_t bytes_per_block;
    uint32_t default_endian; // xenon_endian
    bool is_depth;
    const char *name; // the D3DFMT_ name without its prefix
} xenon_format_info;

typedef struct xenon_texture_layout {
    uint32_t width_blocks;
    uint32_t height_blocks;
    uint32_t pitch_blocks;         // blocks from one row to the next in guest memory
    uint32_t aligned_height_blocks;
    uint64_t size_bytes;           // of the base level, a multiple of 4096
} xenon_texture_layout;

bool xenon_format_describe(uint32_t gpu_format, xenon_format_info *out);
// Takes a console D3DFORMAT value apart. False for a format that is not in the list above.
bool xenon_format_from_d3d(uint32_t d3d_format, uint32_t *gpu_format, xenon_endian *endian, bool *tiled);
bool xenon_format_layout(uint32_t gpu_format, uint32_t width, uint32_t height, bool tiled, xenon_texture_layout *out);

// Where block (x, y) of a 2D-tiled surface is, in blocks: what XGAddress2DTiledOffset returns. `bytes_per_block` is a
// power of two up to 16.
uint32_t xenon_tiled_offset_2d(uint32_t x, uint32_t y, uint32_t width_blocks, uint32_t bytes_per_block);
// The inverse: which block is at an offset.
void xenon_tiled_position_2d(uint32_t offset, uint32_t width_blocks, uint32_t bytes_per_block, uint32_t *x,
                             uint32_t *y);

// Untiles into, or tiles from, rows of `dest_row_bytes`. False if the parameters are not valid or a buffer is too
// small; the destination may be partly written then.
bool xenon_untile_2d(const xenon_untile_params *params, const void *source, void *dest, size_t dest_size);
bool xenon_tile_2d(const xenon_untile_params *params, const void *linear, size_t linear_size, void *tiled);

// In place. A last word that is not complete is left as it is.
void xenon_endian_swap(void *data, size_t size, xenon_endian endian);

// The [0, 32) floating-point color component with 3 exponent and 7 mantissa bits.
float xenon_float_7e3_decode(uint32_t bits);
uint32_t xenon_float_7e3_encode(float value);
// The [0, 2) depth of D24FS8 with 4 exponent and 20 mantissa bits.
float xenon_float_20e4_decode(uint32_t bits);

// Decodes a 4x4 block to 16 RGBA8 texels. `size` is that of the block; false for a format that is not compressed.
bool xenon_bc_decode(uint32_t gpu_format, const uint8_t *block, size_t size, uint8_t rgba[64]);

// ---- eDRAM ----

enum {
    XENON_EDRAM_TILE_COUNT = 2048,
    XENON_EDRAM_TILE_WIDTH = 80, // 32-bit samples
    XENON_EDRAM_TILE_HEIGHT = 16,
    XENON_EDRAM_SIZE = 10485760
};

typedef enum xenon_edram_format {
    XENON_EDRAM_8_8_8_8 = 0,
    XENON_EDRAM_8_8_8_8_GAMMA = 1,
    XENON_EDRAM_2_10_10_10 = 2,
    XENON_EDRAM_2_10_10_10_FLOAT = 3 // 7e3
} xenon_edram_format;

uint32_t xenon_edram_pitch_tiles(uint32_t width, uint32_t log2_samples);
// The index of a sample's 32-bit word. Addresses past the end of the eDRAM wrap.
uint32_t xenon_edram_sample_index(const xenon_edram_resolve_params *params, uint32_t x, uint32_t y, uint32_t sample);
// The reference for the shader: `edram` has XENON_EDRAM_SIZE bytes, `rgba` four floats per pixel.
bool xenon_edram_resolve(const xenon_edram_resolve_params *params, const uint32_t *edram, float *rgba,
                         size_t rgba_count);

// ---- guest memory ----

typedef struct xenon_memory xenon_memory;

// Reserves 4 GiB of address space. Nothing is accessible until it is committed. NULL if the system refuses.
xenon_memory *xenon_memory_create(void);
void xenon_memory_destroy(xenon_memory *memory);
// Where guest address 0 is.
uint8_t *xenon_memory_base(const xenon_memory *memory);
// At least 16 KiB, on every system.
size_t xenon_memory_page_size(const xenon_memory *memory);
// Rounded outwards to pages. Memory is zero when it is committed first, and again after a decommit.
bool xenon_memory_commit(xenon_memory *memory, uint32_t address, uint64_t size);
// Rounded inwards: a page that is only partly covered stays.
bool xenon_memory_decommit(xenon_memory *memory, uint32_t address, uint64_t size);
bool xenon_memory_is_committed(const xenon_memory *memory, uint32_t address, uint64_t size);

// Big-endian access that fails instead of faulting.
bool xenon_memory_read_u8(const xenon_memory *memory, uint32_t address, uint8_t *value);
bool xenon_memory_read_u16(const xenon_memory *memory, uint32_t address, uint16_t *value);
bool xenon_memory_read_u32(const xenon_memory *memory, uint32_t address, uint32_t *value);
bool xenon_memory_read_u64(const xenon_memory *memory, uint32_t address, uint64_t *value);
bool xenon_memory_write_u8(xenon_memory *memory, uint32_t address, uint8_t value);
bool xenon_memory_write_u16(xenon_memory *memory, uint32_t address, uint16_t value);
bool xenon_memory_write_u32(xenon_memory *memory, uint32_t address, uint32_t value);
bool xenon_memory_write_u64(xenon_memory *memory, uint32_t address, uint64_t value);

// ---- content packages ----

typedef enum xenon_package_result {
    XENON_PACKAGE_OK = 0,
    XENON_PACKAGE_UNREADABLE = 1,
    XENON_PACKAGE_NOT_A_PACKAGE = 2,
    XENON_PACKAGE_TRUNCATED_HEADER = 3,
    XENON_PACKAGE_BAD_HEADER = 4,
    XENON_PACKAGE_INCOMPLETE = 5, // the header is good, but blocks are missing at the end of the file
    // Only from unpacking:
    XENON_PACKAGE_UNSUPPORTED_VOLUME = 6, // SVOD
    XENON_PACKAGE_BAD_BLOCK = 7,          // a chain of blocks ends early or leads out of the package
    XENON_PACKAGE_BLOCK_REUSED = 8,       // a chain is a circle, or two share a block
    XENON_PACKAGE_BAD_FILE_TABLE = 9,
    XENON_PACKAGE_UNSAFE_PATH = 10, // a name such as "..", or with a slash, a colon or a zero in it
    XENON_PACKAGE_TOO_LARGE = 11,
    XENON_PACKAGE_DESTINATION_EXISTS = 12,
    XENON_PACKAGE_WRITE_FAILED = 13
} xenon_package_result;

typedef enum xenon_package_signature {
    XENON_SIGNATURE_CON = 0,
    XENON_SIGNATURE_LIVE = 1,
    XENON_SIGNATURE_PIRS = 2
} xenon_package_signature;

typedef struct xenon_package_info {
    uint32_t signature; // xenon_package_signature
    uint32_t content_type;
    uint32_t metadata_version;
    uint32_t title_id;
    uint32_t media_id;
    uint32_t version;
    uint32_t base_version;
    uint32_t header_size;
    uint64_t content_size;
    uint8_t disc_number;
    uint8_t disc_count;
    bool is_svod; // the data is in separate files next to this one
    uint32_t allocated_blocks; // STFS only
    uint32_t thumbnail_offset; // a PNG in the file; size 0 if there is none
    uint32_t thumbnail_size;
    // UTF-8 with a terminating zero. In English if the package has it, else in the first language it has.
    char display_name[385];
    char description[385];
    char publisher[193];
    char title_name[193];
} xenon_package_info;

typedef struct xenon_xex_info {
    uint32_t title_id;
    uint32_t media_id;
    uint32_t version;
    uint32_t base_version;
    uint8_t disc_number;
    uint8_t disc_count;
} xenon_xex_info;

enum { XENON_PACKAGE_HEADER_SIZE = 0x971A };

// `size` bytes from the start of a file that is `file_size` bytes long.
xenon_package_result xenon_package_inspect(const void *data, size_t size, uint64_t file_size, xenon_package_info *out);
xenon_package_result xenon_package_inspect_file(const char *utf8_path, xenon_package_info *out);
const char *xenon_package_result_text(xenon_package_result result);
// "Saved Game", "Arcade Title", ...
const char *xenon_content_type_name(uint32_t content_type);

// The execution info of an executable such as the default.xex of an extracted disc. False if it has none.
bool xenon_xex_inspect(const void *data, size_t size, xenon_xex_info *out);
bool xenon_xex_inspect_file(const char *utf8_path, xenon_xex_info *out);

#ifdef __cplusplus
}
#endif

#endif
