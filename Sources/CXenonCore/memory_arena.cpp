#include "memory_arena.hpp"

#include "xenon_ios_core.h"

#include <algorithm>
#include <new>
#include <utility>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <sys/mman.h>
#include <unistd.h>
#endif

namespace xenon {
namespace {

// Apple Silicon's page. Used everywhere, so that a port does not come to rely on the 4 KiB of a PC.
constexpr std::size_t smallest_page = 16384;

#ifdef _WIN32

std::size_t system_page() {
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    return info.dwPageSize;
}

void *reserve_space(std::uint64_t size) { return VirtualAlloc(nullptr, size, MEM_RESERVE, PAGE_NOACCESS); }
void release_space(void *base, std::uint64_t) { VirtualFree(base, 0, MEM_RELEASE); }
bool commit_pages(void *at, std::size_t size) {
    return VirtualAlloc(at, size, MEM_COMMIT, PAGE_READWRITE) != nullptr;
}
bool decommit_pages(void *at, std::size_t size) { return VirtualFree(at, size, MEM_DECOMMIT) != 0; }

#else

#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif

std::size_t system_page() { return static_cast<std::size_t>(sysconf(_SC_PAGESIZE)); }

void *reserve_space(std::uint64_t size) {
    void *base = mmap(nullptr, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
    return base == MAP_FAILED ? nullptr : base;
}
void release_space(void *base, std::uint64_t size) { munmap(base, size); }
bool commit_pages(void *at, std::size_t size) { return mprotect(at, size, PROT_READ | PROT_WRITE) == 0; }
bool decommit_pages(void *at, std::size_t size) {
    // A new mapping in place of the old one: the memory goes back at once and is zero when it is used again, which
    // madvise does not promise on Darwin.
    return mmap(at, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE | MAP_FIXED, -1, 0) != MAP_FAILED;
}

#endif

} // namespace

std::optional<GuestMemory> GuestMemory::reserve() {
    void *base = reserve_space(space);
    if (base == nullptr) {
        return std::nullopt;
    }
    return GuestMemory(static_cast<std::uint8_t *>(base), std::max(system_page(), smallest_page));
}

GuestMemory::GuestMemory(std::uint8_t *base, std::size_t page_size)
    : base_(base), page_size_(page_size), committed_(static_cast<std::size_t>(space / page_size)) {}

GuestMemory::GuestMemory(GuestMemory &&other) noexcept
    : base_(std::exchange(other.base_, nullptr)), page_size_(other.page_size_),
      committed_(std::move(other.committed_)) {}

GuestMemory::~GuestMemory() {
    if (base_ != nullptr) {
        release_space(base_, space);
    }
}

bool GuestMemory::commit(std::uint32_t address, std::uint64_t size) {
    if (size == 0 || size > space - address) {
        return false;
    }
    const std::size_t first = address / page_size_;
    const auto last = static_cast<std::size_t>((address + size - 1) / page_size_);
    const std::lock_guard lock(mutex_);
    if (!commit_pages(base_ + first * page_size_, (last - first + 1) * page_size_)) {
        return false;
    }
    std::fill(committed_.begin() + static_cast<std::ptrdiff_t>(first),
              committed_.begin() + static_cast<std::ptrdiff_t>(last + 1), true);
    return true;
}

bool GuestMemory::decommit(std::uint32_t address, std::uint64_t size) {
    if (size == 0 || size > space - address) {
        return false;
    }
    const auto first = static_cast<std::size_t>((std::uint64_t{address} + page_size_ - 1) / page_size_);
    const auto end = static_cast<std::size_t>((address + size) / page_size_);
    if (first >= end) {
        return true;
    }
    const std::lock_guard lock(mutex_);
    if (!decommit_pages(base_ + first * page_size_, (end - first) * page_size_)) {
        return false;
    }
    std::fill(committed_.begin() + static_cast<std::ptrdiff_t>(first),
              committed_.begin() + static_cast<std::ptrdiff_t>(end), false);
    return true;
}

bool GuestMemory::is_committed(std::uint32_t address, std::uint64_t size) const {
    if (size == 0 || size > space - address) {
        return false;
    }
    const std::size_t first = address / page_size_;
    const auto last = static_cast<std::size_t>((address + size - 1) / page_size_);
    const std::lock_guard lock(mutex_);
    for (std::size_t page = first; page <= last; ++page) {
        if (!committed_[page]) {
            return false;
        }
    }
    return true;
}

} // namespace xenon

struct xenon_memory {
    xenon::GuestMemory guest;
};

namespace {

template <typename T>
bool read(const xenon_memory *memory, uint32_t address, T *value) {
    const auto found = memory->guest.read<T>(address);
    if (found) {
        *value = *found;
    }
    return found.has_value();
}

} // namespace

extern "C" {

xenon_memory *xenon_memory_create(void) {
    auto guest = xenon::GuestMemory::reserve();
    return guest ? new (std::nothrow) xenon_memory{std::move(*guest)} : nullptr;
}

void xenon_memory_destroy(xenon_memory *memory) { delete memory; }
uint8_t *xenon_memory_base(const xenon_memory *memory) { return memory->guest.base(); }
size_t xenon_memory_page_size(const xenon_memory *memory) { return memory->guest.page_size(); }

bool xenon_memory_commit(xenon_memory *memory, uint32_t address, uint64_t size) {
    return memory->guest.commit(address, size);
}
bool xenon_memory_decommit(xenon_memory *memory, uint32_t address, uint64_t size) {
    return memory->guest.decommit(address, size);
}
bool xenon_memory_is_committed(const xenon_memory *memory, uint32_t address, uint64_t size) {
    return memory->guest.is_committed(address, size);
}

bool xenon_memory_read_u8(const xenon_memory *m, uint32_t address, uint8_t *value) { return read(m, address, value); }
bool xenon_memory_read_u16(const xenon_memory *m, uint32_t address, uint16_t *value) { return read(m, address, value); }
bool xenon_memory_read_u32(const xenon_memory *m, uint32_t address, uint32_t *value) { return read(m, address, value); }
bool xenon_memory_read_u64(const xenon_memory *m, uint32_t address, uint64_t *value) { return read(m, address, value); }
bool xenon_memory_write_u8(xenon_memory *m, uint32_t address, uint8_t value) { return m->guest.write(address, value); }
bool xenon_memory_write_u16(xenon_memory *m, uint32_t address, uint16_t value) { return m->guest.write(address, value); }
bool xenon_memory_write_u32(xenon_memory *m, uint32_t address, uint32_t value) { return m->guest.write(address, value); }
bool xenon_memory_write_u64(xenon_memory *m, uint32_t address, uint64_t value) { return m->guest.write(address, value); }

} // extern "C"
