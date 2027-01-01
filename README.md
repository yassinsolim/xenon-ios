# xenon-ios

[![CI](https://github.com/yassinsolim/xenon-ios/actions/workflows/ci.yml/badge.svg)](https://github.com/yassinsolim/xenon-ios/actions/workflows/ci.yml)

A runtime and launcher for Xbox 360 recompilations on iPhone, iPad and Apple Silicon Macs.

[XenonRecomp](https://github.com/hedge-dev/XenonRecomp) turns a game's code into C++. A port still needs everything around it: a window, a controller, rumble, touch controls, saves, a settings screen. This is that part, for Apple's platforms. Link your port into the app, register one C structure, and it shows up in the library.

**There is no game in here, and nothing from one.** It does not run games by itself: each title needs its own port, and players bring their own files.

![The test pattern port with the touch controls](docs/game.png)

| Library | Touch editor | Settings |
|---|---|---|
| ![Library](docs/library.png) | ![Touch editor](docs/editor.png) | ![Settings](docs/settings.png) |

| Leaderboards | Lobbies | Recent players | Cloud saves |
|---|---|---|---|
| ![Leaderboards](docs/leaderboard.png) | ![Lobbies](docs/lobbies.png) | ![Recent players](docs/players.png) | ![Cloud saves](docs/saves.png) |

The screenshots are from the iOS simulator, with the [test pattern](Examples/TestPattern) that comes with the source and the launcher's demo of [xenon-live](https://github.com/yassinsolim/xenon-live).

## What it has

**For players**

- Library of extracted folders and CON, LIVE or PIRS packages, added with the system's file picker
- Touch controls with three layouts (Default, Compact, 4-Finger Claw); every control can be moved and resized, and they hide while you play with a controller
- Controllers with a radial deadzone, lower sensitivity while aiming, and rumble with both motors
- Gyro aiming, always or only while aiming, with sensitivity and inversion for each axis
- Power modes of 40, 60 and 120 frames per second, lowered when the device gets hot
- Fit, fill and ultrawide, resolution scale, sharpening, a CRT look and HDR
- Movable display of frame rate, 1% low, frame time, heat and memory
- Unpacks add-ons, title updates and arcade titles to where their title looks for them
- Achievement banners
- Gamer card, friends, leaderboards, public lobbies, recent players and encrypted cloud saves through [xenon-live](https://github.com/yassinsolim/xenon-live), with a demo that needs no server

**For ports**

- Xenos texture formats, 2D tiling, endian swaps, block decompression and eDRAM resolves, in C++ and as Metal compute shaders that are tested against each other
- The 4 GB guest address space with big-endian access, on 16 KB pages
- XInput, achievements and XContent behind a plain C interface, with variants that take guest structures
- A frame pacer for the title's swap that sleeps instead of spinning
- A Swift client for xenon-live: friends, achievements, leaderboards, lobbies, recent players and encrypted cloud saves

## Try it

You need Xcode 16.4 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
git clone https://github.com/yassinsolim/xenon-ios.git
cd xenon-ios
brew install xcodegen
xcodegen generate
open XenonLauncher.xcodeproj
```

Run the **TestPattern** scheme. It is a complete port in one file: move the square with the left stick, press A for an achievement, pull the triggers for rumble. To run on a device, choose your team under *Signing & Capabilities*.

The **XenonLauncher** scheme is the launcher without a port. It can build a library, but has nothing to play it with.

## Add a port

Link your recompiled code and runtime into the app target, and register the title before the launcher starts:

```cpp
#include "xenon_ios_port.h"

static int run(const xenon_port_launch *launch, void *user) {
    // launch->game_path is what the player picked. Return when the title ends.
    return my_runtime_main(launch);
}

static void request_stop(void *user) { my_runtime_stop(); }

static const bool registered = [] {
    const xenon_port port{XENON_PORT_ABI, 0x58455042, "Example Racer",
                          0, run, request_stop, nullptr};
    return xenon_port_register(&port);
}();
```

There are two ways to get a picture on the screen:

- **Hand over textures.** Render with `launch->metal_device` and pass each finished texture to `launch->submit_frame`. The launcher scales, sharpens and tone-maps it.
- **Own the layer.** Set `XENON_PORT_OWNS_LAYER` and draw to `launch->metal_layer` yourself. This is the way for MoltenVK: give the layer to `vkCreateMetalSurfaceEXT`. Call `submit_frame` with `NULL` after presenting, so that the frame is counted. Scaling and sharpening are then yours too. MoltenVK itself is not included.

### Hook the console's functions

In a XenonRecomp port, the import hooks take their arguments from the PPC registers. The `xenon_xam_guest_*` functions read and write the big-endian structures of the guest:

```cpp
PPC_FUNC(__imp__XamInputGetState) {
    ctx.r3.u64 = xenon_xam_guest_input_get_state(xenon_xam_shared(), ctx.r3.u32, base + ctx.r5.u32);
}
```

| You need | Use |
|---|---|
| Controller and rumble | `xenon_xam_guest_input_get_state`, `xenon_xam_guest_input_set_state` |
| Achievements | `xenon_xam_register_achievement`, `xenon_xam_guest_write_achievements` |
| Saves and DLC | `xenon_xam_content_create`, `xenon_xam_resolve_path` |
| Files of a package | `xenon_package_unpack_file` |
| The lobby the player chose | `xenon_xam_take_join` |
| Names for the title's leaderboards | `xenon_leaderboard_register` |
| The swap | `xenon_pacer_swap_wait(launch->pacer, interval)` |
| Textures on the CPU | `xenon_format_from_d3d`, `xenon_untile_2d` |
| Textures on the GPU | `XenosCompute` in Swift, or the kernels in [XenosMetal.metal](Shaders/XenosMetal.metal) |

The headers in [`Sources/CXenonCore/include`](Sources/CXenonCore/include) document each of them.

### Use only a part

It is a Swift package. Take `CXenonCore` for the C++ core alone, `XenonIOS` for the renderer, input and xenon-live client, or `XenonLauncherUI` for all of it. The core also builds with CMake, on Linux and Windows too.

## Xbox Live features

They are off until the player enters the address of a [xenon-live](https://github.com/yassinsolim/xenon-live) server in the launcher. There is no default server. Nobody makes an account: the device creates a P-256 key and signs in with it. Cloud saves are encrypted on the device before they are sent.

Saves are only uploaded and downloaded when the player says so, and the launcher asks before it replaces one that is newer. Each holds up to 2 MB.

**Look at a demo** on the same screen shows everything with invented players. It is a server in memory, so nothing leaves the device.

## Limits

- No commercial title has been run with this yet. What is tested is the test pattern, in the simulator and not on a device.
- Unpacking checks the structure of a package, but not its hashes or signature. SVOD packages (games on demand) are recognized and not unpacked.
- To join a lobby from the launcher, a port has to take it with `xenon_xam_take_join` and connect by itself.
- The server does not list its leaderboards. The launcher offers those the port names, or an ID the player types.
- Only 2D tiling is implemented, without packed mip tails. 3D textures need more.
- The pause menu does not pause the title; only the title knows how to do that.
- The guest memory reserves 4 GB of addresses. On a device that may need the Extended Virtual Addressing capability, and large titles the Increased Memory Limit one.
- Ports have to be compiled ahead of time. iOS does not allow an app to generate code while it runs.

## Test

```sh
swift test                                                   # Swift, C++ and the shaders, on a Mac
cmake -B build -DXENON_SANITIZE=ON && cmake --build build && ctest --test-dir build   # the core, anywhere
```

CI also compiles the shaders with warnings as errors, builds the app for iOS and macOS, and plays the test pattern and opens every screen of the demo in the simulator.

## License

[MIT](LICENSE). Xbox 360 is a trademark of Microsoft, which has nothing to do with this project.
