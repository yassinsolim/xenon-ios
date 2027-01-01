#include "xenon_ios_port.h"

#include <algorithm>
#include <map>
#include <mutex>
#include <string_view>
#include <vector>

namespace {

struct Registry {
    std::mutex mutex;
    std::vector<xenon_port> ports;
    std::map<std::uint32_t, std::vector<xenon_leaderboard>> boards; // by title
};

Registry &registry() { // made on first use: ports register from constructors, in no particular order
    static Registry *const shared = new Registry;
    return *shared;
}

} // namespace

extern "C" {

bool xenon_port_register(const xenon_port *port) {
    if (port == nullptr || port->abi != XENON_PORT_ABI || port->title_id == 0 || port->name == nullptr ||
        port->run == nullptr || port->request_stop == nullptr) {
        return false;
    }
    Registry &all = registry();
    const std::lock_guard lock(all.mutex);
    if (std::ranges::find(all.ports, port->title_id, &xenon_port::title_id) != all.ports.end()) {
        return false;
    }
    all.ports.push_back(*port);
    return true;
}

bool xenon_port_find(uint32_t title_id, xenon_port *out) {
    Registry &all = registry();
    const std::lock_guard lock(all.mutex);
    const auto found = std::ranges::find(all.ports, title_id, &xenon_port::title_id);
    if (found == all.ports.end()) {
        return false;
    }
    *out = *found;
    return true;
}

size_t xenon_port_count(void) {
    Registry &all = registry();
    const std::lock_guard lock(all.mutex);
    return all.ports.size();
}

bool xenon_leaderboard_register(uint32_t title_id, const xenon_leaderboard *board) {
    if (title_id == 0 || board == nullptr || board->board_id == nullptr || board->name == nullptr) {
        return false;
    }
    const std::string_view id = board->board_id;
    const auto allowed = [](char c) {
        return (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '.';
    };
    if (id.empty() || id.size() > 32 || !std::ranges::all_of(id, allowed)) {
        return false;
    }
    Registry &all = registry();
    const std::lock_guard lock(all.mutex);
    auto &boards = all.boards[title_id];
    if (std::ranges::any_of(boards, [&](const xenon_leaderboard &known) { return id == known.board_id; })) {
        return false;
    }
    boards.push_back(*board);
    return true;
}

bool xenon_leaderboard_at(uint32_t title_id, size_t index, xenon_leaderboard *out) {
    Registry &all = registry();
    const std::lock_guard lock(all.mutex);
    const auto found = all.boards.find(title_id);
    if (found == all.boards.end() || index >= found->second.size()) {
        return false;
    }
    *out = found->second[index];
    return true;
}

} // extern "C"
