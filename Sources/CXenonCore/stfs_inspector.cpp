#include "stfs_inspector.hpp"

#include "host_path.hpp"
#include "memory_arena.hpp"

#include <algorithm>
#include <array>
#include <cstring>
#include <fstream>
#include <limits>
#include <system_error>
#include <vector>

namespace xenon {
namespace {

// Offsets in the header. Numbers are big-endian, texts UTF-16.
constexpr std::size_t at_header_size = 0x340;
constexpr std::size_t at_content_type = 0x344;
constexpr std::size_t at_metadata_version = 0x348;
constexpr std::size_t at_content_size = 0x34C;
constexpr std::size_t at_media_id = 0x354;
constexpr std::size_t at_version = 0x358;
constexpr std::size_t at_base_version = 0x35C;
constexpr std::size_t at_title_id = 0x360;
constexpr std::size_t at_disc_number = 0x366;
constexpr std::size_t at_disc_count = 0x367;
constexpr std::size_t at_volume = 0x379;
constexpr std::size_t at_volume_type = 0x3A9;
constexpr std::size_t at_display_name = 0x411;
constexpr std::size_t at_description = 0xD11;
constexpr std::size_t at_publisher = 0x1611;
constexpr std::size_t at_title_name = 0x1691;
constexpr std::size_t at_thumbnail_size = 0x1712;
constexpr std::size_t at_thumbnail = 0x171A;
constexpr std::size_t volume_allocated_blocks = 0x1C;

constexpr std::size_t language_count = 9; // English, Japanese, German, French, Spanish, Italian, Korean, Chinese, Portuguese
constexpr std::size_t language_size = 0x100;
constexpr std::size_t name_size = 0x80;
constexpr std::uint32_t thumbnail_capacity = 0x4000;
constexpr std::uint64_t block_size = 0x1000;
constexpr std::uint32_t volume_descriptor_size = 0x24;

constexpr std::size_t xex_header_limit = std::size_t{1} << 20;
constexpr std::uint32_t xex_execution_info = 0x00040006;

std::uint32_t be32(std::span<const std::uint8_t> bytes, std::size_t at) { return load_be<std::uint32_t>(&bytes[at]); }

template <std::size_t Size>
void set_text(char (&out)[Size], const std::string &text) {
    const std::size_t length = std::min(text.size(), Size - 1);
    std::memcpy(out, text.data(), length);
    out[length] = 0;
}

std::string localized(std::span<const std::uint8_t> head, std::size_t at) {
    for (std::size_t language = 0; language < language_count; ++language) {
        std::string text = utf8_from_utf16be(head.subspan(at + language * language_size, language_size));
        if (!text.empty()) {
            return text;
        }
    }
    return {};
}

void append_utf8(std::string &out, std::uint32_t c) {
    const auto put = [&out](std::uint32_t byte) { out.push_back(static_cast<char>(static_cast<unsigned char>(byte))); };
    if (c < 0x80) {
        put(c);
    } else if (c < 0x800) {
        put(0xC0 | c >> 6);
        put(0x80 | (c & 63));
    } else if (c < 0x10000) {
        put(0xE0 | c >> 12);
        put(0x80 | (c >> 6 & 63));
        put(0x80 | (c & 63));
    } else {
        put(0xF0 | c >> 18);
        put(0x80 | (c >> 12 & 63));
        put(0x80 | (c >> 6 & 63));
        put(0x80 | (c & 63));
    }
}

// The first `limit` bytes of a file, and its size.
std::optional<std::vector<std::uint8_t>> read_head(const char *utf8_path, std::size_t limit, std::uint64_t &file_size) {
    if (utf8_path == nullptr) {
        return std::nullopt;
    }
    const std::filesystem::path path = path_from_utf8(utf8_path);
    std::error_code error;
    if (!std::filesystem::is_regular_file(path, error)) {
        return std::nullopt;
    }
    file_size = std::filesystem::file_size(path, error);
    std::ifstream file(path, std::ios::binary);
    if (error || !file) {
        return std::nullopt;
    }
    std::vector<std::uint8_t> head(static_cast<std::size_t>(std::min<std::uint64_t>(file_size, limit)));
    file.read(reinterpret_cast<char *>(head.data()), static_cast<std::streamsize>(head.size()));
    if (static_cast<std::size_t>(file.gcount()) != head.size()) {
        return std::nullopt;
    }
    return head;
}

} // namespace

std::string utf8_from_utf16be(std::span<const std::uint8_t> bytes) {
    std::string out;
    for (std::size_t at = 0; at + 2 <= bytes.size(); at += 2) {
        std::uint32_t c = load_be<std::uint16_t>(&bytes[at]);
        if (c == 0) {
            break;
        }
        if (c >= 0xD800 && c < 0xE000) {
            const std::uint32_t next = at + 4 <= bytes.size() ? load_be<std::uint16_t>(&bytes[at + 2]) : 0;
            if (c < 0xDC00 && next >= 0xDC00 && next < 0xE000) {
                c = 0x10000 + ((c - 0xD800) << 10) + (next - 0xDC00);
                at += 2;
            } else {
                c = 0xFFFD;
            }
        }
        append_utf8(out, c);
    }
    return out;
}

xenon_package_result inspect_package(std::span<const std::uint8_t> head, std::uint64_t file_size,
                                     xenon_package_info &out) {
    out = {};
    if (head.size() < 4) {
        return XENON_PACKAGE_NOT_A_PACKAGE;
    }
    constexpr std::array<const char *, 3> magics{"CON ", "LIVE", "PIRS"};
    const auto magic = std::ranges::find_if(magics, [&](const char *m) { return std::memcmp(m, head.data(), 4) == 0; });
    if (magic == magics.end()) {
        return XENON_PACKAGE_NOT_A_PACKAGE;
    }
    if (head.size() < XENON_PACKAGE_HEADER_SIZE) {
        return XENON_PACKAGE_TRUNCATED_HEADER;
    }
    out.signature = static_cast<std::uint32_t>(magic - magics.begin());
    out.header_size = be32(head, at_header_size);
    out.content_type = be32(head, at_content_type);
    out.metadata_version = be32(head, at_metadata_version);
    out.content_size = load_be<std::uint64_t>(&head[at_content_size]);
    out.media_id = be32(head, at_media_id);
    out.version = be32(head, at_version);
    out.base_version = be32(head, at_base_version);
    out.title_id = be32(head, at_title_id);
    out.disc_number = head[at_disc_number];
    out.disc_count = head[at_disc_count];

    const std::uint32_t volume_type = be32(head, at_volume_type);
    if (out.header_size < XENON_PACKAGE_HEADER_SIZE || out.header_size > 0x100000 || volume_type > 1 ||
        head[at_volume] != volume_descriptor_size) {
        return XENON_PACKAGE_BAD_HEADER;
    }
    out.is_svod = volume_type == 1;

    set_text(out.display_name, localized(head, at_display_name));
    set_text(out.description, localized(head, at_description));
    set_text(out.publisher, utf8_from_utf16be(head.subspan(at_publisher, name_size)));
    set_text(out.title_name, utf8_from_utf16be(head.subspan(at_title_name, name_size)));

    const std::uint32_t thumbnail = be32(head, at_thumbnail_size);
    constexpr std::array<std::uint8_t, 4> png{0x89, 'P', 'N', 'G'};
    if (thumbnail >= png.size() && thumbnail <= thumbnail_capacity &&
        std::ranges::equal(png, head.subspan(at_thumbnail, png.size()))) {
        out.thumbnail_offset = at_thumbnail;
        out.thumbnail_size = thumbnail;
    }

    if (!out.is_svod) {
        out.allocated_blocks = be32(head, at_volume + volume_allocated_blocks);
        // The hash tables come on top, so this is the least a complete file has.
        const std::uint64_t data_start = (out.header_size + block_size - 1) / block_size * block_size;
        if (file_size < data_start + out.allocated_blocks * block_size) {
            return XENON_PACKAGE_INCOMPLETE;
        }
    }
    return XENON_PACKAGE_OK;
}

std::optional<xenon_xex_info> inspect_xex(std::span<const std::uint8_t> head) {
    constexpr std::size_t fixed_size = 0x18;
    if (head.size() < fixed_size || std::memcmp(head.data(), "XEX2", 4) != 0) {
        return std::nullopt;
    }
    const std::uint32_t count = be32(head, 0x14);
    for (std::size_t i = 0; i < count && fixed_size + (i + 1) * 8 <= head.size(); ++i) {
        const std::size_t entry = fixed_size + i * 8;
        if (be32(head, entry) != xex_execution_info) {
            continue;
        }
        const std::size_t at = be32(head, entry + 4);
        if (at > head.size() || head.size() - at < 0x18) {
            return std::nullopt;
        }
        return xenon_xex_info{be32(head, at + 0xC), be32(head, at), be32(head, at + 4), be32(head, at + 8),
                              head[at + 0x12], head[at + 0x13]};
    }
    return std::nullopt;
}

} // namespace xenon

using namespace xenon;

extern "C" {

xenon_package_result xenon_package_inspect(const void *data, size_t size, uint64_t file_size, xenon_package_info *out) {
    return inspect_package({static_cast<const std::uint8_t *>(data), size}, file_size, *out);
}

xenon_package_result xenon_package_inspect_file(const char *utf8_path, xenon_package_info *out) {
    std::uint64_t file_size = 0;
    const auto head = read_head(utf8_path, XENON_PACKAGE_HEADER_SIZE, file_size);
    if (!head) {
        *out = {};
        return XENON_PACKAGE_UNREADABLE;
    }
    return inspect_package(*head, file_size, *out);
}

const char *xenon_package_result_text(xenon_package_result result) {
    switch (result) {
    case XENON_PACKAGE_UNSUPPORTED_VOLUME:
        return "The files of this package are stored next to it. Only packages in one file can be unpacked.";
    case XENON_PACKAGE_BAD_BLOCK:
        return "The package is damaged: a file in it has missing parts.";
    case XENON_PACKAGE_BLOCK_REUSED:
        return "The package is damaged: parts of it belong to two files or follow each other in a circle.";
    case XENON_PACKAGE_BAD_FILE_TABLE:
        return "The package's list of files is damaged.";
    case XENON_PACKAGE_UNSAFE_PATH:
        return "The package has a file name that is not allowed.";
    case XENON_PACKAGE_TOO_LARGE:
        return "The files in the package need more space than there is for them.";
    case XENON_PACKAGE_DESTINATION_EXISTS:
        return "The package is unpacked already.";
    case XENON_PACKAGE_WRITE_FAILED:
        return "The files could not be written.";
    case XENON_PACKAGE_OK:
        return "The package is complete.";
    case XENON_PACKAGE_UNREADABLE:
        return "The file could not be read.";
    case XENON_PACKAGE_NOT_A_PACKAGE:
        return "This is not an Xbox 360 content package.";
    case XENON_PACKAGE_TRUNCATED_HEADER:
        return "The package ends inside its header.";
    case XENON_PACKAGE_BAD_HEADER:
        return "The package's header is damaged.";
    case XENON_PACKAGE_INCOMPLETE:
        return "The package is shorter than its header says: the copy or download is not complete.";
    }
    return "Unknown result.";
}

const char *xenon_content_type_name(uint32_t content_type) {
    switch (content_type) {
    case 0x1: return "Saved Game";
    case 0x2: return "Downloadable Content";
    case 0x3: return "Publisher Content";
    case 0x1000: return "Xbox 360 Title";
    case 0x4000: return "Installed Game";
    case 0x5000: return "Xbox Original Game";
    case 0x7000: return "Game on Demand";
    case 0x9000: return "Avatar Item";
    case 0x10000: return "Profile";
    case 0x20000: return "Gamer Picture";
    case 0x30000: return "Theme";
    case 0x40000: return "Cache File";
    case 0x50000: return "Storage Download";
    case 0x80000: return "Game Demo";
    case 0x90000: return "Video";
    case 0xA0000: return "Game Title";
    case 0xB0000: return "Title Update";
    case 0xC0000: return "Game Trailer";
    case 0xD0000: return "Arcade Title";
    case 0xE0000: return "XNA";
    case 0xF0000: return "License Store";
    case 0x2000000: return "Community Game";
    default: return "Content";
    }
}

bool xenon_xex_inspect(const void *data, size_t size, xenon_xex_info *out) {
    const auto info = inspect_xex({static_cast<const std::uint8_t *>(data), size});
    if (info) {
        *out = *info;
    }
    return info.has_value();
}

bool xenon_xex_inspect_file(const char *utf8_path, xenon_xex_info *out) {
    std::uint64_t file_size = 0;
    const auto head = read_head(utf8_path, xex_header_limit, file_size);
    return head && xenon_xex_inspect(head->data(), head->size(), out);
}

} // extern "C"
