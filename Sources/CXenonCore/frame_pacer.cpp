#include "frame_pacer.hpp"

#include "xenon_ios_xam.h"

#include <algorithm>
#include <chrono>
#include <new>
#include <thread>

namespace xenon {

FramePacer::FramePacer(std::uint32_t hz) noexcept : hz_(std::clamp(hz, lowest_rate, highest_rate)) {}

void FramePacer::set_rate(std::uint32_t hz) noexcept {
    const std::lock_guard lock(mutex_);
    hz_ = std::clamp(hz, lowest_rate, highest_rate);
    remainder_ = 0;
}

std::uint32_t FramePacer::rate() const noexcept {
    const std::lock_guard lock(mutex_);
    return hz_;
}

std::uint64_t FramePacer::next_deadline(std::uint64_t now_ns, std::uint32_t interval) noexcept {
    const std::lock_guard lock(mutex_);
    if (interval == 0 || deadline_ == 0) {
        deadline_ = now_ns;
        remainder_ = 0;
        return now_ns;
    }
    const std::uint64_t numerator = std::uint64_t{1'000'000'000} * std::min(interval, 8u) + remainder_;
    const std::uint64_t period = numerator / hz_;
    const std::uint64_t due = deadline_ + period;
    if (now_ns > due + period) {
        deadline_ = now_ns;
        remainder_ = 0;
        return now_ns;
    }
    remainder_ = numerator % hz_;
    deadline_ = due;
    return std::max(due, now_ns);
}

} // namespace xenon

struct xenon_pacer {
    xenon::FramePacer pacer;
};

extern "C" {

xenon_pacer *xenon_pacer_create(uint32_t hz) { return new (std::nothrow) xenon_pacer{xenon::FramePacer(hz)}; }
void xenon_pacer_destroy(xenon_pacer *pacer) { delete pacer; }
void xenon_pacer_set_rate(xenon_pacer *pacer, uint32_t hz) { pacer->pacer.set_rate(hz); }
uint32_t xenon_pacer_rate(const xenon_pacer *pacer) { return pacer->pacer.rate(); }

uint64_t xenon_pacer_next_deadline(xenon_pacer *pacer, uint64_t now_ns, uint32_t interval) {
    return pacer->pacer.next_deadline(now_ns, interval);
}

uint64_t xenon_pacer_swap_wait(xenon_pacer *pacer, uint32_t interval) {
    using clock = std::chrono::steady_clock;
    const auto now = clock::now();
    const auto now_ns = static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(now.time_since_epoch()).count());
    const std::uint64_t due = pacer->pacer.next_deadline(now_ns, interval);
    if (due <= now_ns) {
        return 0;
    }
    std::this_thread::sleep_for(std::chrono::nanoseconds(due - now_ns));
    return static_cast<std::uint64_t>(
        std::chrono::duration_cast<std::chrono::nanoseconds>(clock::now() - now).count());
}

} // extern "C"
