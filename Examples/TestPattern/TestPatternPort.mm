// The smallest port: no game, only a picture that answers to the controller. Shows what a recompiled title does
// between `run` and `request_stop`.
#import <Metal/Metal.h>

#include "xenon_ios_port.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <vector>

namespace {

constexpr uint32_t title_id = 0x54504154;
constexpr uint32_t first_press = 1;
constexpr NSUInteger width = 320;
constexpr NSUInteger height = 180;

std::atomic<bool> stopping;

int run(const xenon_port_launch *launch, void *) {
    stopping = false;
    xenon_xam_register_achievement(launch->xam, first_press, 10, "First Press", "Press A.");

    id<MTLDevice> device = (__bridge id<MTLDevice>)launch->metal_device;
    MTLTextureDescriptor *descriptor =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                           width:width
                                                          height:height
                                                       mipmapped:NO];
    descriptor.usage = MTLTextureUsageShaderRead;
    // One is shown, one waits, and the rest may still be read by the GPU.
    std::array<id<MTLTexture>, 5> textures;
    for (auto &texture : textures) {
        texture = [device newTextureWithDescriptor:descriptor];
        if (texture == nil) {
            return 1;
        }
    }

    std::vector<uint32_t> pixels(width * height);
    float x = width / 2.0f;
    float y = height / 2.0f;
    for (uint32_t frame = 0; !stopping; ++frame) {
        @autoreleasepool {
            xenon_input_state input{};
            xenon_xam_input_get_state(launch->xam, 0, &input);
            const bool a = (input.gamepad.buttons & XENON_GAMEPAD_A) != 0;
            if (a) {
                xenon_xam_write_achievements(launch->xam, 0, &first_press, 1);
            }
            const xenon_vibration vibration{static_cast<uint16_t>(input.gamepad.left_trigger * 257),
                                            static_cast<uint16_t>(input.gamepad.right_trigger * 257)};
            xenon_xam_input_set_state(launch->xam, 0, &vibration);
            x = std::min(std::max(x + input.gamepad.thumb_lx / 8192.0f, 12.0f), width - 12.0f);
            y = std::min(std::max(y - input.gamepad.thumb_ly / 8192.0f, 12.0f), height - 12.0f);

            for (NSUInteger row = 0; row < height; ++row) {
                for (NSUInteger column = 0; column < width; ++column) {
                    const uint32_t wave = (column + row + frame) % 64 < 32 ? 12 : 0;
                    const uint32_t light = 24 + static_cast<uint32_t>(row * 48 / height) + wave;
                    uint32_t color = 0xFF000000 | light / 3 << 16 | light << 8 | light / 2;
                    if (std::abs(column - x) < 12 && std::abs(row - y) < 12) {
                        color = a ? 0xFFFFD040 : 0xFFE8FFF0;
                    }
                    pixels[row * width + column] = color;
                }
            }
            id<MTLTexture> texture = textures[frame % textures.size()];
            [texture replaceRegion:MTLRegionMake2D(0, 0, width, height)
                       mipmapLevel:0
                         withBytes:pixels.data()
                       bytesPerRow:width * sizeof(uint32_t)];
            launch->submit_frame(launch->host, (__bridge void *)texture);
        }
        xenon_pacer_swap_wait(launch->pacer, 1);
    }
    return 0;
}

const bool registered = [] {
    const xenon_port port{XENON_PORT_ABI, title_id, "Test Pattern", 0, run, [](void *) { stopping = true; }, nullptr};
    return xenon_port_register(&port);
}();

} // namespace
