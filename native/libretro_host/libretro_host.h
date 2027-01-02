#ifndef HANDHELD_LIBRETRO_HOST_H__
#define HANDHELD_LIBRETRO_HOST_H__

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#define HE_API __declspec(dllexport)
#else
#define HE_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Core lifecycle
HE_API int32_t he_core_load(const char *core_path, const char *system_dir,
                            const char *save_dir);
HE_API void he_core_unload(void);
HE_API int32_t he_core_is_loaded(void);
HE_API const char *he_core_get_name(void);
HE_API const char *he_core_get_version(void);
HE_API const char *he_core_get_extensions(void);
HE_API const char *he_get_last_error(void);

// Game lifecycle
HE_API int32_t he_game_load(const char *rom_path, const char *ips_patch_path);
HE_API void he_game_unload(void);
HE_API void he_game_reset(void);
HE_API void he_run_frame(void);

// Video & Audio access (RGBA8888 converted buffer for direct Flutter rendering)
HE_API const uint8_t *he_video_get_rgba_buffer(void);
HE_API int32_t he_video_get_width(void);
HE_API int32_t he_video_get_height(void);
HE_API double he_get_fps(void);
HE_API double he_get_sample_rate(void);
HE_API int32_t he_audio_pop_samples(int16_t *out_buffer, int32_t max_frames);
HE_API void he_audio_set_paused(int32_t paused);
HE_API void he_audio_set_muted(int32_t muted);
HE_API void he_audio_set_volume(float volume);

// Input state (port 0..3, joypad bitmask of 16 standard Libretro buttons)
HE_API void he_input_set_joypad_mask(int32_t port, uint32_t button_mask);
HE_API void he_input_set_analog(int32_t port, int32_t stick_index,
                                int16_t x, int16_t y);
HE_API void he_input_set_pointer(int16_t x, int16_t y, int32_t pressed);
HE_API void he_input_send_key(int32_t down, uint32_t retro_keycode,
                              uint32_t character);
HE_API void he_input_set_mouse(int16_t dx, int16_t dy, int32_t left,
                               int32_t right, int32_t middle);
HE_API uint32_t he_xinput_poll_mask(int32_t port);
HE_API int32_t he_xinput_poll_state(int32_t port, uint32_t *out_mask, int16_t *out_lx,
                                    int16_t *out_ly, int16_t *out_rx, int16_t *out_ry);
HE_API void he_input_clear_keyboard(void);
HE_API void he_input_set_controller_device(int32_t port, uint32_t device);
HE_API void he_rewind_set_memory_limit_mb(int32_t max_mb);

// Save States (Instant Save / Load)
HE_API int32_t he_state_save_to_file(const char *state_path);
HE_API int32_t he_state_load_from_file(const char *state_path);

// Battery / Memory Card SRAM
HE_API int32_t he_sram_save_to_file(const char *sram_path);
HE_API int32_t he_sram_load_from_file(const char *sram_path);

// Rewind ring buffer
HE_API void he_rewind_configure(int32_t enabled, int32_t max_slots);
HE_API int32_t he_rewind_step_back(void);
HE_API int32_t he_rewind_available_slots(void);

// Cheats
HE_API void he_cheat_reset(void);
HE_API void he_cheat_set(int32_t index, int32_t enabled, const char *code);

// Multi-disc control
HE_API int32_t he_disc_get_count(void);
HE_API int32_t he_disc_get_index(void);
HE_API int32_t he_disc_swap(int32_t new_index);

// Core options
HE_API void he_option_set(const char *key, const char *value);

#ifdef __cplusplus
}
#endif

#endif
