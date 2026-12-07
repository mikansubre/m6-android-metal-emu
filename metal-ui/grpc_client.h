#ifndef GRPC_CLIENT_H
#define GRPC_CLIENT_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint32_t width;
    uint32_t height;
    uint32_t rotation;     // 0=PORTRAIT, 1=LANDSCAPE, 2=REV_PORTRAIT, 3=REV_LANDSCAPE
    uint32_t seq;
    uint64_t timestamp_us;
} EmuFrameInfo;

typedef void (*EmuFrameCallback)(const EmuFrameInfo *info, void *user_data);

typedef struct EmuClient EmuClient;

// Creates client, allocates page-aligned mmap framebuffer file, starts background screenshot stream thread.
EmuClient *emu_client_create(const char *host, int port, const char *mmap_path, size_t mmap_size,
                             EmuFrameCallback on_frame, void *user_data);

// Returns pointer to the shared mmap framebuffer (RGBA8888, page-aligned for Metal bytesNoCopy).
void *emu_client_get_mmap_ptr(EmuClient *client);
size_t emu_client_get_mmap_size(EmuClient *client);

// Sends a single touch point (pressure > 0 presses/moves, pressure == 0 lifts).
void emu_client_send_touch(EmuClient *client, int32_t x, int32_t y, int32_t identifier, int32_t pressure);

// Sends a named W3C/Android key press (e.g. "GoBack", "GoHome", "AppSwitch", "AudioVolumeUp", "AudioVolumeDown").
void emu_client_send_key(EmuClient *client, const char *key_name);

// Sends printable ASCII text.
void emu_client_send_text(EmuClient *client, const char *text);

// Rotates the virtual device via physical ROTATION sensor (0=portrait, 90=landscape, -90=reverse landscape).
void emu_client_set_rotation(EmuClient *client, float z_degrees);

// Stops stream thread, closes connections, unmaps framebuffer.
void emu_client_destroy(EmuClient *client);

#ifdef __cplusplus
}
#endif

#endif // GRPC_CLIENT_H
