// Unpacks an STFS content package: the files of downloadable content, a title update or an arcade title. Packages come
// from anywhere, so nothing in one is trusted: every offset is checked against the file, a block is used once at most,
// names cannot leave the destination, and nothing is written before the whole package was checked. The hashes and the
// signature are not checked.
#pragma once

#include "xenon_ios_xam.h"

#include <cstdint>
#include <filesystem>
#include <istream>
#include <string>
#include <vector>

namespace xenon {

// Blocks whose numbers follow each other.
struct BlockRun {
    std::uint32_t first;
    std::uint32_t count;
};

struct UnpackFile {
    std::string path; // below the destination, with '/'
    std::uint32_t size;
    std::vector<BlockRun> blocks;
};

struct UnpackPlan {
    std::vector<std::string> directories;
    std::vector<UnpackFile> files;
    std::uint64_t bytes = 0;
    // Where the blocks are.
    std::uint64_t data_start = 0;
    std::uint32_t tables_per_group = 1;
};

// Checks the whole package and says what is in it, without writing anything.
xenon_package_result plan_unpack(std::istream &package, std::uint64_t file_size, std::uint64_t max_bytes,
                                 UnpackPlan &out);
// Makes `directory`, which must not exist. After an error it still does not.
xenon_package_result unpack_package(const std::filesystem::path &package, const std::filesystem::path &directory,
                                    std::uint64_t max_bytes, xenon_unpack_info &out);

} // namespace xenon
