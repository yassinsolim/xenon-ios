// How a recompiled title is added to the launcher.
//
// The port is linked into the app and registers itself before the launcher starts, for example from a C++ constructor:
//
//     static const bool registered = [] {
//         xenon_port port = {XENON_PORT_ABI, 0x58455042, "Example Racer", XENON_PORT_OWNS_LAYER, run, stop, nullptr};
//         return xenon_port_register(&port);
//     }();
#ifndef XENON_IOS_PORT_H
#define XENON_IOS_PORT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "xenon_ios_xam.h"

#ifdef __cplusplus
extern "C" {
#endif

enum { XENON_PORT_ABI = 1 };

enum {
    // The port draws to the CAMetalLayer itself: with Metal, or with MoltenVK through VK_EXT_metal_surface. Without
    // this flag it hands finished textures to submit_frame, and the launcher scales and tone-maps them.
    XENON_PORT_OWNS_LAYER = 1
};

typedef struct xenon_port_launch {
    const char *game_path;     // the folder or package the player chose
    const char *content_path;  // for saves; the content root of `xam`
    void *metal_layer;         // CAMetalLayer *, not retained; NULL without XENON_PORT_OWNS_LAYER
    void *metal_device;        // id<MTLDevice>, not retained
    uint32_t render_width;     // what the settings ask for
    uint32_t render_height;
    float horizontal_fov_scale; // more than 1 when the image is wider than 16:9 and the title should show more
    xenon_xam *xam;
    xenon_pacer *pacer;
    // `texture` is an id<MTLTexture> in which the GPU has finished drawing. It is retained until it was shown, or until
    // the next one replaces it. A port that owns the layer passes NULL after presenting, so that the frame is counted.
    void (*submit_frame)(void *host, void *texture);
    void *host;
} xenon_port_launch;

typedef struct xenon_port {
    uint32_t abi; // XENON_PORT_ABI
    uint32_t title_id;
    const char *name;
    uint32_t flags;
    // Called on its own thread with an 8 MiB stack. Returns when the title ends; 0 is success.
    int (*run)(const xenon_port_launch *launch, void *user);
    // Called on the main thread: `run` should return soon.
    void (*request_stop)(void *user);
    void *user;
} xenon_port;

// Copies the structure; `name` has to stay. False if it is not valid or the title has a port already.
bool xenon_port_register(const xenon_port *port);
bool xenon_port_find(uint32_t title_id, xenon_port *out);
size_t xenon_port_count(void);

#ifdef __cplusplus
}
#endif

#endif
