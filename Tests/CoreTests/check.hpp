// What the test programs of the core share.
#pragma once

#include "memory_arena.hpp"

#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <string_view>
#include <vector>

inline int failures = 0;
inline int checks = 0;

#define CHECK(condition)                                                                                              \
    do {                                                                                                               \
        ++checks;                                                                                                      \
        if (!(condition)) {                                                                                            \
            ++failures;                                                                                                \
            std::printf("  %s:%d: %s\n", __FILE__, __LINE__, #condition);                                              \
        }                                                                                                              \
    } while (false)

inline void put32(std::vector<std::uint8_t> &out, std::size_t at, std::uint32_t value) {
    xenon::store_be(&out[at], value);
}
