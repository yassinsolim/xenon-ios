#include "xenon_ios_port.h"

#include <algorithm>
#include <mutex>
#include <vector>

namespace {

struct Registry {
    std::mutex mutex;
    std::vector<xenon_port> ports;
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

} // extern "C"
