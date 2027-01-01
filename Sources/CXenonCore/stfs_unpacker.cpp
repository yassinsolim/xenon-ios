#include "stfs_unpacker.hpp"

#include "host_path.hpp"
#include "memory_arena.hpp"
#include "stfs_inspector.hpp"

#include <algorithm>
#include <array>
#include <exception>
#include <fstream>
#include <limits>
#include <set>
#include <span>
#include <string_view>
#include <system_error>
#include <utility>

namespace xenon {
namespace {

namespace fs = std::filesystem;

constexpr std::uint32_t block_size = 0x1000;
constexpr std::uint32_t group_size = 170;                     // data blocks of one hash table
constexpr std::uint32_t span_size = group_size * group_size; // and of one table of hash tables
constexpr std::size_t hash_entry_size = 0x18;
constexpr std::size_t hash_entry_info = 0x14;
constexpr std::uint32_t next_block_mask = 0xFFFFFF;
constexpr std::uint32_t second_copy_bit = 0x40000000;

// In the header, where numbers of the file table are little-endian.
constexpr std::size_t at_volume_flags = 0x37B;
constexpr std::size_t at_file_table_count = 0x37C;
constexpr std::size_t at_file_table_start = 0x37E;
constexpr std::uint8_t read_only_flag = 1;
constexpr std::uint8_t second_root_flag = 2;

constexpr std::size_t file_entry_size = 0x40;
constexpr std::size_t file_entry_name_size = 0x28;
constexpr std::uint8_t name_length_mask = 0x3F;
constexpr std::uint8_t directory_flag = 0x80;
constexpr std::uint16_t no_parent = 0xFFFF;
constexpr std::uint32_t max_file_table_blocks = 1024; // 65,536 entries: a parent's number has 16 bits
constexpr int max_depth = 32;

std::uint32_t le24(const std::uint8_t *bytes) {
    return bytes[0] | static_cast<std::uint32_t>(bytes[1]) << 8 | static_cast<std::uint32_t>(bytes[2]) << 16;
}

xenon_package_result read_at(std::istream &file, std::uint64_t file_size, std::uint64_t offset,
                             std::span<std::uint8_t> out) {
    if (offset > file_size || out.size() > file_size - offset) {
        return XENON_PACKAGE_INCOMPLETE;
    }
    file.clear();
    file.seekg(static_cast<std::streamoff>(offset));
    file.read(reinterpret_cast<char *>(out.data()), static_cast<std::streamsize>(out.size()));
    return file ? XENON_PACKAGE_OK : XENON_PACKAGE_UNREADABLE;
}

// Hash tables lie between the data blocks: one before each 170 blocks, one more for each 170 of those after the first
// of them, and one for the whole package after the first 170 * 170 blocks. A package that can be written to has two
// copies of each table.
std::uint64_t block_offset(const UnpackPlan &plan, std::uint32_t block) {
    std::uint64_t tables = block / group_size + 1;
    if (block >= group_size) {
        tables += block / span_size + 1;
    }
    if (block >= span_size) {
        tables += 1;
    }
    return plan.data_start + (block + tables * plan.tables_per_group) * block_size;
}

// Follows the chains of blocks through the hash tables.
class BlockChains {
public:
    BlockChains(std::istream &file, std::uint64_t file_size, std::uint32_t block_count, bool second_root,
                const UnpackPlan &plan)
        : file_(file), file_size_(file_size), block_count_(block_count), second_root_(second_root), plan_(plan),
          used_(block_count) {}

    // `count` blocks from `start` on. Ends after `count` steps whatever the package says, and no block is taken twice
    // in the life of this object, so all chains together are no longer than the package.
    xenon_package_result follow(std::uint32_t start, std::uint32_t count, std::vector<BlockRun> &out) {
        if (count > block_count_) {
            return XENON_PACKAGE_BAD_BLOCK;
        }
        std::uint32_t block = start;
        for (std::uint32_t step = 0; step < count; ++step) {
            if (block >= block_count_) { // also the mark at the end of a chain
                return XENON_PACKAGE_BAD_BLOCK;
            }
            if (used_[block]) {
                return XENON_PACKAGE_BLOCK_REUSED;
            }
            used_[block] = true;
            if (block_offset(plan_, block) + block_size > file_size_) {
                return XENON_PACKAGE_INCOMPLETE;
            }
            if (!out.empty() && out.back().first + out.back().count == block) {
                ++out.back().count;
            } else {
                out.push_back({block, 1});
            }
            if (step + 1 < count) {
                if (const auto result = next(block, block); result != XENON_PACKAGE_OK) {
                    return result;
                }
            }
        }
        return XENON_PACKAGE_OK;
    }

private:
    xenon_package_result next(std::uint32_t block, std::uint32_t &out) {
        const std::uint32_t group = block / group_size;
        if (group != group_) {
            group_ = none;
            if (const auto result = load_table(group); result != XENON_PACKAGE_OK) {
                return result;
            }
            group_ = group;
        }
        out = load_be<std::uint32_t>(&table_[block % group_size * hash_entry_size + hash_entry_info]) & next_block_mask;
        return XENON_PACKAGE_OK;
    }

    // Each table says which copy of the ones below it counts, and the header says it of the topmost.
    xenon_package_result load_table(std::uint32_t group) {
        const std::uint32_t span = group / group_size;
        const std::uint64_t tables = plan_.tables_per_group;
        const std::uint64_t root = span_size + (group_size + 1) * tables;
        bool second = tables == 2 && second_root_;
        const auto choose = [&](std::uint64_t table, std::uint32_t entry) {
            std::uint8_t info[4];
            const std::uint64_t offset = table_offset(table, second) + entry * hash_entry_size + hash_entry_info;
            const auto result = read_at(file_, file_size_, offset, info);
            second = (load_be<std::uint32_t>(info) & second_copy_bit) != 0;
            return result;
        };
        if (tables == 2 && block_count_ > span_size) {
            if (const auto result = choose(root, span); result != XENON_PACKAGE_OK) {
                return result;
            }
        }
        if (tables == 2 && block_count_ > group_size) {
            const std::uint64_t middle = span == 0 ? group_size + tables : span * root + tables;
            if (const auto result = choose(middle, group % group_size); result != XENON_PACKAGE_OK) {
                return result;
            }
        }
        // The tables of a group are right before its first block.
        const std::uint64_t first = (block_offset(plan_, group * group_size) - plan_.data_start) / block_size;
        return read_at(file_, file_size_, table_offset(first - tables, second), table_);
    }

    std::uint64_t table_offset(std::uint64_t table, bool second) const {
        return plan_.data_start + (table + (second ? 1 : 0)) * block_size;
    }

    static constexpr std::uint32_t none = std::numeric_limits<std::uint32_t>::max();

    std::istream &file_;
    std::uint64_t file_size_;
    std::uint32_t block_count_;
    bool second_root_;
    const UnpackPlan &plan_;
    std::vector<bool> used_;
    std::uint32_t group_ = none; // the one in table_
    std::array<std::uint8_t, block_size> table_{};
};

struct Entry {
    std::string name; // empty if the entry is not used
    bool is_directory = false;
    std::uint16_t parent = no_parent;
    std::uint32_t start = 0;
    std::uint32_t size = 0;
};

// Stricter than the paths of a running title: the console's file system has ASCII names only, and Windows drops dots
// and spaces at the end, which makes ".. " mean "..".
bool is_safe_name(std::string_view name) {
    return is_plain_name(name) && name.back() != '.' && name.back() != ' ' &&
           std::ranges::all_of(name, [](char c) { return static_cast<unsigned char>(c) < 0x7F; });
}

xenon_package_result read_entry(const std::uint8_t *bytes, Entry &out) {
    const std::uint8_t flags = bytes[file_entry_name_size];
    const std::size_t length = flags & name_length_mask;
    if (length == 0) {
        return XENON_PACKAGE_OK;
    }
    if (length > file_entry_name_size) {
        return XENON_PACKAGE_BAD_FILE_TABLE;
    }
    out.name.assign(reinterpret_cast<const char *>(bytes), length);
    out.is_directory = (flags & directory_flag) != 0;
    out.start = le24(bytes + 0x2F);
    out.parent = load_be<std::uint16_t>(bytes + 0x32);
    out.size = load_be<std::uint32_t>(bytes + 0x34);
    return is_safe_name(out.name) ? XENON_PACKAGE_OK : XENON_PACKAGE_UNSAFE_PATH;
}

xenon_package_result path_of(const std::vector<Entry> &entries, const Entry &entry, std::string &out) {
    out = entry.name;
    std::uint16_t parent = entry.parent;
    for (int depth = 0; parent != no_parent; ++depth) {
        // A directory that is inside itself never gets to the top.
        if (depth == max_depth || parent >= entries.size() || !entries[parent].is_directory) {
            return XENON_PACKAGE_BAD_FILE_TABLE;
        }
        out.insert(0, entries[parent].name + '/');
        parent = entries[parent].parent;
    }
    return XENON_PACKAGE_OK;
}

xenon_package_result write_files(std::istream &package, std::uint64_t file_size, const UnpackPlan &plan,
                                 const fs::path &directory) {
    for (const std::string &path : plan.directories) {
        fs::create_directories(directory / path_from_utf8(path));
    }
    std::vector<std::uint8_t> buffer(std::size_t{group_size} * block_size);
    for (const UnpackFile &file : plan.files) {
        std::ofstream out(directory / path_from_utf8(file.path), std::ios::binary);
        std::uint32_t left = file.size;
        for (auto [block, count] : file.blocks) {
            while (count > 0) {
                // No hash table lies between the blocks of a group.
                const std::uint32_t blocks = std::min(count, group_size - block % group_size);
                const std::span part(buffer.data(), std::min(left, blocks * block_size));
                if (const auto result = read_at(package, file_size, block_offset(plan, block), part);
                    result != XENON_PACKAGE_OK) {
                    return result;
                }
                out.write(reinterpret_cast<const char *>(part.data()), static_cast<std::streamsize>(part.size()));
                left -= static_cast<std::uint32_t>(part.size());
                block += blocks;
                count -= blocks;
            }
        }
        out.close();
        if (!out) {
            return XENON_PACKAGE_WRITE_FAILED;
        }
    }
    return XENON_PACKAGE_OK;
}

} // namespace

xenon_package_result plan_unpack(std::istream &package, std::uint64_t file_size, std::uint64_t max_bytes,
                                 UnpackPlan &out) {
    out = {};
    std::vector<std::uint8_t> head(
        static_cast<std::size_t>(std::min<std::uint64_t>(file_size, XENON_PACKAGE_HEADER_SIZE)));
    if (const auto result = read_at(package, file_size, 0, head); result != XENON_PACKAGE_OK) {
        return result;
    }
    xenon_package_info info{};
    if (const auto result = inspect_package(head, file_size, info); result != XENON_PACKAGE_OK) {
        return result;
    }
    if (info.is_svod) {
        return XENON_PACKAGE_UNSUPPORTED_VOLUME;
    }
    const std::uint32_t table_blocks =
        head[at_file_table_count] | static_cast<std::uint32_t>(head[at_file_table_count + 1]) << 8;
    if (info.allocated_blocks > next_block_mask) {
        return XENON_PACKAGE_BAD_HEADER;
    }
    if (table_blocks == 0 || table_blocks > max_file_table_blocks) {
        return XENON_PACKAGE_BAD_FILE_TABLE;
    }
    out.data_start = (std::uint64_t{info.header_size} + block_size - 1) / block_size * block_size;
    out.tables_per_group = (head[at_volume_flags] & read_only_flag) != 0 ? 1 : 2;
    BlockChains chains(package, file_size, info.allocated_blocks, (head[at_volume_flags] & second_root_flag) != 0, out);

    std::vector<BlockRun> table;
    if (const auto result = chains.follow(le24(&head[at_file_table_start]), table_blocks, table);
        result != XENON_PACKAGE_OK) {
        return result;
    }
    std::vector<Entry> entries;
    for (const auto &[first, count] : table) {
        for (std::uint32_t block = first; block < first + count; ++block) {
            std::uint8_t bytes[block_size];
            if (const auto result = read_at(package, file_size, block_offset(out, block), bytes);
                result != XENON_PACKAGE_OK) {
                return result;
            }
            for (std::size_t at = 0; at < block_size; at += file_entry_size) {
                if (const auto result = read_entry(bytes + at, entries.emplace_back()); result != XENON_PACKAGE_OK) {
                    return result;
                }
            }
        }
    }

    std::set<std::string> paths; // in lower case, as the console and a Mac compare them
    for (const Entry &entry : entries) {
        if (entry.name.empty()) {
            continue;
        }
        std::string path;
        if (const auto result = path_of(entries, entry, path); result != XENON_PACKAGE_OK) {
            return result;
        }
        if (!paths.insert(lower(path)).second) {
            return XENON_PACKAGE_BAD_FILE_TABLE;
        }
        if (entry.is_directory) {
            out.directories.push_back(std::move(path));
            continue;
        }
        if (entry.size > max_bytes - out.bytes) {
            return XENON_PACKAGE_TOO_LARGE;
        }
        out.bytes += entry.size;
        UnpackFile &file = out.files.emplace_back(UnpackFile{std::move(path), entry.size, {}});
        const auto blocks = static_cast<std::uint32_t>((std::uint64_t{entry.size} + block_size - 1) / block_size);
        if (const auto result = chains.follow(entry.start, blocks, file.blocks); result != XENON_PACKAGE_OK) {
            return result;
        }
    }
    return XENON_PACKAGE_OK;
}

xenon_package_result unpack_package(const fs::path &package, const fs::path &directory, std::uint64_t max_bytes,
                                    xenon_unpack_info &out) {
    std::error_code error;
    if (!fs::is_regular_file(package, error)) {
        return XENON_PACKAGE_UNREADABLE;
    }
    const std::uint64_t file_size = fs::file_size(package, error);
    std::ifstream file(package, std::ios::binary);
    if (error || !file) {
        return XENON_PACKAGE_UNREADABLE;
    }
    UnpackPlan plan;
    if (const auto result = plan_unpack(file, file_size, max_bytes, plan); result != XENON_PACKAGE_OK) {
        return result;
    }
    if (fs::exists(fs::symlink_status(directory, error))) {
        return XENON_PACKAGE_DESTINATION_EXISTS;
    }

    // A new directory has no links in it that could lead out, and takes its name only when it is complete.
    fs::path partial = directory;
    partial += ".partial";
    xenon_package_result result = XENON_PACKAGE_WRITE_FAILED;
    try {
        fs::remove_all(partial); // of an attempt that was interrupted
        fs::create_directories(partial);
        result = write_files(file, file_size, plan, partial);
        if (result == XENON_PACKAGE_OK) {
            fs::rename(partial, directory);
        }
    } catch (const fs::filesystem_error &) {
        result = XENON_PACKAGE_WRITE_FAILED;
    }
    if (result != XENON_PACKAGE_OK) {
        fs::remove_all(partial, error);
        return result;
    }
    out = {static_cast<std::uint32_t>(plan.files.size()), static_cast<std::uint32_t>(plan.directories.size()),
           plan.bytes};
    return XENON_PACKAGE_OK;
}

} // namespace xenon

extern "C" xenon_package_result xenon_package_unpack_file(const char *utf8_path, const char *utf8_directory,
                                                          uint64_t max_bytes, xenon_unpack_info *out) {
    *out = {};
    if (utf8_path == nullptr || utf8_directory == nullptr || *utf8_directory == 0) {
        return XENON_PACKAGE_UNREADABLE;
    }
    try {
        return xenon::unpack_package(xenon::path_from_utf8(utf8_path), xenon::path_from_utf8(utf8_directory), max_bytes,
                                     *out);
    } catch (const std::exception &) { // no memory, or a path the system cannot have
        return XENON_PACKAGE_UNREADABLE;
    }
}
