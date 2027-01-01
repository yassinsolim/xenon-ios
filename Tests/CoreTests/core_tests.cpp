// The portable part of the tests: runs on Windows, Linux and macOS without Xcode.
#include "check.hpp"
#include "frame_pacer.hpp"
#include "memory_arena.hpp"
#include "stfs_inspector.hpp"
#include "xenon_ios_port.h"
#include "xenon_ios_xam.h"
#include "xenos_format.hpp"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <limits>
#include <string>
#include <vector>

namespace {

// The address formula in the closed form it is usually published in, as a second opinion.
std::uint32_t published_offset(std::uint32_t x, std::uint32_t y, std::uint32_t width, std::uint32_t pitch) {
    const std::uint32_t aligned = (width + 31) & ~31u;
    const std::uint32_t log = (pitch >> 2) + ((pitch >> 1) >> (pitch >> 2));
    const std::uint32_t macro = ((x >> 5) + (y >> 5) * (aligned >> 5)) << (log + 7);
    const std::uint32_t micro = ((x & 7) + ((y & 6) << 2)) << log;
    const std::uint32_t o = macro + ((micro & ~15u) << 1) + (micro & 15) + ((y & 8) << (3 + log)) + ((y & 1) << 4);
    return (((o & ~511u) << 3) + ((o & 448) << 2) + (o & 63) + ((y & 16) << 7) +
            ((((y & 8) >> 2) + (x >> 3)) & 3) * 64) >> log;
}

void tiling() {
    // Worked out by hand from the bit layout.
    CHECK(xenon_tiled_offset_2d(0, 0, 32, 4) == 0);
    CHECK(xenon_tiled_offset_2d(1, 0, 32, 4) == 1);
    CHECK(xenon_tiled_offset_2d(0, 1, 32, 4) == 4);     // y[0] is address bit 4
    CHECK(xenon_tiled_offset_2d(4, 0, 32, 4) == 8);     // linear bit 4 goes to address bit 5
    CHECK(xenon_tiled_offset_2d(8, 0, 32, 4) == 16);    // channel 1
    CHECK(xenon_tiled_offset_2d(0, 8, 32, 4) == 288);   // channel 2, and y[3] in the linear part
    CHECK(xenon_tiled_offset_2d(0, 16, 32, 4) == 512);  // the other bank
    CHECK(xenon_tiled_offset_2d(32, 0, 64, 4) == 1024); // the next macro tile
    CHECK(xenon_tiled_offset_2d(31, 31, 32, 4) == 991);

    bool as_published = true;
    for (const std::uint32_t bytes : {1u, 2u, 4u, 8u, 16u}) {
        for (const std::uint32_t width : {1u, 32u, 33u, 320u, 1280u}) {
            for (std::uint32_t y = 0; y < 96; ++y) {
                for (std::uint32_t x = 0; x < width; ++x) {
                    as_published = as_published && xenon_tiled_offset_2d(x, y, width, bytes) ==
                                                       published_offset(x, y, width, bytes);
                }
            }
        }
    }
    CHECK(as_published);

    // Every block has its own place inside the surface, and the inverse finds it.
    for (std::uint32_t log = 0; log <= 4; ++log) {
        constexpr std::uint32_t pitch = 128;
        constexpr std::uint32_t height = 64;
        std::vector<bool> used(std::size_t{pitch} * height);
        bool good = true;
        for (std::uint32_t y = 0; y < height; ++y) {
            for (std::uint32_t x = 0; x < pitch; ++x) {
                const std::uint32_t offset = xenon_tiled_offset_2d(x, y, pitch, 1u << log);
                good = good && offset < used.size() && !used[offset];
                if (!good) {
                    break;
                }
                used[offset] = true;
                std::uint32_t back_x = 0;
                std::uint32_t back_y = 0;
                xenon_tiled_position_2d(offset, pitch, 1u << log, &back_x, &back_y);
                good = back_x == x && back_y == y;
            }
        }
        CHECK(good);
    }
}

void untiling() {
    for (const auto &[format, endian] : {std::pair{XENON_FORMAT_8, XENON_ENDIAN_8IN32},
                                         std::pair{XENON_FORMAT_5_6_5, XENON_ENDIAN_8IN16},
                                         std::pair{XENON_FORMAT_8_8_8_8, XENON_ENDIAN_8IN32},
                                         std::pair{XENON_FORMAT_DXT1, XENON_ENDIAN_8IN16},
                                         std::pair{XENON_FORMAT_DXT4_5, XENON_ENDIAN_16IN32}}) {
        const auto layout = xenon::texture_layout(static_cast<std::uint32_t>(format), 200, 120, true);
        const auto *info = xenon::find_format(static_cast<std::uint32_t>(format));
        CHECK(layout && info != nullptr);
        xenon_untile_params p{};
        p.width_blocks = layout->width_blocks;
        p.height_blocks = layout->height_blocks;
        p.pitch_blocks = layout->pitch_blocks;
        p.log2_bytes_per_block = static_cast<std::uint32_t>(std::countr_zero(info->bytes_per_block));
        p.endian = static_cast<std::uint32_t>(endian);
        p.source_size = static_cast<std::uint32_t>(layout->size_bytes);
        p.dest_row_bytes = p.width_blocks * info->bytes_per_block;
        std::vector<std::uint8_t> linear(std::size_t{p.dest_row_bytes} * p.height_blocks);
        for (std::size_t i = 0; i < linear.size(); ++i) {
            linear[i] = static_cast<std::uint8_t>(i * 31 + (i >> 8));
        }
        std::vector<std::uint8_t> tiled(static_cast<std::size_t>(layout->size_bytes));
        std::vector<std::uint8_t> back(linear.size());
        CHECK(xenon_tile_2d(&p, linear.data(), linear.size(), tiled.data()));
        CHECK(xenon_untile_2d(&p, tiled.data(), back.data(), back.size()));
        CHECK(back == linear);

        CHECK(!xenon_untile_2d(&p, tiled.data(), back.data(), back.size() - 1));
        p.source_size /= 2;
        CHECK(!xenon_untile_2d(&p, tiled.data(), back.data(), back.size()));
    }
    std::uint8_t out[4];
    const std::uint8_t big_endian[4]{0x11, 0x22, 0x33, 0x44};
    xenon_untile_params one{1, 1, 1, 2, XENON_ENDIAN_8IN32, 0, 4, 4};
    CHECK(xenon_untile_2d(&one, big_endian, out, 4) && out[0] == 0x44 && out[3] == 0x11);
    one.pitch_blocks = 0;
    CHECK(!xenon_untile_2d(&one, big_endian, out, 4));
}

void formats() {
    std::uint32_t format = 0;
    xenon_endian endian{};
    bool tiled = false;
    CHECK(xenon_format_from_d3d(0x18280186, &format, &endian, &tiled)); // A8R8G8B8
    CHECK(format == XENON_FORMAT_8_8_8_8 && endian == XENON_ENDIAN_8IN32 && tiled);
    CHECK(xenon_format_from_d3d(0x1A200052, &format, &endian, &tiled)); // linear DXT1
    CHECK(format == XENON_FORMAT_DXT1 && endian == XENON_ENDIAN_8IN16 && !tiled);
    CHECK(!xenon_format_from_d3d(0x3F, &format, &endian, &tiled));

    xenon_texture_layout layout{};
    CHECK(xenon_format_layout(XENON_FORMAT_8_8_8_8, 1280, 720, true, &layout));
    CHECK(layout.pitch_blocks == 1280 && layout.aligned_height_blocks == 736 && layout.size_bytes == 1280 * 736 * 4);
    CHECK(xenon_format_layout(XENON_FORMAT_DXT1, 130, 130, true, &layout));
    CHECK(layout.width_blocks == 33 && layout.pitch_blocks == 64 && layout.size_bytes == 64 * 64 * 8);
    CHECK(xenon_format_layout(XENON_FORMAT_8, 10, 10, false, &layout) && layout.pitch_blocks == 256);
    CHECK(!xenon_format_layout(XENON_FORMAT_8, 0, 10, true, &layout));
    CHECK(!xenon_format_layout(XENON_FORMAT_8, 9000, 10, true, &layout));

    std::uint8_t bytes[6]{1, 2, 3, 4, 5, 6};
    xenon_endian_swap(bytes, 6, XENON_ENDIAN_8IN32);
    CHECK(std::memcmp(bytes, "\4\3\2\1\5\6", 6) == 0);
    xenon_endian_swap(bytes, 4, XENON_ENDIAN_8IN16);
    CHECK(std::memcmp(bytes, "\3\4\1\2", 4) == 0);
    xenon_endian_swap(bytes, 4, XENON_ENDIAN_16IN32);
    CHECK(std::memcmp(bytes, "\1\2\3\4", 4) == 0);
}

void small_floats() {
    CHECK(xenon_float_7e3_decode(0) == 0.0f);
    CHECK(xenon_float_7e3_decode(1) == 1.0f / 512.0f);
    CHECK(xenon_float_7e3_decode(0x180) == 1.0f);
    CHECK(xenon_float_7e3_decode(0x3FF) == 31.875f);
    bool round_trip = true;
    for (std::uint32_t bits = 0; bits < 1024; ++bits) {
        round_trip = round_trip && xenon_float_7e3_encode(xenon_float_7e3_decode(bits)) == bits;
    }
    CHECK(round_trip);
    CHECK(xenon_float_7e3_encode(1.0f + 1.0f / 256.0f) == 0x180); // a tie goes to even
    CHECK(xenon_float_7e3_encode(1.0f + 3.0f / 256.0f) == 0x182);
    CHECK(xenon_float_7e3_encode(-1.0f) == 0 && xenon_float_7e3_encode(1e9f) == 0x3FF);
    CHECK(xenon_float_7e3_encode(std::numeric_limits<float>::quiet_NaN()) == 0);
    CHECK(xenon_float_20e4_decode(0xF00000) == 1.0f && xenon_float_20e4_decode(0) == 0.0f);
    CHECK(xenon_float_20e4_decode(0xE00000) == 0.5f && xenon_float_20e4_decode(1) == std::ldexp(1.0f, -34));

    CHECK(xenon::gamma_to_linear(0) == 0.0f && xenon::gamma_to_linear(255) == 1.0f);
    bool gamma = true;
    for (std::uint32_t g = 0; g < 256; ++g) {
        gamma = gamma && std::lround(xenon::linear_to_gamma(xenon::gamma_to_linear(g)) * 255.0f) == long(g);
    }
    CHECK(gamma);
}

void block_compression() {
    std::uint8_t rgba[64];
    const std::uint8_t dxt1[8]{0x00, 0xF8, 0x1F, 0x00, 0xE4, 0, 0, 0}; // red, blue; indices 0 1 2 3
    CHECK(xenon_bc_decode(XENON_FORMAT_DXT1, dxt1, 8, rgba));
    const std::uint8_t wanted[16]{255, 0, 0, 255, 0, 0, 255, 255, 170, 0, 85, 255, 85, 0, 170, 255};
    CHECK(std::memcmp(rgba, wanted, 16) == 0);
    const std::uint8_t cutout[8]{0x1F, 0x00, 0x00, 0xF8, 0xE4, 0, 0, 0}; // end points the other way round
    CHECK(xenon_bc_decode(XENON_FORMAT_DXT1, cutout, 8, rgba));
    CHECK(rgba[8] == 127 && rgba[10] == 127 && rgba[11] == 255 && rgba[12] == 0 && rgba[15] == 0);

    std::uint8_t dxt5[16]{210, 0, 0x88, 0xC6, 0xFA}; // alpha indices 0 1 2 3 4 5 6 7
    std::memcpy(dxt5 + 8, cutout, 8);
    CHECK(xenon_bc_decode(XENON_FORMAT_DXT4_5, dxt5, 16, rgba));
    CHECK(rgba[3] == 210 && rgba[7] == 0 && rgba[11] == 180 && rgba[31] == 30);
    CHECK(rgba[12] == 170 && rgba[14] == 85); // DXT5 has no cut-out mode

    std::uint8_t dxt3[16]{0xF0, 0x08};
    CHECK(xenon_bc_decode(XENON_FORMAT_DXT2_3, dxt3, 16, rgba) && rgba[3] == 0 && rgba[7] == 255 && rgba[11] == 136);
    const std::uint8_t dxn[16]{10, 10, 0, 0, 0, 0, 0, 0, 200, 200, 0, 0, 0, 0, 0, 0};
    CHECK(xenon_bc_decode(XENON_FORMAT_DXN, dxn, 16, rgba) && rgba[0] == 10 && rgba[1] == 200 && rgba[2] == 0);
    CHECK(!xenon_bc_decode(XENON_FORMAT_DXN, dxn, 15, rgba));
    CHECK(!xenon_bc_decode(XENON_FORMAT_8_8_8_8, dxn, 16, rgba));
}

void edram() {
    CHECK(xenon_edram_pitch_tiles(1280, 0) == 16 && xenon_edram_pitch_tiles(1280, 2) == 32);
    std::vector<std::uint32_t> memory(XENON_EDRAM_SIZE / 4);
    xenon_edram_resolve_params p{};
    p.base_tile = 2047; // wraps
    p.pitch_tiles = 2;
    p.log2_samples = 2;
    p.format = XENON_EDRAM_2_10_10_10_FLOAT;
    p.width = 50;
    p.height = 10;
    const std::uint32_t values[4]{0x180, 0x180, 0x3FF, 0x000};
    bool inside = true;
    for (std::uint32_t y = 0; y < p.height; ++y) {
        for (std::uint32_t x = 0; x < p.width; ++x) {
            for (std::uint32_t s = 0; s < 4; ++s) {
                const std::uint32_t at = xenon_edram_sample_index(&p, x, y, s);
                inside = inside && at < memory.size() && memory[at] == 0;
                if (inside) {
                    memory[at] = values[s] | 3u << 30;
                }
            }
        }
    }
    CHECK(inside); // and no two samples share a word
    std::vector<float> rgba(std::size_t{p.width} * p.height * 4);
    CHECK(xenon_edram_resolve(&p, memory.data(), rgba.data(), rgba.size()));
    CHECK(rgba[0] == (1.0f + 1.0f + 31.875f) / 4.0f && rgba[1] == 0.0f && rgba[3] == 1.0f);
    CHECK(rgba[rgba.size() - 4] == rgba[0]);
    p.sample_mask = 0b0011;
    p.exponent_bias = -1;
    CHECK(xenon_edram_resolve(&p, memory.data(), rgba.data(), rgba.size()) && rgba[0] == 0.5f && rgba[3] == 1.0f);
    CHECK(!xenon_edram_resolve(&p, memory.data(), rgba.data(), rgba.size() - 1));

    // Averaged as light: half white and half black is not half of the gamma value.
    p = {0, 1, 1, XENON_EDRAM_8_8_8_8_GAMMA, 0, 1, 1, 0, 1};
    memory[xenon_edram_sample_index(&p, 0, 0, 0)] = 0xFFFFFFFF;
    memory[xenon_edram_sample_index(&p, 0, 0, 1)] = 0xFF000000;
    CHECK(xenon_edram_resolve(&p, memory.data(), rgba.data(), 4));
    CHECK(std::lround(rgba[0] * 255.0f) == 191);
}

void guest_memory() {
    xenon_memory *memory = xenon_memory_create();
    CHECK(memory != nullptr);
    if (memory == nullptr) {
        return;
    }
    const auto page = static_cast<std::uint32_t>(xenon_memory_page_size(memory));
    CHECK(page >= 16384 && page % 16384 == 0);
    CHECK(reinterpret_cast<std::uintptr_t>(xenon_memory_base(memory)) % page == 0);

    std::uint32_t value = 0;
    CHECK(!xenon_memory_read_u32(memory, 0x82000000, &value));
    CHECK(xenon_memory_commit(memory, 0x82000000, 1));
    CHECK(xenon_memory_read_u32(memory, 0x82000000, &value) && value == 0);
    CHECK(xenon_memory_write_u32(memory, 0x82000000, 0x12345678));
    CHECK(xenon_memory_base(memory)[0x82000000] == 0x12);
    std::uint16_t half = 0;
    CHECK(xenon_memory_read_u16(memory, 0x82000002, &half) && half == 0x5678);
    std::uint64_t wide = 0;
    CHECK(xenon_memory_read_u64(memory, 0x82000000, &wide) && wide == 0x1234567800000000);
    CHECK(!xenon_memory_read_u32(memory, 0x82000000 + page - 2, &value)); // half in the next page

    // The last page, and what would wrap around.
    CHECK(xenon_memory_commit(memory, 0xFFFFFFFF, 1));
    CHECK(xenon_memory_write_u32(memory, 0xFFFFFFFC, 7));
    CHECK(!xenon_memory_write_u32(memory, 0xFFFFFFFD, 7));
    CHECK(!xenon_memory_commit(memory, 0xFFFFFFFF, 2));
    CHECK(!xenon_memory_commit(memory, 0, 0));

    CHECK(xenon_memory_decommit(memory, 0x82000000, page - 1)); // no whole page
    CHECK(xenon_memory_is_committed(memory, 0x82000000, page));
    CHECK(xenon_memory_decommit(memory, 0x82000000, page));
    CHECK(!xenon_memory_is_committed(memory, 0x82000000, 1));
    CHECK(xenon_memory_commit(memory, 0x82000000, page));
    CHECK(xenon_memory_read_u32(memory, 0x82000000, &value) && value == 0);
    xenon_memory_destroy(memory);

    unsigned char bytes[8];
    xenon::store_be(bytes, 1.0f);
    CHECK(bytes[0] == 0x3F && bytes[1] == 0x80 && xenon::load_be<float>(bytes) == 1.0f);
    xenon::store_be(bytes, std::int16_t{-2});
    CHECK(bytes[0] == 0xFF && bytes[1] == 0xFE && xenon::load_be<std::int16_t>(bytes) == -2);
}

void put_text(std::vector<std::uint8_t> &out, std::size_t at, std::u16string_view text) {
    for (const char16_t c : text) {
        xenon::store_be(&out[at], static_cast<std::uint16_t>(c));
        at += 2;
    }
}

std::vector<std::uint8_t> package() {
    std::vector<std::uint8_t> file(0xB000 + 2 * 0x1000);
    std::memcpy(file.data(), "LIVE", 4);
    put32(file, 0x340, 0xAD0E);
    put32(file, 0x344, 0xD0000);
    put32(file, 0x348, 2);
    put32(file, 0x360, 0x58455042);
    file[0x366] = 1;
    file[0x367] = 2;
    file[0x379] = 0x24;
    put32(file, 0x379 + 0x1C, 2);
    put_text(file, 0x411, u"Caf\u00E9 \U0001F3AE");
    put_text(file, 0x1611, u"Example");
    put_text(file, 0x1691, u"Example Racer");
    return file;
}

void packages() {
    auto file = package();
    xenon_package_info info{};
    const auto inspect = [&] { return xenon_package_inspect(file.data(), file.size(), file.size(), &info); };
    CHECK(inspect() == XENON_PACKAGE_OK);
    CHECK(info.signature == XENON_SIGNATURE_LIVE && info.title_id == 0x58455042 && info.content_type == 0xD0000);
    CHECK(info.disc_number == 1 && info.disc_count == 2 && !info.is_svod && info.allocated_blocks == 2);
    CHECK(std::string(info.display_name) == "Caf\xC3\xA9 \xF0\x9F\x8E\xAE");
    CHECK(std::string(info.publisher) == "Example" && std::string(info.title_name) == "Example Racer");
    CHECK(info.thumbnail_size == 0);

    // A name that is only in the second language.
    std::fill_n(file.begin() + 0x411, 0x100, std::uint8_t{0});
    put_text(file, 0x511, u"\u30EC\u30FC\u30B9");
    CHECK(inspect() == XENON_PACKAGE_OK && std::string(info.display_name) == "\xE3\x83\xAC\xE3\x83\xBC\xE3\x82\xB9");

    // Text that fills its field has no terminating zero, and half a surrogate pair is not valid.
    put_text(file, 0x411, std::u16string(128, u'\u30EC'));
    CHECK(inspect() == XENON_PACKAGE_OK && std::strlen(info.display_name) == 384);
    put_text(file, 0x411, std::u16string(1, char16_t{0xD83C}) + u"A");
    CHECK(inspect() == XENON_PACKAGE_OK && std::string(info.display_name).starts_with("\xEF\xBF\xBD" "A"));

    put32(file, 0x1712, 100);
    CHECK(inspect() == XENON_PACKAGE_OK && info.thumbnail_size == 0); // no PNG there
    std::memcpy(&file[0x171A], "\x89PNG", 4);
    CHECK(inspect() == XENON_PACKAGE_OK && info.thumbnail_size == 100 && info.thumbnail_offset == 0x171A);
    put32(file, 0x1712, 0xFFFFFFFF);
    CHECK(inspect() == XENON_PACKAGE_OK && info.thumbnail_size == 0);

    CHECK(xenon_package_inspect(file.data(), file.size(), file.size() - 1, &info) == XENON_PACKAGE_INCOMPLETE);
    CHECK(info.title_id == 0x58455042); // still says what it is
    CHECK(xenon_package_inspect(file.data(), 0x971A - 1, file.size(), &info) == XENON_PACKAGE_TRUNCATED_HEADER);
    CHECK(xenon_package_inspect(file.data(), 3, 3, &info) == XENON_PACKAGE_NOT_A_PACKAGE);
    CHECK(xenon_package_inspect(nullptr, 0, 0, &info) == XENON_PACKAGE_NOT_A_PACKAGE);
    put32(file, 0x3A9, 1);
    CHECK(inspect() == XENON_PACKAGE_OK && info.is_svod);
    put32(file, 0x3A9, 9);
    CHECK(inspect() == XENON_PACKAGE_BAD_HEADER);
    file[0] = 'X';
    CHECK(inspect() == XENON_PACKAGE_NOT_A_PACKAGE);
    CHECK(xenon_package_inspect_file("no such file", &info) == XENON_PACKAGE_UNREADABLE);
    CHECK(xenon_package_inspect_file(nullptr, &info) == XENON_PACKAGE_UNREADABLE);

    std::vector<std::uint8_t> xex(0x80);
    std::memcpy(xex.data(), "XEX2", 4);
    put32(xex, 0x14, 2);
    put32(xex, 0x18, 0x00010001);
    put32(xex, 0x20, 0x00040006);
    put32(xex, 0x24, 0x40);
    put32(xex, 0x4C, 0x58455042);
    xex[0x52] = 1;
    xex[0x53] = 3;
    xenon_xex_info title{};
    CHECK(xenon_xex_inspect(xex.data(), xex.size(), &title) && title.title_id == 0x58455042 && title.disc_count == 3);
    put32(xex, 0x24, 0xFFFFFFF0);
    CHECK(!xenon_xex_inspect(xex.data(), xex.size(), &title));
    put32(xex, 0x14, 0xFFFFFFFF); // more entries than the file has
    put32(xex, 0x20, 0);
    CHECK(!xenon_xex_inspect(xex.data(), xex.size(), &title));
}

void input() {
    xenon_xam *xam = xenon_xam_create();
    xenon_input_state state{};
    CHECK(xenon_xam_input_get_state(xam, 0, &state) == XENON_ERROR_DEVICE_NOT_CONNECTED);
    CHECK(xenon_xam_input_get_state(xam, 4, &state) == XENON_ERROR_INVALID_PARAMETER);
    const xenon_gamepad pad{XENON_GAMEPAD_A | XENON_GAMEPAD_DPAD_UP, 255, 1, -32768, 32767, 1, -2};
    CHECK(xenon_xam_set_gamepad(xam, 0, &pad) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_input_get_state(xam, 0, &state) == XENON_ERROR_SUCCESS);
    const std::uint32_t packet = state.packet_number;
    xenon_xam_set_gamepad(xam, 0, &pad);
    xenon_xam_input_get_state(xam, 0, &state);
    CHECK(state.packet_number == packet);

    std::uint8_t guest[16]{};
    CHECK(xenon_xam_guest_input_get_state(xam, 0, guest) == XENON_ERROR_SUCCESS);
    const std::uint8_t wanted[12]{0x10, 0x01, 255, 1, 0x80, 0x00, 0x7F, 0xFF, 0x00, 0x01, 0xFF, 0xFE};
    CHECK(std::memcmp(guest + 4, wanted, 12) == 0);
    CHECK(xenon_xam_guest_input_get_state(xam, 0, nullptr) == XENON_ERROR_SUCCESS);

    const std::uint8_t rumble[4]{0xFF, 0xFF, 0x00, 0x01};
    CHECK(xenon_xam_guest_input_set_state(xam, 0, rumble) == XENON_ERROR_SUCCESS);
    xenon_vibration vibration{};
    xenon_xam_get_vibration(xam, 0, &vibration);
    CHECK(vibration.left_motor == 0xFFFF && vibration.right_motor == 1);
    xenon_xam_set_gamepad(xam, 0, nullptr);
    xenon_xam_get_vibration(xam, 0, &vibration);
    CHECK(vibration.left_motor == 0);
    CHECK(xenon_xam_guest_input_set_state(xam, 0, rumble) == XENON_ERROR_DEVICE_NOT_CONNECTED);
    xenon_xam_destroy(xam);

    CHECK(xenon_rumble_curve(0) == 0.0f && xenon_rumble_curve(500) == 0.0f);
    CHECK(xenon_rumble_curve(2000) > 0.12f && std::abs(xenon_rumble_curve(65535) - 1.0f) < 1e-6f);
    xenon_rumble motors{};
    motors = xenon_rumble_step(motors, {65535, 65535}, 1.0f, 0.010f);
    CHECK(motors.high > motors.low && motors.low > 0.0f && motors.high < 1.0f);
    for (int i = 0; i < 100; ++i) {
        motors = xenon_rumble_step(motors, {65535, 65535}, 0.5f, 0.010f);
    }
    CHECK(std::abs(motors.low - 0.5f) < 1e-3f);
    for (int i = 0; i < 100; ++i) {
        motors = xenon_rumble_step(motors, {0, 0}, 0.5f, 0.010f);
    }
    CHECK(motors.low == 0.0f && motors.high == 0.0f);
}

void achievements() {
    xenon_xam *xam = xenon_xam_create();
    xenon_achievement toast{};
    CHECK(!xenon_xam_next_toast(xam, &toast));
    CHECK(xenon_xam_register_achievement(xam, 7, 25, "First Lap", "Finish a lap.") == XENON_ERROR_SUCCESS);
    const std::uint32_t earlier = 9;
    xenon_xam_restore_achievements(xam, &earlier, 1);
    // User 0: 7, 300, 7 again, and 9, which is unlocked already.
    const std::uint8_t guest[32]{0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 1, 44,
                                 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0, 0, 0, 0, 9};
    CHECK(xenon_xam_guest_write_achievements(xam, guest, 4) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_next_toast(xam, &toast) && toast.id == 7 && toast.gamerscore == 25);
    CHECK(std::string(toast.name) == "First Lap");
    CHECK(xenon_xam_next_toast(xam, &toast) && toast.id == 300 && std::string(toast.name) == "Achievement 300");
    CHECK(!xenon_xam_next_toast(xam, &toast));
    CHECK(xenon_xam_is_achievement_unlocked(xam, 300) && !xenon_xam_is_achievement_unlocked(xam, 8));
    const std::uint8_t bad_user[16]{0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 4, 0, 0, 0, 10};
    CHECK(xenon_xam_guest_write_achievements(xam, bad_user, 2) == XENON_ERROR_INVALID_PARAMETER);
    CHECK(!xenon_xam_is_achievement_unlocked(xam, 8));

    std::string name(95, 'a');
    name += "\xC3\xA9"; // would be cut in half
    xenon_xam_register_achievement(xam, 11, 0, name.c_str(), nullptr);
    const std::uint32_t eleven = 11;
    xenon_xam_write_achievements(xam, 0, &eleven, 1);
    CHECK(xenon_xam_next_toast(xam, &toast) && std::strlen(toast.name) == 95);
    xenon_xam_reset_title(xam);
    CHECK(!xenon_xam_is_achievement_unlocked(xam, 7));
    xenon_xam_destroy(xam);
}

void joining() {
    xenon_xam *xam = xenon_xam_create();
    xenon_join taken{};
    CHECK(!xenon_xam_take_join(xam, &taken));
    xenon_join join{7, "7K3Q-M0X1", "relay:1", ""};
    CHECK(xenon_xam_set_join(xam, &join) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_take_join(xam, &taken) && taken.network_version == 7 && std::string(taken.join_token) == "relay:1");
    CHECK(!xenon_xam_take_join(xam, &taken)); // once
    xenon_xam_set_join(xam, &join);
    xenon_xam_reset_title(xam);
    CHECK(!xenon_xam_take_join(xam, &taken));
    join.xsession_info[0] = 'x';
    CHECK(xenon_xam_set_join(xam, &join) == XENON_ERROR_INVALID_PARAMETER); // two ways to join
    join = {7, "7K3Q-M0X1", "", ""};
    CHECK(xenon_xam_set_join(xam, &join) == XENON_ERROR_INVALID_PARAMETER); // and none
    std::memset(join.join_token, 'x', sizeof(join.join_token));
    CHECK(xenon_xam_set_join(xam, &join) == XENON_ERROR_INVALID_PARAMETER); // has no end
    xenon_xam_destroy(xam);
}

void content() {
    namespace fs = std::filesystem;
    const fs::path root = fs::temp_directory_path() / "xenon-ios-core-tests";
    fs::remove_all(root);
    fs::create_directories(root / "disc" / "Maps");
    std::ofstream(root / "disc" / "Maps" / "Harbor.bin") << "x";
    std::ofstream(root / "secret") << "x";

    xenon_xam *xam = xenon_xam_create();
    char path[1024];
    const auto resolve = [&](const char *guest) { return xenon_xam_resolve_path(xam, guest, path, sizeof(path)); };
    CHECK(xenon_xam_mount(xam, "game", (root / "disc").string().c_str()) == XENON_ERROR_SUCCESS);
    CHECK(resolve("GAME:\\maps\\HARBOR.BIN") == XENON_ERROR_SUCCESS && fs::is_regular_file(path));
    CHECK(fs::path(path).filename() == "Harbor.bin" || fs::path(path).filename() == "HARBOR.BIN");
    CHECK(resolve("game:\\maps\\new\\file") == XENON_ERROR_SUCCESS && !fs::exists(path));
    CHECK(resolve("game:\\") == XENON_ERROR_SUCCESS && fs::equivalent(path, root / "disc"));
    CHECK(resolve("game:\\..\\secret") == XENON_ERROR_BAD_PATHNAME);
    CHECK(resolve("game:\\maps/../../secret") == XENON_ERROR_BAD_PATHNAME);
    CHECK(resolve("game:\\C:\\secret") == XENON_ERROR_BAD_PATHNAME);
    CHECK(resolve("maps\\harbor.bin") == XENON_ERROR_BAD_PATHNAME);
    CHECK(resolve("save:\\x") == XENON_ERROR_PATH_NOT_FOUND);
    CHECK(xenon_xam_resolve_path(xam, "game:\\maps", path, 4) == XENON_ERROR_INSUFFICIENT_BUFFER);

    const xenon_content save{0x58455042, 1, "slot1"};
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_OPEN_ALWAYS) == XENON_ERROR_INVALID_PARAMETER);
    CHECK(xenon_xam_set_content_root(xam, (root / "Documents").string().c_str()) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_OPEN_EXISTING) == XENON_ERROR_FILE_NOT_FOUND);
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_CREATE_NEW) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_CREATE_NEW) == XENON_ERROR_ALREADY_EXISTS);
    CHECK(resolve("save:\\data.bin") == XENON_ERROR_SUCCESS);
    CHECK(fs::path(path).parent_path() == root / "Documents" / "Content" / "58455042" / "00000001" / "slot1");
    std::ofstream(path) << "x";
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_OPEN_ALWAYS) == XENON_ERROR_SUCCESS);
    CHECK(fs::exists(path));
    CHECK(xenon_xam_content_create(xam, "save", &save, XENON_CONTENT_CREATE_ALWAYS) == XENON_ERROR_SUCCESS);
    CHECK(!fs::exists(path));
    CHECK(xenon_xam_unmount(xam, "SAVE") == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_content_delete(xam, &save) == XENON_ERROR_SUCCESS);
    CHECK(xenon_xam_content_delete(xam, &save) == XENON_ERROR_FILE_NOT_FOUND);
    const xenon_content outside{0x58455042, 1, "..\\..\\.."};
    CHECK(xenon_xam_content_delete(xam, &outside) == XENON_ERROR_INVALID_PARAMETER);
    xenon_xam_destroy(xam);
    fs::remove_all(root);
}

void pacing() {
    xenon::FramePacer pacer(60);
    const std::uint64_t start = 1'000'000'000;
    std::uint64_t due = pacer.next_deadline(start, 1);
    CHECK(due == start); // the first frame does not wait
    for (int i = 0; i < 60; ++i) {
        due = pacer.next_deadline(due + 1000, 1); // wakes up a little late each time
    }
    CHECK(due == start + 1'000'000'000); // without drifting
    CHECK(pacer.next_deadline(due, 2) == due + 33'333'333);

    pacer.set_rate(120);
    const std::uint64_t late = due + 500'000'000;
    CHECK(pacer.next_deadline(late, 1) == late); // a stall is not made up for
    CHECK(pacer.next_deadline(late + 1, 1) == late + 8'333'333);
    CHECK(pacer.next_deadline(late + 2, 0) == late + 2);
    pacer.set_rate(0);
    CHECK(pacer.rate() == 10);

    xenon_pacer *real = xenon_pacer_create(100);
    const auto before = std::chrono::steady_clock::now();
    for (int i = 0; i < 11; ++i) {
        xenon_pacer_swap_wait(real, 1);
    }
    const auto took = std::chrono::steady_clock::now() - before;
    CHECK(took >= std::chrono::milliseconds(99));
    xenon_pacer_destroy(real);
}

void ports() {
    xenon_port port{};
    port.abi = XENON_PORT_ABI;
    port.title_id = 0x58455042;
    port.name = "Example Racer";
    CHECK(!xenon_port_register(&port)); // nothing to run
    port.run = [](const xenon_port_launch *, void *) { return 0; };
    port.request_stop = [](void *) {};
    CHECK(xenon_port_register(&port) && !xenon_port_register(&port));
    xenon_port found{};
    CHECK(xenon_port_find(0x58455042, &found) && found.run == port.run && xenon_port_count() == 1);
    CHECK(!xenon_port_find(1, &found));

    const xenon_leaderboard lap{"lap.harbor", "Harbor: best lap"};
    const xenon_leaderboard upper{"Lap", "Lap"};
    const xenon_leaderboard empty{"", "Lap"};
    CHECK(xenon_leaderboard_register(0x58455042, &lap) && !xenon_leaderboard_register(0x58455042, &lap));
    CHECK(!xenon_leaderboard_register(0x58455042, &upper) && !xenon_leaderboard_register(0x58455042, &empty));
    xenon_leaderboard board{};
    CHECK(xenon_leaderboard_at(0x58455042, 0, &board) && std::string(board.board_id) == "lap.harbor");
    CHECK(!xenon_leaderboard_at(0x58455042, 1, &board) && !xenon_leaderboard_at(1, 0, &board));
}

} // namespace

int main(int argc, char **argv) {
    if (argc == 2) { // core_tests <package or executable>: what the reader says about a real file
        xenon_package_info info{};
        const xenon_package_result result = xenon_package_inspect_file(argv[1], &info);
        xenon_xex_info xex{};
        if (xenon_xex_inspect_file(argv[1], &xex)) {
            std::printf("XEX2 title %08X, disc %d of %d\n", xex.title_id, xex.disc_number, xex.disc_count);
        } else {
            std::printf("%s\ntitle %08X, %s, \"%s\", \"%s\", thumbnail %u\n", xenon_package_result_text(result),
                        info.title_id, xenon_content_type_name(info.content_type), info.display_name, info.title_name,
                        info.thumbnail_size);
        }
        return 0;
    }
    const std::pair<const char *, std::function<void()>> tests[] = {
        {"tiling", tiling},         {"untiling", untiling},
        {"formats", formats},       {"small floats", small_floats},
        {"block compression", block_compression},
        {"eDRAM", edram},           {"guest memory", guest_memory},
        {"packages", packages},     {"input", input},
        {"achievements", achievements}, {"joining", joining},
        {"content", content},       {"pacing", pacing},
        {"ports", ports},
    };
    for (const auto &[name, test] : tests) {
        const int before = failures;
        test();
        std::printf("%-18s %s\n", name, failures == before ? "ok" : "FAILED");
    }
    std::printf("%d checks, %d failures\n", checks, failures);
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
