#include "xam_bridge.hpp"

#include "host_path.hpp"
#include "memory_arena.hpp"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <system_error>
#include <utility>

namespace xenon {
namespace {

namespace fs = std::filesystem;

// `name` in `directory`: as it is written if that exists, else the entry that differs only in case, else as written.
fs::path find_entry(const fs::path &directory, std::string_view name) {
    fs::path exact = directory / path_from_utf8(name);
    std::error_code error;
    if (fs::exists(exact, error)) {
        return exact;
    }
    const std::string wanted = lower(name);
    for (fs::directory_iterator it(directory, error), end; !error && it != end; it.increment(error)) {
        if (lower(path_to_utf8(it->path().filename())) == wanted) {
            return it->path();
        }
    }
    return exact;
}

template <std::size_t Size>
void set_text(char (&out)[Size], std::string_view text) {
    std::size_t length = std::min(text.size(), Size - 1);
    while (length < text.size() && length > 0 && (static_cast<unsigned char>(text[length]) & 0xC0) == 0x80) {
        --length; // not in the middle of a character
    }
    std::memcpy(out, text.data(), length);
    out[length] = 0;
}

std::string_view view(const char *text) { return text == nullptr ? "" : text; }

constexpr std::uint32_t invalid_parameter = XENON_ERROR_INVALID_PARAMETER;

} // namespace

// ---- input ----

std::uint32_t XamBridge::set_gamepad(std::uint32_t user, const xenon_gamepad *gamepad) {
    if (user >= users_.size()) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    User &entry = users_[user];
    if (gamepad == nullptr) {
        entry.connected = false;
        entry.state.gamepad = {};
        entry.vibration = {};
        return XENON_ERROR_SUCCESS;
    }
    const xenon_gamepad &old = entry.state.gamepad;
    const bool same = old.buttons == gamepad->buttons && old.left_trigger == gamepad->left_trigger &&
                      old.right_trigger == gamepad->right_trigger && old.thumb_lx == gamepad->thumb_lx &&
                      old.thumb_ly == gamepad->thumb_ly && old.thumb_rx == gamepad->thumb_rx &&
                      old.thumb_ry == gamepad->thumb_ry;
    if (!same || !entry.connected) {
        ++entry.state.packet_number;
    }
    entry.connected = true;
    entry.state.gamepad = *gamepad;
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::get_state(std::uint32_t user, xenon_input_state &out) const {
    out = {};
    if (user >= users_.size()) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    if (!users_[user].connected) {
        return XENON_ERROR_DEVICE_NOT_CONNECTED;
    }
    out = users_[user].state;
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::set_vibration(std::uint32_t user, const xenon_vibration &vibration) {
    if (user >= users_.size()) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    if (!users_[user].connected) {
        return XENON_ERROR_DEVICE_NOT_CONNECTED;
    }
    users_[user].vibration = vibration;
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::get_vibration(std::uint32_t user, xenon_vibration &out) const {
    out = {};
    if (user >= users_.size()) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    out = users_[user].vibration;
    return XENON_ERROR_SUCCESS;
}

// ---- achievements ----

void XamBridge::register_achievement(const xenon_achievement &achievement) {
    const std::lock_guard lock(mutex_);
    achievements_[achievement.id] = achievement;
}

void XamBridge::restore_achievements(std::span<const std::uint32_t> ids) {
    const std::lock_guard lock(mutex_);
    unlocked_.insert(ids.begin(), ids.end());
}

void XamBridge::unlock_achievement(std::uint32_t id) {
    const std::lock_guard lock(mutex_);
    if (!unlocked_.insert(id).second) {
        return;
    }
    const auto known = achievements_.find(id);
    if (known != achievements_.end()) {
        toasts_.push_back(known->second);
        return;
    }
    xenon_achievement unknown{};
    unknown.id = id;
    std::snprintf(unknown.name, sizeof(unknown.name), "Achievement %u", static_cast<unsigned>(id));
    toasts_.push_back(unknown);
}

bool XamBridge::is_unlocked(std::uint32_t id) const {
    const std::lock_guard lock(mutex_);
    return unlocked_.contains(id);
}

std::optional<xenon_achievement> XamBridge::next_toast() {
    const std::lock_guard lock(mutex_);
    if (toasts_.empty()) {
        return std::nullopt;
    }
    const xenon_achievement toast = toasts_.front();
    toasts_.pop_front();
    return toast;
}

void XamBridge::reset_title() {
    const std::lock_guard lock(mutex_);
    achievements_.clear();
    unlocked_.clear();
    toasts_.clear();
    mounts_.clear();
    join_.reset();
}

// ---- joining a lobby ----

std::uint32_t XamBridge::set_join(const xenon_join &join) {
    const auto ends = [](const auto &text) { return std::memchr(text, 0, sizeof(text)) != nullptr; };
    if (!ends(join.lobby_code) || !ends(join.join_token) || !ends(join.xsession_info) ||
        (join.join_token[0] == 0) == (join.xsession_info[0] == 0)) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    join_ = join;
    return XENON_ERROR_SUCCESS;
}

std::optional<xenon_join> XamBridge::take_join() {
    const std::lock_guard lock(mutex_);
    return std::exchange(join_, std::nullopt);
}

// ---- content ----

std::uint32_t XamBridge::set_content_root(fs::path directory) {
    std::error_code error;
    fs::create_directories(directory, error);
    if (!fs::is_directory(directory, error)) {
        return XENON_ERROR_PATH_NOT_FOUND;
    }
    const std::lock_guard lock(mutex_);
    content_root_ = std::move(directory);
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::mount(std::string_view root, fs::path directory) {
    if (!is_plain_name(root)) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    std::error_code error;
    if (!fs::is_directory(directory, error)) {
        return XENON_ERROR_PATH_NOT_FOUND;
    }
    const std::lock_guard lock(mutex_);
    mounts_[lower(root)] = std::move(directory);
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::unmount(std::string_view root) {
    const std::lock_guard lock(mutex_);
    return mounts_.erase(lower(root)) != 0 ? XENON_ERROR_SUCCESS : XENON_ERROR_PATH_NOT_FOUND;
}

// With mutex_ held.
std::optional<fs::path> XamBridge::content_directory(const xenon_content &content) const {
    if (content_root_.empty() || !is_plain_name(view(content.file_name))) {
        return std::nullopt;
    }
    char title[9];
    char type[9];
    std::snprintf(title, sizeof(title), "%08X", static_cast<unsigned>(content.title_id));
    std::snprintf(type, sizeof(type), "%08X", static_cast<unsigned>(content.content_type));
    return find_entry(content_root_ / "Content" / title / type, content.file_name);
}

std::uint32_t XamBridge::create_content(std::string_view root, const xenon_content &content,
                                        std::uint32_t disposition) {
    if (!is_plain_name(root) || disposition < XENON_CONTENT_CREATE_NEW ||
        disposition > XENON_CONTENT_TRUNCATE_EXISTING) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const std::lock_guard lock(mutex_);
    const auto directory = content_directory(content);
    if (!directory) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    std::error_code error;
    const bool exists = fs::is_directory(*directory, error);
    if (exists && disposition == XENON_CONTENT_CREATE_NEW) {
        return XENON_ERROR_ALREADY_EXISTS;
    }
    if (!exists && (disposition == XENON_CONTENT_OPEN_EXISTING || disposition == XENON_CONTENT_TRUNCATE_EXISTING)) {
        return XENON_ERROR_FILE_NOT_FOUND;
    }
    error.clear();
    if (exists && (disposition == XENON_CONTENT_CREATE_ALWAYS || disposition == XENON_CONTENT_TRUNCATE_EXISTING)) {
        fs::remove_all(*directory, error);
    }
    if (!error) {
        fs::create_directories(*directory, error);
    }
    if (error) {
        return XENON_ERROR_ACCESS_DENIED;
    }
    mounts_[lower(root)] = *directory;
    return XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::delete_content(const xenon_content &content) {
    const std::lock_guard lock(mutex_);
    const auto directory = content_directory(content);
    if (!directory) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    std::error_code error;
    if (!fs::is_directory(*directory, error)) {
        return XENON_ERROR_FILE_NOT_FOUND;
    }
    fs::remove_all(*directory, error);
    return error ? XENON_ERROR_ACCESS_DENIED : XENON_ERROR_SUCCESS;
}

std::uint32_t XamBridge::resolve(std::string_view guest_path, fs::path &out) const {
    const std::size_t colon = guest_path.find(':');
    if (colon == std::string_view::npos) {
        return XENON_ERROR_BAD_PATHNAME;
    }
    fs::path path;
    {
        const std::lock_guard lock(mutex_);
        const auto mount = mounts_.find(lower(guest_path.substr(0, colon)));
        if (mount == mounts_.end()) {
            return XENON_ERROR_PATH_NOT_FOUND;
        }
        path = mount->second;
    }
    std::string_view rest = guest_path.substr(colon + 1);
    while (!rest.empty()) {
        const std::size_t end = std::min(rest.find_first_of("\\/"), rest.size());
        const std::string_view name = rest.substr(0, end);
        rest.remove_prefix(std::min(end + 1, rest.size()));
        if (name.empty() || name == ".") {
            continue;
        }
        if (!is_plain_name(name)) { // ".." as well
            return XENON_ERROR_BAD_PATHNAME;
        }
        path = find_entry(path, name);
    }
    out = std::move(path);
    return XENON_ERROR_SUCCESS;
}

} // namespace xenon

using namespace xenon;

struct xenon_xam {
    XamBridge bridge;
};

extern "C" {

xenon_xam *xenon_xam_create(void) { return new xenon_xam; }
void xenon_xam_destroy(xenon_xam *xam) { delete xam; }

xenon_xam *xenon_xam_shared(void) {
    static xenon_xam *const shared = new xenon_xam; // never destroyed: guest threads may outlive main
    return shared;
}

uint32_t xenon_xam_set_gamepad(xenon_xam *xam, uint32_t user, const xenon_gamepad *gamepad) {
    return xam->bridge.set_gamepad(user, gamepad);
}

uint32_t xenon_xam_get_vibration(xenon_xam *xam, uint32_t user, xenon_vibration *out) {
    return out == nullptr ? invalid_parameter : xam->bridge.get_vibration(user, *out);
}

uint32_t xenon_xam_input_get_state(xenon_xam *xam, uint32_t user, xenon_input_state *out) {
    return out == nullptr ? invalid_parameter : xam->bridge.get_state(user, *out);
}

uint32_t xenon_xam_input_set_state(xenon_xam *xam, uint32_t user, const xenon_vibration *vibration) {
    return vibration == nullptr ? invalid_parameter : xam->bridge.set_vibration(user, *vibration);
}

uint32_t xenon_xam_guest_input_get_state(xenon_xam *xam, uint32_t user, void *guest_state) {
    xenon_input_state state{};
    const std::uint32_t result = xam->bridge.get_state(user, state);
    // Titles also ask with no buffer, to see whether a controller is there.
    if (result == XENON_ERROR_SUCCESS && guest_state != nullptr) {
        auto *out = static_cast<std::uint8_t *>(guest_state);
        store_be(out, state.packet_number);
        store_be(out + 4, state.gamepad.buttons);
        out[6] = state.gamepad.left_trigger;
        out[7] = state.gamepad.right_trigger;
        store_be(out + 8, state.gamepad.thumb_lx);
        store_be(out + 10, state.gamepad.thumb_ly);
        store_be(out + 12, state.gamepad.thumb_rx);
        store_be(out + 14, state.gamepad.thumb_ry);
    }
    return result;
}

uint32_t xenon_xam_guest_input_set_state(xenon_xam *xam, uint32_t user, const void *guest_vibration) {
    if (guest_vibration == nullptr) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const auto *in = static_cast<const std::uint8_t *>(guest_vibration);
    return xam->bridge.set_vibration(user, {load_be<std::uint16_t>(in), load_be<std::uint16_t>(in + 2)});
}

float xenon_rumble_curve(uint16_t motor) {
    constexpr float threshold = 0.02f; // below this the console's motors do not turn
    constexpr float weakest = 0.12f;   // and below this a haptic actuator cannot be felt
    const float x = static_cast<float>(motor) / 65535.0f;
    if (x < threshold) {
        return 0.0f;
    }
    return weakest + (1.0f - weakest) * std::pow((x - threshold) / (1.0f - threshold), 0.75f);
}

xenon_rumble xenon_rumble_step(xenon_rumble current, xenon_vibration vibration, float intensity, float seconds) {
    const float strength = std::clamp(intensity, 0.0f, 1.0f);
    const auto approach = [seconds](float from, float to, float spin_up, float spin_down) {
        const float time = to > from ? spin_up : spin_down;
        const float value = from + (to - from) * (1.0f - std::exp(-std::max(seconds, 0.0f) / time));
        return to == 0.0f && value < 0.005f ? 0.0f : value;
    };
    // The heavy motor takes longer to get going and to stop.
    return {approach(current.low, xenon_rumble_curve(vibration.left_motor) * strength, 0.030f, 0.080f),
            approach(current.high, xenon_rumble_curve(vibration.right_motor) * strength, 0.012f, 0.040f)};
}

uint32_t xenon_xam_register_achievement(xenon_xam *xam, uint32_t id, uint32_t gamerscore, const char *name,
                                        const char *description) {
    if (name == nullptr) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    xenon_achievement achievement{};
    achievement.id = id;
    achievement.gamerscore = gamerscore;
    set_text(achievement.name, name);
    set_text(achievement.description, view(description));
    xam->bridge.register_achievement(achievement);
    return XENON_ERROR_SUCCESS;
}

uint32_t xenon_xam_restore_achievements(xenon_xam *xam, const uint32_t *ids, uint32_t count) {
    if (ids == nullptr && count != 0) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    xam->bridge.restore_achievements({ids, count});
    return XENON_ERROR_SUCCESS;
}

uint32_t xenon_xam_write_achievements(xenon_xam *xam, uint32_t user, const uint32_t *ids, uint32_t count) {
    if (user >= XENON_USER_COUNT || ids == nullptr || count == 0) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    for (std::uint32_t i = 0; i < count; ++i) {
        xam->bridge.unlock_achievement(ids[i]);
    }
    return XENON_ERROR_SUCCESS;
}

uint32_t xenon_xam_guest_write_achievements(xenon_xam *xam, const void *guest_achievements, uint32_t count) {
    if (guest_achievements == nullptr || count == 0) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    const auto *entries = static_cast<const std::uint8_t *>(guest_achievements);
    for (std::size_t i = 0; i < count; ++i) { // all or none
        if (load_be<std::uint32_t>(entries + 8 * i) >= XENON_USER_COUNT) {
            return XENON_ERROR_INVALID_PARAMETER;
        }
    }
    for (std::size_t i = 0; i < count; ++i) {
        xam->bridge.unlock_achievement(load_be<std::uint32_t>(entries + 8 * i + 4));
    }
    return XENON_ERROR_SUCCESS;
}

bool xenon_xam_is_achievement_unlocked(xenon_xam *xam, uint32_t id) { return xam->bridge.is_unlocked(id); }

bool xenon_xam_next_toast(xenon_xam *xam, xenon_achievement *out) {
    const auto toast = xam->bridge.next_toast();
    if (toast) {
        *out = *toast;
    }
    return toast.has_value();
}

void xenon_xam_reset_title(xenon_xam *xam) { xam->bridge.reset_title(); }

uint32_t xenon_xam_set_join(xenon_xam *xam, const xenon_join *join) {
    return join == nullptr ? invalid_parameter : xam->bridge.set_join(*join);
}

bool xenon_xam_take_join(xenon_xam *xam, xenon_join *out) {
    const auto join = xam->bridge.take_join();
    if (join) {
        *out = *join;
    }
    return join.has_value();
}

uint32_t xenon_xam_set_content_root(xenon_xam *xam, const char *utf8_directory) {
    return view(utf8_directory).empty() ? invalid_parameter
                                        : xam->bridge.set_content_root(path_from_utf8(utf8_directory));
}

uint32_t xenon_xam_mount(xenon_xam *xam, const char *root, const char *utf8_directory) {
    return view(utf8_directory).empty() ? invalid_parameter
                                        : xam->bridge.mount(view(root), path_from_utf8(utf8_directory));
}

uint32_t xenon_xam_unmount(xenon_xam *xam, const char *root) { return xam->bridge.unmount(view(root)); }

uint32_t xenon_xam_content_create(xenon_xam *xam, const char *root, const xenon_content *content,
                                  uint32_t disposition) {
    return content == nullptr ? invalid_parameter : xam->bridge.create_content(view(root), *content, disposition);
}

uint32_t xenon_xam_content_delete(xenon_xam *xam, const xenon_content *content) {
    return content == nullptr ? invalid_parameter : xam->bridge.delete_content(*content);
}

uint32_t xenon_xam_resolve_path(xenon_xam *xam, const char *guest_path, char *buffer, size_t size) {
    if (guest_path == nullptr || buffer == nullptr) {
        return XENON_ERROR_INVALID_PARAMETER;
    }
    std::filesystem::path path;
    const std::uint32_t result = xam->bridge.resolve(guest_path, path);
    if (result != XENON_ERROR_SUCCESS) {
        return result;
    }
    const std::string text = path_to_utf8(path);
    if (text.size() >= size) {
        return XENON_ERROR_INSUFFICIENT_BUFFER;
    }
    std::memcpy(buffer, text.c_str(), text.size() + 1);
    return XENON_ERROR_SUCCESS;
}

} // extern "C"
