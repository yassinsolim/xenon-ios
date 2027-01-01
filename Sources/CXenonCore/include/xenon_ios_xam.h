// C interface between a recompiled title's XAM imports and the iOS / macOS host.
//
// A XenonRecomp port calls these from its hooks:
//
//     PPC_FUNC(__imp__XamInputGetState) {
//         ctx.r3.u64 = xenon_xam_guest_input_get_state(xenon_xam_shared(), ctx.r3.u32, base + ctx.r5.u32);
//     }
//
// Functions named guest_ take pointers into guest memory, where everything is big-endian. Results are the Win32 codes
// the console returns. All functions may be called from any thread.
#ifndef XENON_IOS_XAM_H
#define XENON_IOS_XAM_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "xenon_ios_core.h"

#ifdef __cplusplus
extern "C" {
#endif

enum {
    XENON_ERROR_SUCCESS = 0,
    XENON_ERROR_FILE_NOT_FOUND = 2,
    XENON_ERROR_PATH_NOT_FOUND = 3,
    XENON_ERROR_ACCESS_DENIED = 5,
    XENON_ERROR_INVALID_PARAMETER = 87,
    XENON_ERROR_INSUFFICIENT_BUFFER = 122,
    XENON_ERROR_BAD_PATHNAME = 161,
    XENON_ERROR_ALREADY_EXISTS = 183,
    XENON_ERROR_DEVICE_NOT_CONNECTED = 1167
};

typedef struct xenon_xam xenon_xam;

xenon_xam *xenon_xam_create(void);
void xenon_xam_destroy(xenon_xam *xam);
// The one the launcher and the port's hooks use. Lives as long as the process.
xenon_xam *xenon_xam_shared(void);

// ---- XInput ----

enum { XENON_USER_COUNT = 4 };

enum {
    XENON_GAMEPAD_DPAD_UP = 0x0001,
    XENON_GAMEPAD_DPAD_DOWN = 0x0002,
    XENON_GAMEPAD_DPAD_LEFT = 0x0004,
    XENON_GAMEPAD_DPAD_RIGHT = 0x0008,
    XENON_GAMEPAD_START = 0x0010,
    XENON_GAMEPAD_BACK = 0x0020,
    XENON_GAMEPAD_LEFT_THUMB = 0x0040,
    XENON_GAMEPAD_RIGHT_THUMB = 0x0080,
    XENON_GAMEPAD_LEFT_SHOULDER = 0x0100,
    XENON_GAMEPAD_RIGHT_SHOULDER = 0x0200,
    XENON_GAMEPAD_GUIDE = 0x0400,
    XENON_GAMEPAD_A = 0x1000,
    XENON_GAMEPAD_B = 0x2000,
    XENON_GAMEPAD_X = 0x4000,
    XENON_GAMEPAD_Y = 0x8000
};

typedef struct xenon_gamepad {
    uint16_t buttons;
    uint8_t left_trigger;
    uint8_t right_trigger;
    int16_t thumb_lx;
    int16_t thumb_ly;
    int16_t thumb_rx;
    int16_t thumb_ry;
} xenon_gamepad;

typedef struct xenon_input_state {
    uint32_t packet_number; // changes when the gamepad does
    xenon_gamepad gamepad;
} xenon_input_state;

typedef struct xenon_vibration {
    uint16_t left_motor;  // heavy, low frequency
    uint16_t right_motor; // light, high frequency
} xenon_vibration;

// For the host. Connects the user's controller if it was not. NULL disconnects it and stops its motors.
uint32_t xenon_xam_set_gamepad(xenon_xam *xam, uint32_t user, const xenon_gamepad *gamepad);
uint32_t xenon_xam_get_vibration(xenon_xam *xam, uint32_t user, xenon_vibration *out);

// For the title: XInputGetState and XInputSetState.
uint32_t xenon_xam_input_get_state(xenon_xam *xam, uint32_t user, xenon_input_state *out);
uint32_t xenon_xam_input_set_state(xenon_xam *xam, uint32_t user, const xenon_vibration *vibration);
uint32_t xenon_xam_guest_input_get_state(xenon_xam *xam, uint32_t user, void *guest_state);              // 16 bytes
uint32_t xenon_xam_guest_input_set_state(xenon_xam *xam, uint32_t user, const void *guest_vibration);    // 4 bytes

// What the motors do with a vibration: a curve that makes weak values noticeable, and the time they take to spin up
// and down.
typedef struct xenon_rumble {
    float low;  // 0 to 1
    float high; // 0 to 1
} xenon_rumble;

float xenon_rumble_curve(uint16_t motor);
// `current` after `seconds` of `vibration`. `intensity` is the player's setting, 0 to 1.
xenon_rumble xenon_rumble_step(xenon_rumble current, xenon_vibration vibration, float intensity, float seconds);

// ---- achievements ----

typedef struct xenon_achievement {
    uint32_t id;
    uint32_t gamerscore;
    char name[97];
    char description[289];
} xenon_achievement;

// What the title's own files say about an achievement. Unlocks of others still count, with a generic name and 0 G.
// Texts that do not fit are cut between characters.
uint32_t xenon_xam_register_achievement(xenon_xam *xam, uint32_t id, uint32_t gamerscore, const char *name,
                                        const char *description);
// Marks achievements of an earlier session as unlocked, without a toast.
uint32_t xenon_xam_restore_achievements(xenon_xam *xam, const uint32_t *ids, uint32_t count);
// XamUserWriteAchievements. One that is unlocked already is not an error and makes no toast.
uint32_t xenon_xam_write_achievements(xenon_xam *xam, uint32_t user, const uint32_t *ids, uint32_t count);
// An array of XUSER_ACHIEVEMENT: user index and achievement ID, 8 bytes each.
uint32_t xenon_xam_guest_write_achievements(xenon_xam *xam, const void *guest_achievements, uint32_t count);
bool xenon_xam_is_achievement_unlocked(xenon_xam *xam, uint32_t id);
// Takes the oldest toast that was not shown yet. False if there is none.
bool xenon_xam_next_toast(xenon_xam *xam, xenon_achievement *out);
// Forgets everything about achievements, mounts and a lobby to join: for the next title.
void xenon_xam_reset_title(xenon_xam *xam);

// ---- joining a lobby ----

// A lobby the player chose in the launcher. Exactly one of the last two is not empty; it is what the title's network
// code joins with.
typedef struct xenon_join {
    uint32_t network_version;
    char lobby_code[16];
    char join_token[129];
    char xsession_info[129];
} xenon_join;

// For the host, after xenon_xam_reset_title.
uint32_t xenon_xam_set_join(xenon_xam *xam, const xenon_join *join);
// For the port, when its network code is ready. False if the player did not choose a lobby, or it was taken already.
bool xenon_xam_take_join(xenon_xam *xam, xenon_join *out);

// ---- content and paths ----

enum {
    XENON_CONTENT_CREATE_NEW = 1,
    XENON_CONTENT_CREATE_ALWAYS = 2,
    XENON_CONTENT_OPEN_EXISTING = 3,
    XENON_CONTENT_OPEN_ALWAYS = 4,
    XENON_CONTENT_TRUNCATE_EXISTING = 5
};

typedef struct xenon_content {
    uint32_t title_id;
    uint32_t content_type;
    const char *file_name;
} xenon_content;

// The directory for saves and other content: the app's Documents directory on iOS, so that the Files app shows it.
uint32_t xenon_xam_set_content_root(xenon_xam *xam, const char *utf8_directory);
// Makes `root`, for example "game" or "D", stand for a host directory.
uint32_t xenon_xam_mount(xenon_xam *xam, const char *root, const char *utf8_directory);
uint32_t xenon_xam_unmount(xenon_xam *xam, const char *root);
// XamContentCreate: <content root>/Content/<title>/<type>/<file name>, mounted as `root`.
uint32_t xenon_xam_content_create(xenon_xam *xam, const char *root, const xenon_content *content,
                                  uint32_t disposition);
uint32_t xenon_xam_content_delete(xenon_xam *xam, const xenon_content *content);
// "save:\slot1\data.bin" to a host path. The file need not exist. Names that exist are found in any case, as on the
// console; a path that would leave its mount is refused.
uint32_t xenon_xam_resolve_path(xenon_xam *xam, const char *guest_path, char *buffer, size_t size);

typedef struct xenon_unpack_info {
    uint32_t files;
    uint32_t directories;
    uint64_t bytes;
} xenon_unpack_info;

// Unpacks an STFS package: downloadable content, a title update, an arcade title. Unpacked to
// <content root>/Content/<title>/<type>/<file name>, a title finds it with xenon_xam_content_create. The directory must
// not exist, and does not after an error either: the whole package is checked before anything is written. Refuses
// packages with more than `max_bytes` in them, with chains of blocks that do not end, and with names that lead out of
// the directory. Does not check hashes or the signature.
xenon_package_result xenon_package_unpack_file(const char *utf8_path, const char *utf8_directory, uint64_t max_bytes,
                                               xenon_unpack_info *out);

// ---- frame pacing ----

typedef struct xenon_pacer xenon_pacer;

xenon_pacer *xenon_pacer_create(uint32_t hz);
void xenon_pacer_destroy(xenon_pacer *pacer);
// 10 to 240.
void xenon_pacer_set_rate(xenon_pacer *pacer, uint32_t hz);
uint32_t xenon_pacer_rate(const xenon_pacer *pacer);
// Call it where the title swaps. Sleeps, never spins, until the frame is due and returns the nanoseconds it slept.
// `interval` is the number of periods per frame, as in D3DPRESENT_INTERVAL_TWO; 0 does not wait.
uint64_t xenon_pacer_swap_wait(xenon_pacer *pacer, uint32_t interval);
// The decision without the sleep: when a frame that is ready at `now_ns` is due.
uint64_t xenon_pacer_next_deadline(xenon_pacer *pacer, uint64_t now_ns, uint32_t interval);

#ifdef __cplusplus
}
#endif

#endif
