// Reads what an Xbox 360 content package (STFS or SVOD) or executable says about itself, without unpacking it. The
// signature is not checked: this is for showing and sorting files the player picked, not for trusting them.
#pragma once

#include "xenon_ios_core.h"

#include <cstdint>
#include <optional>
#include <span>
#include <string>

namespace xenon {

xenon_package_result inspect_package(std::span<const std::uint8_t> head, std::uint64_t file_size,
                                     xenon_package_info &out);
std::optional<xenon_xex_info> inspect_xex(std::span<const std::uint8_t> head);

// Up to the first zero. Surrogates without their other half become U+FFFD.
std::string utf8_from_utf16be(std::span<const std::uint8_t> bytes);

} // namespace xenon
