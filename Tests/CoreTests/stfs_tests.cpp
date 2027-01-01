// Unpacking of STFS packages. The packages are made here, good ones and hostile ones, without anything of a real game.
#include "check.hpp"
#include "stfs_unpacker.hpp"
#include "xenon_ios_xam.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <limits>
#include <random>
#include <sstream>
#include <string>
#include <utility>
#include <vector>

namespace {

namespace fs = std::filesystem;
using namespace std::string_literals;

constexpr std::uint64_t data_start = 0xB000;
constexpr std::uint32_t end_of_chain = 0xFFFFFF;
constexpr std::uint16_t root = 0xFFFF;
constexpr std::uint64_t no_limit = std::numeric_limits<std::uint64_t>::max();

const fs::path folder = fs::temp_directory_path() / "xenon-ios-stfs-tests";

// Where a package's tables and blocks are, found by laying them out one after the other as the console does, and not
// with the formula that is tested.
struct Layout {
    std::vector<std::uint64_t> blocks;
    std::vector<std::uint64_t> tables[3]; // of blocks, of tables, and the one on top
    std::uint64_t size = 0;

    Layout(std::uint32_t block_count, std::uint32_t copies) {
        std::uint64_t at = data_start;
        const auto table = [&](int level) {
            tables[level].push_back(at);
            at += std::uint64_t{copies} * 0x1000;
        };
        for (std::uint32_t block = 0; block < block_count; ++block) {
            if (block == 170 * 170) {
                table(2);
            }
            if (block == 170 || (block != 0 && block % (170 * 170) == 0)) {
                table(1);
            }
            if (block % 170 == 0) {
                table(0);
            }
            blocks.push_back(at);
            at += 0x1000;
        }
        size = at;
    }
};

class Package {
public:
    // `stream` is as long as the layout already, and zero.
    Package(std::iostream &stream, std::uint32_t block_count, bool read_only)
        : layout(block_count, read_only ? 1 : 2), stream_(stream), read_only_(read_only) {
        write(0, "LIVE");
        write32(0x340, 0xAD0E);
        write32(0x344, 2);
        write32(0x348, 2);
        write32(0x360, 0x58455042);
        const int top = layout.tables[2].empty() ? layout.tables[1].empty() ? 0 : 1 : 2;
        write(0x379, std::string{'\x24', '\0', static_cast<char>((read_only ? 1 : 0) | (active(top, 0) != 0 ? 2 : 0))});
        write32(0x379 + 0x1C, block_count);
        for (int level = 1; level <= top; ++level) {
            for (std::size_t child = 0; child < layout.tables[level - 1].size(); ++child) {
                const std::size_t table = child / 170;
                write32(layout.tables[level][table] + active(level, table) * 0x1000 + child % 170 * 0x18 + 0x14,
                        0x80000000u | (active(level - 1, child) != 0 ? 0x40000000u : 0));
            }
        }
    }

    void write(std::uint64_t at, std::string_view bytes) {
        stream_.seekp(static_cast<std::streamoff>(at));
        stream_.write(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    }

    void write32(std::uint64_t at, std::uint32_t value) {
        char bytes[4];
        xenon::store_be(reinterpret_cast<std::uint8_t *>(bytes), value);
        write(at, {bytes, 4});
    }

    void chain(const std::vector<std::uint32_t> &blocks, std::uint32_t after = end_of_chain) {
        for (std::size_t i = 0; i < blocks.size(); ++i) {
            const std::uint32_t block = blocks[i];
            write32(layout.tables[0][block / 170] + active(0, block / 170) * 0x1000 + block % 170 * 0x18 + 0x14,
                    0x80000000u | (i + 1 < blocks.size() ? blocks[i + 1] : after));
        }
    }

    void file_table(const std::vector<std::uint32_t> &blocks) {
        table_ = blocks;
        write(0x37C, {little(static_cast<std::uint32_t>(blocks.size())).data(), 2});
        write(0x37E, little(blocks.front()));
        chain(blocks);
    }

    void entry(std::size_t index, const std::string &name, std::uint8_t flags, std::uint32_t start, std::uint32_t size,
               std::uint16_t parent) {
        std::string bytes(0x40, '\0');
        bytes.replace(0, std::min<std::size_t>(name.size(), 0x28), name, 0, 0x28);
        bytes[0x28] = static_cast<char>(flags | name.size());
        bytes.replace(0x2F, 3, little(start));
        bytes[0x32] = static_cast<char>(parent >> 8);
        bytes[0x33] = static_cast<char>(parent & 0xFF);
        xenon::store_be(reinterpret_cast<std::uint8_t *>(&bytes[0x34]), size);
        write(layout.blocks[table_[index / 64]] + index % 64 * 0x40, bytes);
    }

    void directory(std::size_t index, const std::string &name, std::uint16_t parent = root) {
        entry(index, name, 0x80, 0, 0, parent);
    }

    void file(std::size_t index, const std::string &name, const std::string &content,
              const std::vector<std::uint32_t> &blocks, std::uint16_t parent = root) {
        entry(index, name, 0, blocks.empty() ? 0 : blocks.front(), static_cast<std::uint32_t>(content.size()), parent);
        chain(blocks);
        for (std::size_t i = 0; i < blocks.size(); ++i) {
            write(layout.blocks[blocks[i]], std::string_view(content).substr(i * 0x1000, 0x1000));
        }
    }

    const Layout layout;

private:
    // Which copy of a table counts. The other is left zero, and sends whoever reads it to block 0.
    std::uint64_t active(int level, std::size_t table) const {
        return read_only_ ? 0 : (table + static_cast<std::size_t>(level) + 1) % 2;
    }

    static std::string little(std::uint32_t value) {
        return {static_cast<char>(value & 0xFF), static_cast<char>(value >> 8 & 0xFF),
                static_cast<char>(value >> 16 & 0xFF)};
    }

    std::iostream &stream_;
    bool read_only_;
    std::vector<std::uint32_t> table_;
};

std::string noise(std::size_t size, unsigned seed) {
    std::minstd_rand random(seed);
    std::string out(size, '\0');
    for (char &c : out) {
        c = static_cast<char>(random() >> 8 & 0xFF);
    }
    return out;
}

std::string read(const fs::path &path) {
    std::ifstream file(path, std::ios::binary);
    return {std::istreambuf_iterator<char>(file), {}};
}

const std::string xex = noise(5000, 1);
const std::string harbor = noise(3 * 0x1000, 2);

constexpr std::uint32_t sample_blocks = 200; // enough for a table of tables

// A table of files in two blocks, two directories, and files in pieces.
std::string sample(bool read_only, const std::function<void(Package &)> &change = {}) {
    std::stringstream stream(std::string(Layout(sample_blocks, read_only ? 1 : 2).size, '\0'));
    Package package(stream, sample_blocks, read_only);
    package.file_table({0, 180});
    package.file(0, "default.xex", xex, {1, 2});
    package.file(1, "Harbor.bin", harbor, {169, 170, 7}, 3); // before its directory
    package.directory(2, "Media");
    package.directory(3, "Maps", 2);
    package.file(70, "empty.bin", "", {});
    if (change) {
        change(package);
    }
    return std::move(stream).str();
}

fs::path save(const std::string &bytes) {
    const fs::path path = folder / "package";
    std::ofstream(path, std::ios::binary | std::ios::trunc) << bytes;
    return path;
}

xenon_package_result unpack(const fs::path &package, const fs::path &directory, std::uint64_t max_bytes,
                            xenon_unpack_info &info) {
    return xenon_package_unpack_file(package.string().c_str(), directory.string().c_str(), max_bytes, &info);
}

// Also checks that nothing was written, here or anywhere near.
xenon_package_result refusal(const std::string &bytes, std::uint64_t max_bytes = no_limit) {
    const fs::path package = save(bytes);
    const auto count = [] { return std::distance(fs::recursive_directory_iterator(folder), {}); };
    const auto before = count();
    xenon_unpack_info info{1, 1, 1};
    const xenon_package_result result = unpack(package, folder / "out", max_bytes, info);
    CHECK(result == XENON_PACKAGE_OK || (count() == before && info.files == 0 && info.bytes == 0));
    fs::remove_all(folder / "out");
    return result;
}

xenon_package_result refusal(const std::function<void(Package &)> &change) {
    const xenon_package_result result = refusal(sample(true, change));
    CHECK(refusal(sample(false, change)) == result);
    return result;
}

void round_trip() {
    for (const bool read_only : {true, false}) {
        const fs::path package = save(sample(read_only));
        const fs::path out = folder / "Content" / "58455042" / "00000002" / "pack";
        xenon_unpack_info info{};
        CHECK(unpack(package, out, xex.size() + harbor.size(), info) == XENON_PACKAGE_OK);
        CHECK(info.files == 3 && info.directories == 2 && info.bytes == xex.size() + harbor.size());
        CHECK(read(out / "default.xex") == xex);
        CHECK(read(out / "Media" / "Maps" / "Harbor.bin") == harbor);
        CHECK(fs::is_regular_file(out / "empty.bin") && fs::file_size(out / "empty.bin") == 0);
        CHECK(!fs::exists(out.string() + ".partial"));
        CHECK(unpack(package, out, no_limit, info) == XENON_PACKAGE_DESTINATION_EXISTS);
        CHECK(read(out / "default.xex") == xex);

        // A title opens it as its content.
        xenon_xam *xam = xenon_xam_create();
        char path[1024];
        const xenon_content content{0x58455042, 2, "pack"};
        CHECK(xenon_xam_set_content_root(xam, folder.string().c_str()) == XENON_ERROR_SUCCESS);
        CHECK(xenon_xam_content_create(xam, "dlc", &content, XENON_CONTENT_OPEN_EXISTING) == XENON_ERROR_SUCCESS);
        CHECK(xenon_xam_resolve_path(xam, "dlc:\\media\\maps\\harbor.bin", path, sizeof(path)) == XENON_ERROR_SUCCESS);
        CHECK(read(path) == harbor);
        xenon_xam_destroy(xam);
        fs::remove_all(folder / "Content");
    }
}

// Chains that cross every kind of hash table, in a file with holes instead of the other blocks.
void large_packages() {
    for (const bool read_only : {true, false}) {
        constexpr std::uint32_t count = 2 * 28900 + 400;
        const fs::path path = folder / "large";
        std::ofstream(path, std::ios::binary).close();
        fs::resize_file(path, Layout(count, read_only ? 1 : 2).size);
        const std::string content = noise(11 * 0x1000 - 7, 3);
        {
            std::fstream stream(path, std::ios::binary | std::ios::in | std::ios::out);
            Package package(stream, count, read_only);
            package.file_table({28901});
            package.file(0, "a", content,
                         {169, 170, 339, 340, 28899, 28900, 29069, 29070, 57799, 57800, count - 1});
        }
        xenon_unpack_info info{};
        CHECK(unpack(path, folder / "out", no_limit, info) == XENON_PACKAGE_OK);
        CHECK(info.files == 1 && read(folder / "out" / "a") == content);
        fs::remove_all(folder / "out");
        fs::remove(path);
    }
}

void hostile_chains() {
    CHECK(refusal([](Package &p) { p.chain({1}, 1); }) == XENON_PACKAGE_BLOCK_REUSED);
    CHECK(refusal([](Package &p) { p.chain({169, 170}, 169); }) == XENON_PACKAGE_BLOCK_REUSED);
    CHECK(refusal([](Package &p) { p.chain({0}, 0); }) == XENON_PACKAGE_BLOCK_REUSED);           // the file table
    CHECK(refusal([](Package &p) { p.chain({169}, 0); }) == XENON_PACKAGE_BLOCK_REUSED);         // into the file table
    CHECK(refusal([](Package &p) { p.entry(4, "b", 0, 2, 1, root); }) == XENON_PACKAGE_BLOCK_REUSED); // of another file
    CHECK(refusal([](Package &p) { p.chain({1}); }) == XENON_PACKAGE_BAD_BLOCK);                 // too short
    CHECK(refusal([](Package &p) { p.chain({1}, sample_blocks); }) == XENON_PACKAGE_BAD_BLOCK);  // past the end
    CHECK(refusal([](Package &p) { p.chain({1}, 0xFFFFFE); }) == XENON_PACKAGE_BAD_BLOCK);
    CHECK(refusal([](Package &p) { p.entry(4, "b", 0, 0xABCDEF, 1, root); }) == XENON_PACKAGE_BAD_BLOCK);
    CHECK(refusal([](Package &p) { p.entry(4, "b", 0, 9, 0xFFFFFFFF, root); }) == XENON_PACKAGE_BAD_BLOCK);

    // A circle through the whole package, which would go on for as long as the size says.
    std::vector<std::uint32_t> all;
    for (std::uint32_t block = 8; block < 169; ++block) {
        all.push_back(block);
    }
    CHECK(refusal([&](Package &p) {
              p.entry(4, "b", 0, 8, 0x1000 * sample_blocks, root);
              p.chain(all, 8);
          }) == XENON_PACKAGE_BLOCK_REUSED);
}

void hostile_names() {
    for (const std::string &name :
         {".."s, "."s, "../evil"s, "..\\evil"s, "/etc/evil"s, "\\evil"s, "C:evil"s, "a/../../evil"s, "a\0b"s, "\0"s,
          ".. "s, "..."s, "evil\n"s, "\xC0\xAE\xC0\xAE"s, "\x7F"s}) {
        CHECK(refusal([&](Package &p) { p.entry(4, name, 0, 0, 0, root); }) == XENON_PACKAGE_UNSAFE_PATH);
        CHECK(refusal([&](Package &p) { p.directory(2, name); }) == XENON_PACKAGE_UNSAFE_PATH);
    }
    CHECK(refusal([](Package &p) { p.entry(4, std::string(41, 'a'), 0, 0, 0, root); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    CHECK(refusal([](Package &p) { p.entry(4, std::string(40, 'a'), 0, 0, 0, root); }) == XENON_PACKAGE_OK);
    CHECK(refusal([](Package &p) { p.entry(4, "..a..b", 0, 0, 0, root); }) == XENON_PACKAGE_OK);

    CHECK(refusal([](Package &p) { p.directory(2, "Media", 3); }) == XENON_PACKAGE_BAD_FILE_TABLE); // inside each other
    CHECK(refusal([](Package &p) { p.directory(2, "Media", 2); }) == XENON_PACKAGE_BAD_FILE_TABLE); // inside itself
    CHECK(refusal([](Package &p) { p.directory(2, "Media", 0); }) == XENON_PACKAGE_BAD_FILE_TABLE); // inside a file
    CHECK(refusal([](Package &p) { p.directory(2, "Media", 9); }) == XENON_PACKAGE_BAD_FILE_TABLE); // not used
    CHECK(refusal([](Package &p) { p.directory(2, "Media", 999); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    CHECK(refusal([](Package &p) { p.entry(4, "DEFAULT.xex", 0, 0, 0, root); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    CHECK(refusal([](Package &p) { p.directory(4, "default.xex"); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    const auto nested = [](std::uint16_t depth) {
        return [depth](Package &p) {
            for (std::uint16_t i = 0; i < depth; ++i) {
                p.directory(static_cast<std::size_t>(i) + 4, "d", i == 0 ? root : static_cast<std::uint16_t>(i + 3));
            }
        };
    };
    CHECK(refusal(nested(33)) == XENON_PACKAGE_OK);
    CHECK(refusal(nested(34)) == XENON_PACKAGE_BAD_FILE_TABLE);
}

void limits() {
    const std::string good = sample(true);
    const std::uint64_t bytes = xex.size() + harbor.size();
    CHECK(refusal(good, bytes) == XENON_PACKAGE_OK);
    CHECK(refusal(good, bytes - 1) == XENON_PACKAGE_TOO_LARGE);
    CHECK(refusal(good, 0) == XENON_PACKAGE_TOO_LARGE);

    CHECK(refusal("") == XENON_PACKAGE_NOT_A_PACKAGE);
    CHECK(refusal("LIV") == XENON_PACKAGE_NOT_A_PACKAGE);
    CHECK(refusal("LIVE") == XENON_PACKAGE_TRUNCATED_HEADER);
    CHECK(refusal(good.substr(0, 0x971A - 1)) == XENON_PACKAGE_TRUNCATED_HEADER);
    CHECK(refusal(good.substr(0, 0x971A)) == XENON_PACKAGE_INCOMPLETE);
    // Long enough for what the header says, but not for the hash tables.
    CHECK(refusal([](Package &p) { p.entry(4, "b", 0, sample_blocks - 1, 1, root); }) == XENON_PACKAGE_OK);
    CHECK(refusal(sample(true, [](Package &p) { p.entry(4, "b", 0, sample_blocks - 1, 1, root); })
                      .substr(0, data_start + sample_blocks * 0x1000)) == XENON_PACKAGE_INCOMPLETE);
    // Cut in the middle of the block.
    CHECK(refusal(sample(true, [](Package &p) { p.entry(4, "b", 0, sample_blocks - 1, 1, root); })
                      .substr(0, good.size() - 1)) == XENON_PACKAGE_INCOMPLETE);

    CHECK(refusal([](Package &p) { p.write32(0x3A9, 1); }) == XENON_PACKAGE_UNSUPPORTED_VOLUME);
    CHECK(refusal([](Package &p) { p.write32(0x340, 0xFFFFFFFF); }) == XENON_PACKAGE_BAD_HEADER);
    CHECK(refusal([](Package &p) { p.write32(0x379 + 0x1C, 0xFFFFFFFF); }) == XENON_PACKAGE_INCOMPLETE);
    CHECK(refusal([](Package &p) { p.write(0x37C, "\0\0"s); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    CHECK(refusal([](Package &p) { p.write(0x37C, "\xFF\xFF"); }) == XENON_PACKAGE_BAD_FILE_TABLE);
    CHECK(refusal([](Package &p) { p.write(0x37E, "\xFF\xFF\xFF"); }) == XENON_PACKAGE_BAD_BLOCK);

    xenon_unpack_info info{};
    CHECK(unpack(folder / "none", folder / "out", no_limit, info) == XENON_PACKAGE_UNREADABLE);
    CHECK(unpack(folder, folder / "out", no_limit, info) == XENON_PACKAGE_UNREADABLE);
    CHECK(xenon_package_unpack_file(nullptr, "out", 1, &info) == XENON_PACKAGE_UNREADABLE);
    const fs::path package = save(good);
    CHECK(xenon_package_unpack_file(package.string().c_str(), nullptr, 1, &info) == XENON_PACKAGE_UNREADABLE);
    CHECK(unpack(package, package / "out", no_limit, info) == XENON_PACKAGE_WRITE_FAILED); // inside a file

    // What an interrupted attempt left is not mixed in.
    fs::create_directories(folder / "out.partial");
    std::ofstream(folder / "out.partial" / "old") << "x";
    CHECK(unpack(package, folder / "out", no_limit, info) == XENON_PACKAGE_OK && !fs::exists(folder / "out" / "old"));
    fs::remove_all(folder / "out");
#ifndef _WIN32
    // Links that wait where the files go are not followed.
    fs::create_directories(folder / "elsewhere");
    fs::create_directory_symlink(folder / "elsewhere", folder / "out");
    CHECK(unpack(package, folder / "out", no_limit, info) == XENON_PACKAGE_DESTINATION_EXISTS);
    fs::remove(folder / "out");
    fs::create_directory_symlink(folder / "elsewhere", folder / "out.partial");
    CHECK(unpack(package, folder / "out", no_limit, info) == XENON_PACKAGE_OK && fs::is_empty(folder / "elsewhere"));
    fs::remove_all(folder / "out");
#endif
}

// Packages with random damage in the header, the tables and the list of files: whatever is accepted keeps the rules.
void random_damage() {
    for (const bool read_only : {true, false}) {
        const std::string good = sample(read_only);
        const Layout layout(sample_blocks, read_only ? 1 : 2);
        const std::uint64_t areas[][2] = {{0x340, 0x80},
                                          {layout.tables[0][0], 0x2000},
                                          {layout.tables[0][1], 0x2000},
                                          {layout.tables[1][0], 0x2000},
                                          {layout.blocks[0], 5 * 0x40},
                                          {layout.blocks[180], 7 * 0x40}};
        std::minstd_rand random(7);
        std::stringstream stream(good);
        int accepted = 0;
        int refused = 0;
        bool sound = true;
        for (int round = 0; round < 20000; ++round) {
            std::uint64_t changed[4];
            for (std::uint64_t &at : changed) {
                const auto &area = areas[random() % std::size(areas)];
                at = area[0] + random() % area[1];
                stream.seekp(static_cast<std::streamoff>(at));
                stream.put(static_cast<char>(random() >> 8 & 0xFF));
            }
            constexpr std::uint64_t limit = 100000;
            xenon::UnpackPlan plan;
            if (xenon::plan_unpack(stream, good.size(), limit, plan) == XENON_PACKAGE_OK) {
                ++accepted;
                std::vector<bool> used(sample_blocks * 2);
                std::uint64_t bytes = 0;
                for (const xenon::UnpackFile &file : plan.files) {
                    bytes += file.size;
                    std::uint64_t blocks = 0;
                    for (const auto &[first, count] : file.blocks) {
                        for (std::uint32_t block = first; block < first + count; ++block, ++blocks) {
                            sound = sound && block < used.size() && !used[block];
                            used[block % used.size()] = true;
                        }
                    }
                    sound = sound && blocks == (std::uint64_t{file.size} + 0xFFF) / 0x1000;
                    sound = sound && !file.path.starts_with('/') && ("/" + file.path + "/").find("/../") == std::string::npos;
                }
                sound = sound && bytes == plan.bytes && bytes <= limit;
            } else {
                ++refused;
            }
            stream.clear();
            for (const std::uint64_t at : changed) {
                stream.seekp(static_cast<std::streamoff>(at));
                stream.put(good[at]);
            }
        }
        CHECK(sound);
        CHECK(accepted > 1000 && refused > 1000);
    }
}

} // namespace

int main(int argc, char **argv) {
    if (argc == 3) { // stfs_tests <package> <directory>: unpacks a real one
        xenon_unpack_info info{};
        const xenon_package_result result = xenon_package_unpack_file(argv[1], argv[2], no_limit, &info);
        std::printf("%s\n%u files, %u directories, %llu bytes\n", xenon_package_result_text(result), info.files,
                    info.directories, static_cast<unsigned long long>(info.bytes));
        return result == XENON_PACKAGE_OK ? EXIT_SUCCESS : EXIT_FAILURE;
    }
    fs::remove_all(folder);
    fs::create_directories(folder);
    const std::pair<const char *, std::function<void()>> tests[] = {
        {"round trip", round_trip},         {"large packages", large_packages}, {"hostile chains", hostile_chains},
        {"hostile names", hostile_names}, {"limits", limits},                 {"random damage", random_damage},
    };
    for (const auto &[name, test] : tests) {
        const int before = failures;
        test();
        std::printf("%-18s %s\n", name, failures == before ? "ok" : "FAILED");
    }
    fs::remove_all(folder);
    std::printf("%d checks, %d failures\n", checks, failures);
    return failures == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
}
