// The guest's 4 GiB address space on the host, and big-endian access to it.
#pragma once

#include <bit>
#include <concepts>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <mutex>
#include <optional>
#include <type_traits>
#include <vector>

namespace xenon {

template <typename T>
concept GuestValue = std::is_arithmetic_v<T> && sizeof(T) <= 8 && !std::same_as<T, bool>;

template <std::size_t Size>
using UnsignedOfSize =
    std::conditional_t<Size == 1, std::uint8_t,
                       std::conditional_t<Size == 2, std::uint16_t,
                                          std::conditional_t<Size == 4, std::uint32_t, std::uint64_t>>>;

// Written as shifts, which compilers turn into one load and a byte swap.
template <GuestValue T>
T load_be(const void *source) noexcept {
    unsigned char bytes[sizeof(T)];
    std::memcpy(bytes, source, sizeof(T));
    std::uint64_t bits = 0;
    for (const unsigned char byte : bytes) {
        bits = bits << 8 | byte;
    }
    return std::bit_cast<T>(static_cast<UnsignedOfSize<sizeof(T)>>(bits));
}

template <GuestValue T>
void store_be(void *dest, T value) noexcept {
    std::uint64_t bits = std::bit_cast<UnsignedOfSize<sizeof(T)>>(value);
    unsigned char bytes[sizeof(T)];
    for (std::size_t i = sizeof(T); i-- > 0; bits >>= 8) {
        bytes[i] = static_cast<unsigned char>(bits);
    }
    std::memcpy(dest, bytes, sizeof(T));
}

class GuestMemory {
public:
    static constexpr std::uint64_t space = std::uint64_t{1} << 32;

    // Nothing if the system does not give out 4 GiB of address space.
    static std::optional<GuestMemory> reserve();

    GuestMemory(GuestMemory &&other) noexcept;
    GuestMemory &operator=(GuestMemory &&) = delete;
    ~GuestMemory();

    std::uint8_t *base() const noexcept { return base_; }
    std::size_t page_size() const noexcept { return page_size_; }

    bool commit(std::uint32_t address, std::uint64_t size);
    bool decommit(std::uint32_t address, std::uint64_t size);
    bool is_committed(std::uint32_t address, std::uint64_t size) const;

    template <GuestValue T>
    std::optional<T> read(std::uint32_t address) const {
        if (!is_committed(address, sizeof(T))) {
            return std::nullopt;
        }
        return load_be<T>(base_ + address);
    }

    template <GuestValue T>
    bool write(std::uint32_t address, T value) {
        if (!is_committed(address, sizeof(T))) {
            return false;
        }
        store_be(base_ + address, value);
        return true;
    }

private:
    GuestMemory(std::uint8_t *base, std::size_t page_size);

    std::uint8_t *base_;
    std::size_t page_size_;
    mutable std::mutex mutex_;
    std::vector<bool> committed_; // one per page
};

} // namespace xenon
