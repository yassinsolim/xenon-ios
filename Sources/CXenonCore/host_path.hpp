// Names and paths of the console on the host. std::filesystem::path is UTF-8 here, but UTF-16 on Windows.
#pragma once

#include <algorithm>
#include <filesystem>
#include <string>
#include <string_view>

namespace xenon {

inline std::filesystem::path path_from_utf8(std::string_view text) {
    return std::filesystem::path(std::u8string(text.begin(), text.end()));
}

inline std::string path_to_utf8(const std::filesystem::path &path) {
    const std::u8string text = path.u8string();
    return std::string(text.begin(), text.end());
}

inline std::string lower(std::string_view text) {
    std::string out(text);
    for (char &c : out) { // the console folds ASCII only
        c = c >= 'A' && c <= 'Z' ? static_cast<char>(c - 'A' + 'a') : c;
    }
    return out;
}

// A name for one file or directory that cannot mean anything else on the host.
inline bool is_plain_name(std::string_view name) {
    return !name.empty() && name != "." && name != ".." && name.size() <= 255 && std::ranges::none_of(name, [](char c) {
        return static_cast<unsigned char>(c) < 0x20 || c == '/' || c == '\\' || c == ':';
    });
}

} // namespace xenon
