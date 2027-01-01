// Decides when frames are due. A fixed grid of deadlines, so that sleeping a little too long in one frame does not
// add up; a frame that is late by more than a period starts a new grid instead of rushing the ones after it.
#pragma once

#include <cstdint>
#include <mutex>

namespace xenon {

class FramePacer {
public:
    static constexpr std::uint32_t lowest_rate = 10;
    static constexpr std::uint32_t highest_rate = 240;

    explicit FramePacer(std::uint32_t hz) noexcept;

    void set_rate(std::uint32_t hz) noexcept;
    std::uint32_t rate() const noexcept;
    std::uint64_t next_deadline(std::uint64_t now_ns, std::uint32_t interval) noexcept;

private:
    mutable std::mutex mutex_;
    std::uint32_t hz_;
    std::uint64_t deadline_ = 0;  // 0: no frame yet
    std::uint64_t remainder_ = 0; // of the division by the rate, so that 60 periods are exactly a second
};

} // namespace xenon
