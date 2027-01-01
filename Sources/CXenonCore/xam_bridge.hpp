// What a title's XAM imports see of the host: controllers, achievements and storage.
#pragma once

#include "xenon_ios_xam.h"

#include <array>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <map>
#include <mutex>
#include <optional>
#include <set>
#include <span>
#include <string>
#include <string_view>

namespace xenon {

class XamBridge {
public:
    // ---- input ----
    std::uint32_t set_gamepad(std::uint32_t user, const xenon_gamepad *gamepad);
    std::uint32_t get_state(std::uint32_t user, xenon_input_state &out) const;
    std::uint32_t set_vibration(std::uint32_t user, const xenon_vibration &vibration);
    std::uint32_t get_vibration(std::uint32_t user, xenon_vibration &out) const;

    // ---- achievements ----
    void register_achievement(const xenon_achievement &achievement);
    void restore_achievements(std::span<const std::uint32_t> ids);
    void unlock_achievement(std::uint32_t id);
    bool is_unlocked(std::uint32_t id) const;
    std::optional<xenon_achievement> next_toast();
    void reset_title();

    // ---- joining a lobby ----
    std::uint32_t set_join(const xenon_join &join);
    std::optional<xenon_join> take_join();

    // ---- content ----
    std::uint32_t set_content_root(std::filesystem::path directory);
    std::uint32_t mount(std::string_view root, std::filesystem::path directory);
    std::uint32_t unmount(std::string_view root);
    std::uint32_t create_content(std::string_view root, const xenon_content &content, std::uint32_t disposition);
    std::uint32_t delete_content(const xenon_content &content);
    // A Win32 code, and the path if that is success.
    std::uint32_t resolve(std::string_view guest_path, std::filesystem::path &out) const;

private:
    std::optional<std::filesystem::path> content_directory(const xenon_content &content) const;

    struct User {
        bool connected = false;
        xenon_input_state state{};
        xenon_vibration vibration{};
    };

    mutable std::mutex mutex_;
    std::array<User, XENON_USER_COUNT> users_{};
    std::map<std::uint32_t, xenon_achievement> achievements_;
    std::set<std::uint32_t> unlocked_;
    std::deque<xenon_achievement> toasts_;
    std::optional<xenon_join> join_;
    std::filesystem::path content_root_;
    std::map<std::string, std::filesystem::path> mounts_; // by name in lower case
};

} // namespace xenon
