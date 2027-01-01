// UTF-8 to and from std::filesystem::path, which on Windows is UTF-16.
#pragma once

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

} // namespace xenon
