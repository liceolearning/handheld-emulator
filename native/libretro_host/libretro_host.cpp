#include "libretro_host.h"
#include "libretro.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <deque>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <mmsystem.h>
#include <filesystem>
typedef HMODULE he_dl_handle;
#else
#include <dlfcn.h>
typedef void *he_dl_handle;
#endif

#ifdef __ANDROID__
#include <SLES/OpenSLES.h>
#include <SLES/OpenSLES_Android.h>
#endif

namespace {

#ifdef _WIN32
std::wstring utf8_to_wide(const char *utf8) {
  if (!utf8 || !utf8[0]) return std::wstring();
  const int needed = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
  if (needed <= 1) return std::wstring();
  std::wstring out(static_cast<size_t>(needed - 1), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8, -1, out.data(), needed);
  return out;
}

std::string utf8_to_core_path(const char *utf8) {
  if (!utf8 || !utf8[0]) return std::string();
  bool has_non_ascii = false;
  for (const unsigned char *p = reinterpret_cast<const unsigned char *>(utf8); *p; ++p) {
    if (*p >= 0x80) {
      has_non_ascii = true;
      break;
    }
  }
  if (!has_non_ascii) return std::string(utf8);
  const std::wstring wide = utf8_to_wide(utf8);
  if (wide.empty()) return std::string(utf8);
  // Prefer 8.3 ASCII short path if NTFS generated one, otherwise convert to active ANSI codepage
  // so C-based Libretro cores using fopen() on Traditional Chinese Windows (CP950) can open files.
  wchar_t short_buf[4096];
  const DWORD short_len = GetShortPathNameW(wide.c_str(), short_buf, 4096);
  const std::wstring &chosen = (short_len > 0 && short_len < 4096) ? std::wstring(short_buf, short_len) : wide;
  // If the active ANSI codepage cannot represent a character it would be silently replaced
  // by '?', producing a wrong path. Detect that and keep the original UTF-8 instead.
  BOOL used_default = FALSE;
  const int ansi_len = WideCharToMultiByte(CP_ACP, 0, chosen.c_str(), -1, nullptr, 0, nullptr, &used_default);
  if (ansi_len <= 1 || used_default) return std::string(utf8);
  std::string ansi(static_cast<size_t>(ansi_len - 1), '\0');
  used_default = FALSE;
  WideCharToMultiByte(CP_ACP, 0, chosen.c_str(), -1, ansi.data(), ansi_len, nullptr, &used_default);
  if (used_default) return std::string(utf8);
  return ansi;
}

std::ifstream open_utf8_ifstream(const char *utf8_path, std::ios::openmode mode) {
  return std::ifstream(std::filesystem::path(utf8_to_wide(utf8_path)), mode);
}

std::ofstream open_utf8_ofstream(const char *utf8_path, std::ios::openmode mode) {
  return std::ofstream(std::filesystem::path(utf8_to_wide(utf8_path)), mode);
}
#else
std::string utf8_to_core_path(const char *utf8) {
  return utf8 ? std::string(utf8) : std::string();
}

std::ifstream open_utf8_ifstream(const char *utf8_path, std::ios::openmode mode) {
  return std::ifstream(utf8_path, mode);
}

std::ofstream open_utf8_ofstream(const char *utf8_path, std::ios::openmode mode) {
  return std::ofstream(utf8_path, mode);
}
#endif

// Low-latency native audio output (48 kHz Stereo Int16 PCM)
// - Android: OpenSL ES (API 24..36 compatible, zero JNI overhead)
// - Windows: WinMM waveOut (built into Windows 11)
class NativeAudioEngine {
 public:
  static constexpr double kOutSampleRate = 48000.0;
  static constexpr size_t kBufferFrames = 512;       // ~10.67 ms per hardware buffer
  static constexpr size_t kNumBuffers = 3;           // ~32 ms total hardware queue
  static constexpr size_t kRingCapacitySamples = 48000 * 2 / 4;  // 250 ms max stereo samples

  NativeAudioEngine() : ring_(kRingCapacitySamples, 0) {}
  ~NativeAudioEngine() { stop(); }

  void setSourceSampleRate(double hz) {
    std::lock_guard<std::mutex> lk(mtx_);
    src_rate_ = (hz >= 8000.0 && hz <= 192000.0) ? hz : 44100.0;
  }

  void setPaused(bool p) { paused_.store(p, std::memory_order_relaxed); }
  void setMuted(bool m) { muted_.store(m, std::memory_order_relaxed); }
  void setVolume(float v) {
    if (v < 0.0f) v = 0.0f;
    if (v > 1.0f) v = 1.0f;
    volume_.store(v, std::memory_order_relaxed);
  }

  void clearBuffer() {
    std::lock_guard<std::mutex> lk(mtx_);
    read_pos_ = 0;
    write_pos_ = 0;
    count_ = 0;
    phase_ = 0.0;
    prev_l_ = 0;
    prev_r_ = 0;
  }

  void pushFrames(const int16_t *frames, size_t num_frames) {
    if (!frames || num_frames == 0) return;
    if (paused_.load(std::memory_order_relaxed)) return;

    std::lock_guard<std::mutex> lk(mtx_);
    const double step = src_rate_ / kOutSampleRate;
    const float gain = muted_.load(std::memory_order_relaxed)
                           ? 0.0f
                           : volume_.load(std::memory_order_relaxed);

    for (size_t i = 0; i < num_frames; ++i) {
      const int16_t cur_l = frames[i * 2];
      const int16_t cur_r = frames[i * 2 + 1];

      while (phase_ < 1.0) {
        const double t = phase_;
        const double inv = 1.0 - t;
        int32_t out_l = static_cast<int32_t>(std::lround((prev_l_ * inv + cur_l * t) * gain));
        int32_t out_r = static_cast<int32_t>(std::lround((prev_r_ * inv + cur_r * t) * gain));
        if (out_l > 32767) out_l = 32767;
        if (out_l < -32768) out_l = -32768;
        if (out_r > 32767) out_r = 32767;
        if (out_r < -32768) out_r = -32768;

        // If ring buffer is over 75% full (e.g. fast-forward 2x/4x), trim excess oldest frames
        if (count_ + 2 > kRingCapacitySamples) {
          const size_t drop = (kRingCapacitySamples / 4) & ~static_cast<size_t>(1);
          read_pos_ = (read_pos_ + drop) % kRingCapacitySamples;
          count_ = (count_ > drop) ? (count_ - drop) : 0;
        }
        ring_[write_pos_] = static_cast<int16_t>(out_l);
        write_pos_ = (write_pos_ + 1) % kRingCapacitySamples;
        ring_[write_pos_] = static_cast<int16_t>(out_r);
        write_pos_ = (write_pos_ + 1) % kRingCapacitySamples;
        count_ += 2;

        phase_ += step;
      }
      phase_ -= 1.0;
      prev_l_ = cur_l;
      prev_r_ = cur_r;
    }
  }

  void pullSamples(int16_t *dst, size_t num_samples) {
    if (!dst || num_samples == 0) return;
    if (paused_.load(std::memory_order_relaxed) || muted_.load(std::memory_order_relaxed)) {
      std::memset(dst, 0, num_samples * sizeof(int16_t));
      return;
    }
    std::lock_guard<std::mutex> lk(mtx_);
    const size_t avail = std::min(count_, num_samples);
    for (size_t i = 0; i < avail; ++i) {
      dst[i] = ring_[read_pos_];
      read_pos_ = (read_pos_ + 1) % kRingCapacitySamples;
    }
    count_ -= avail;
    if (avail < num_samples) {
      std::memset(dst + avail, 0, (num_samples - avail) * sizeof(int16_t));
    }
  }

  void start(double source_sample_rate) {
    setSourceSampleRate(source_sample_rate);
    clearBuffer();
    paused_.store(false, std::memory_order_relaxed);
    if (started_.load(std::memory_order_acquire)) return;

#ifdef __ANDROID__
    if (slCreateEngine(&engine_obj_, 0, nullptr, 0, nullptr, nullptr) != SL_RESULT_SUCCESS) {
      return;
    }
    if ((*engine_obj_)->Realize(engine_obj_, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS) {
      stop();
      return;
    }
    if ((*engine_obj_)->GetInterface(engine_obj_, SL_IID_ENGINE, &engine_itf_) !=
        SL_RESULT_SUCCESS) {
      stop();
      return;
    }
    if ((*engine_itf_)->CreateOutputMix(engine_itf_, &mix_obj_, 0, nullptr, nullptr) !=
        SL_RESULT_SUCCESS) {
      stop();
      return;
    }
    if ((*mix_obj_)->Realize(mix_obj_, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS) {
      stop();
      return;
    }

    SLDataLocator_AndroidSimpleBufferQueue loc_bq = {
        SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE,
        static_cast<SLuint32>(kNumBuffers)};
    SLDataFormat_PCM fmt_pcm = {
        SL_DATAFORMAT_PCM,
        2,
        SL_SAMPLINGRATE_48,
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_PCMSAMPLEFORMAT_FIXED_16,
        SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
        SL_BYTEORDER_LITTLEENDIAN};
    SLDataSource audio_src = {&loc_bq, &fmt_pcm};

    SLDataLocator_OutputMix loc_outmix = {SL_DATALOCATOR_OUTPUTMIX, mix_obj_};
    SLDataSink audio_sink = {&loc_outmix, nullptr};

    const SLInterfaceID ids[2] = {SL_IID_BUFFERQUEUE, SL_IID_ANDROIDCONFIGURATION};
    const SLboolean req[2] = {SL_BOOLEAN_TRUE, SL_BOOLEAN_FALSE};
    if ((*engine_itf_)->CreateAudioPlayer(engine_itf_, &player_obj_, &audio_src, &audio_sink, 2,
                                          ids, req) != SL_RESULT_SUCCESS) {
      stop();
      return;
    }

    SLAndroidConfigurationItf config_itf = nullptr;
    if ((*player_obj_)->GetInterface(player_obj_, SL_IID_ANDROIDCONFIGURATION, &config_itf) ==
            SL_RESULT_SUCCESS &&
        config_itf != nullptr) {
      SLint32 stream_type = SL_ANDROID_STREAM_MEDIA;
      (*config_itf)->SetConfiguration(config_itf, SL_ANDROID_KEY_STREAM_TYPE, &stream_type,
                                      sizeof(SLint32));
    }

    if ((*player_obj_)->Realize(player_obj_, SL_BOOLEAN_FALSE) != SL_RESULT_SUCCESS) {
      stop();
      return;
    }
    if ((*player_obj_)->GetInterface(player_obj_, SL_IID_PLAY, &play_itf_) != SL_RESULT_SUCCESS ||
        (*player_obj_)->GetInterface(player_obj_, SL_IID_BUFFERQUEUE, &bq_itf_) !=
            SL_RESULT_SUCCESS) {
      stop();
      return;
    }
    if ((*bq_itf_)->RegisterCallback(bq_itf_, &NativeAudioEngine::openslCallback, this) !=
        SL_RESULT_SUCCESS) {
      stop();
      return;
    }

    started_.store(true, std::memory_order_release);
    next_buf_idx_ = 0;
    for (size_t i = 0; i < kNumBuffers; ++i) {
      std::memset(hw_bufs_[i], 0, sizeof(hw_bufs_[i]));
      (*bq_itf_)->Enqueue(bq_itf_, hw_bufs_[i], sizeof(hw_bufs_[i]));
    }
    (*play_itf_)->SetPlayState(play_itf_, SL_PLAYSTATE_PLAYING);
#elif defined(_WIN32)
    WAVEFORMATEX wfx{};
    wfx.wFormatTag = WAVE_FORMAT_PCM;
    wfx.nChannels = 2;
    wfx.nSamplesPerSec = static_cast<DWORD>(kOutSampleRate);
    wfx.wBitsPerSample = 16;
    wfx.nBlockAlign = wfx.nChannels * (wfx.wBitsPerSample / 8);
    wfx.nAvgBytesPerSec = wfx.nSamplesPerSec * wfx.nBlockAlign;
    if (waveOutOpen(&wave_out_, WAVE_MAPPER, &wfx, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) {
      wave_out_ = nullptr;
      return;
    }
    started_.store(true, std::memory_order_release);
    win_thread_ = std::thread([this]() {
      WAVEHDR hdrs[kNumBuffers]{};
      for (size_t i = 0; i < kNumBuffers; ++i) {
        std::memset(hw_bufs_[i], 0, sizeof(hw_bufs_[i]));
        hdrs[i].lpData = reinterpret_cast<LPSTR>(hw_bufs_[i]);
        hdrs[i].dwBufferLength = static_cast<DWORD>(sizeof(hw_bufs_[i]));
        waveOutPrepareHeader(wave_out_, &hdrs[i], sizeof(WAVEHDR));
        waveOutWrite(wave_out_, &hdrs[i], sizeof(WAVEHDR));
      }
      while (started_.load(std::memory_order_acquire)) {
        bool queued_any = false;
        for (size_t i = 0; i < kNumBuffers; ++i) {
          if (hdrs[i].dwFlags & WHDR_DONE) {
            pullSamples(hw_bufs_[i], kBufferFrames * 2);
            waveOutWrite(wave_out_, &hdrs[i], sizeof(WAVEHDR));
            queued_any = true;
          }
        }
        if (!queued_any) Sleep(4);
      }
      waveOutReset(wave_out_);
      for (size_t i = 0; i < kNumBuffers; ++i) {
        waveOutUnprepareHeader(wave_out_, &hdrs[i], sizeof(WAVEHDR));
      }
    });
#else
    started_.store(true, std::memory_order_release);
#endif
  }

  void stop() {
    started_.store(false, std::memory_order_release);
#ifdef __ANDROID__
    if (play_itf_) {
      (*play_itf_)->SetPlayState(play_itf_, SL_PLAYSTATE_STOPPED);
    }
    if (bq_itf_) {
      (*bq_itf_)->Clear(bq_itf_);
    }
    if (player_obj_) {
      (*player_obj_)->Destroy(player_obj_);
      player_obj_ = nullptr;
      play_itf_ = nullptr;
      bq_itf_ = nullptr;
    }
    if (mix_obj_) {
      (*mix_obj_)->Destroy(mix_obj_);
      mix_obj_ = nullptr;
    }
    if (engine_obj_) {
      (*engine_obj_)->Destroy(engine_obj_);
      engine_obj_ = nullptr;
      engine_itf_ = nullptr;
    }
#elif defined(_WIN32)
    if (win_thread_.joinable()) {
      win_thread_.join();
    }
    if (wave_out_) {
      waveOutClose(wave_out_);
      wave_out_ = nullptr;
    }
#endif
    clearBuffer();
  }

 private:
#ifdef __ANDROID__
  static void openslCallback(SLAndroidSimpleBufferQueueItf bq, void *ctx) {
    auto *self = static_cast<NativeAudioEngine *>(ctx);
    if (!self || !self->started_.load(std::memory_order_acquire)) return;
    const size_t idx = self->next_buf_idx_;
    self->next_buf_idx_ = (self->next_buf_idx_ + 1) % kNumBuffers;
    self->pullSamples(self->hw_bufs_[idx], kBufferFrames * 2);
    (*bq)->Enqueue(bq, self->hw_bufs_[idx], sizeof(self->hw_bufs_[idx]));
  }

  SLObjectItf engine_obj_ = nullptr;
  SLEngineItf engine_itf_ = nullptr;
  SLObjectItf mix_obj_ = nullptr;
  SLObjectItf player_obj_ = nullptr;
  SLPlayItf play_itf_ = nullptr;
  SLAndroidSimpleBufferQueueItf bq_itf_ = nullptr;
  size_t next_buf_idx_ = 0;
#elif defined(_WIN32)
  HWAVEOUT wave_out_ = nullptr;
  std::thread win_thread_;
#endif

  int16_t hw_bufs_[kNumBuffers][kBufferFrames * 2]{};
  std::mutex mtx_;
  std::vector<int16_t> ring_;
  size_t read_pos_ = 0;
  size_t write_pos_ = 0;
  size_t count_ = 0;
  double src_rate_ = 44100.0;
  double phase_ = 0.0;
  int16_t prev_l_ = 0;
  int16_t prev_r_ = 0;

  std::atomic<bool> started_{false};
  std::atomic<bool> paused_{false};
  std::atomic<bool> muted_{false};
  std::atomic<float> volume_{1.0f};
};

using fn_retro_init = void (*)(void);
using fn_retro_deinit = void (*)(void);
using fn_retro_api_version = unsigned (*)(void);
using fn_retro_get_system_info = void (*)(struct retro_system_info *);
using fn_retro_get_system_av_info = void (*)(struct retro_system_av_info *);
using fn_retro_set_environment = void (*)(retro_environment_t);
using fn_retro_set_video_refresh = void (*)(retro_video_refresh_t);
using fn_retro_set_audio_sample = void (*)(retro_audio_sample_t);
using fn_retro_set_audio_sample_batch = void (*)(retro_audio_sample_batch_t);
using fn_retro_set_input_poll = void (*)(retro_input_poll_t);
using fn_retro_set_input_state = void (*)(retro_input_state_t);
using fn_retro_set_controller_port_device = void (*)(unsigned, unsigned);
using fn_retro_reset = void (*)(void);
using fn_retro_run = void (*)(void);
using fn_retro_serialize_size = size_t (*)(void);
using fn_retro_serialize = bool (*)(void *, size_t);
using fn_retro_unserialize = bool (*)(const void *, size_t);
using fn_retro_cheat_reset = void (*)(void);
using fn_retro_cheat_set = void (*)(unsigned, bool, const char *);
using fn_retro_load_game = bool (*)(const struct retro_game_info *);
using fn_retro_unload_game = void (*)(void);
using fn_retro_get_memory_data = void *(*)(unsigned);
using fn_retro_get_memory_size = size_t (*)(unsigned);

struct HostState {
  std::mutex mtx;
  he_dl_handle lib = nullptr;
  bool core_loaded = false;
  bool game_loaded = false;

  std::string system_dir;
  std::string save_dir;
  std::string core_path;
  std::string core_name;
  std::string core_version;
  std::string core_extensions;
  std::string last_error;

  retro_system_info sys_info{};
  retro_system_av_info av_info{};
  retro_pixel_format pixel_format = RETRO_PIXEL_FORMAT_0RGB1555;
  retro_disk_control_callback disk_cb{};
  bool has_disk_cb = false;
  retro_keyboard_event_t keyboard_cb = nullptr;
  retro_frame_time_callback frame_time_cb{};
  bool has_frame_time_cb = false;
  bool support_no_game = false;
  bool requested_hw_render = false;
  unsigned rotation = 0;

  // Function pointers
  fn_retro_init retro_init = nullptr;
  fn_retro_deinit retro_deinit = nullptr;
  fn_retro_api_version retro_api_version = nullptr;
  fn_retro_get_system_info retro_get_system_info = nullptr;
  fn_retro_get_system_av_info retro_get_system_av_info = nullptr;
  fn_retro_set_environment retro_set_environment = nullptr;
  fn_retro_set_video_refresh retro_set_video_refresh = nullptr;
  fn_retro_set_audio_sample retro_set_audio_sample = nullptr;
  fn_retro_set_audio_sample_batch retro_set_audio_sample_batch = nullptr;
  fn_retro_set_input_poll retro_set_input_poll = nullptr;
  fn_retro_set_input_state retro_set_input_state = nullptr;
  fn_retro_set_controller_port_device retro_set_controller_port_device = nullptr;
  fn_retro_reset retro_reset = nullptr;
  fn_retro_run retro_run = nullptr;
  fn_retro_serialize_size retro_serialize_size = nullptr;
  fn_retro_serialize retro_serialize = nullptr;
  fn_retro_unserialize retro_unserialize = nullptr;
  fn_retro_cheat_reset retro_cheat_reset = nullptr;
  fn_retro_cheat_set retro_cheat_set = nullptr;
  fn_retro_load_game retro_load_game = nullptr;
  fn_retro_unload_game retro_unload_game = nullptr;
  fn_retro_get_memory_data retro_get_memory_data = nullptr;
  fn_retro_get_memory_size retro_get_memory_size = nullptr;

  // Video RGBA8888 output
  std::vector<uint8_t> rgba_frame;
  int32_t frame_width = 0;
  int32_t frame_height = 0;

  // Audio playback engine + staging buffer for single-sample cores
  NativeAudioEngine audio_engine;
  std::vector<int16_t> audio_staging;
  std::deque<int16_t> audio_fifo;
  static constexpr size_t kMaxAudioSamples = 48000 * 2;

  // Input state
  uint32_t joypad_mask[4] = {0, 0, 0, 0};
  int16_t analog[4][2][2] = {};
  int16_t pointer_x = 0;
  int16_t pointer_y = 0;
  int32_t pointer_pressed = 0;
  struct QueuedKeyEvent {
    bool down;
    uint32_t keycode;
    uint32_t character;
    uint16_t modifiers;
  };
  struct RepressState {
    bool pending = false;
    uint32_t character = 0;
    bool released = false;
  };
  std::unordered_map<uint32_t, bool> key_down;
  std::deque<QueuedKeyEvent> key_event_queue;
  std::unordered_map<uint32_t, int32_t> key_hold_frames;
  std::unordered_map<uint32_t, bool> key_release_pending;
  std::unordered_map<uint32_t, RepressState> key_repress_pending;
  int16_t mouse_dx = 0;
  int16_t mouse_dy = 0;
  int32_t mouse_left = 0;
  int32_t mouse_right = 0;
  int32_t mouse_middle = 0;

  // Core options (user overrides + parsed core defaults)
  std::unordered_map<std::string, std::string> options;
  std::unordered_map<std::string, std::string> default_options;
  bool options_updated = false;

  // Rewind ring buffer
  bool rewind_enabled = false;
  int32_t rewind_max_slots = 120;
  int32_t rewind_frame_counter = 0;
  std::deque<std::vector<uint8_t>> rewind_ring;
  // Total-memory budget for the rewind ring (snapshots can be up to 16 MiB each).
#ifdef __ANDROID__
  size_t rewind_max_bytes = 64u * 1024u * 1024u;
#else
  size_t rewind_max_bytes = 128u * 1024u * 1024u;
#endif
  size_t rewind_total_bytes = 0;
  bool colon_synthesized_shift = false;

  // ROM memory buffer (retained if core does not require fullpath)
  std::vector<uint8_t> rom_buffer;
};

HostState g_host;

void rewind_clear_locked() {
  g_host.rewind_ring.clear();
  g_host.rewind_total_bytes = 0;
}

void rewind_evict_locked() {
  while (!g_host.rewind_ring.empty() &&
         (static_cast<int32_t>(g_host.rewind_ring.size()) > g_host.rewind_max_slots ||
          g_host.rewind_total_bytes > g_host.rewind_max_bytes)) {
    g_host.rewind_total_bytes -= std::min(g_host.rewind_total_bytes, g_host.rewind_ring.front().size());
    g_host.rewind_ring.pop_front();
  }
}

void *load_symbol(he_dl_handle lib, const char *name) {
#ifdef _WIN32
  return reinterpret_cast<void *>(GetProcAddress(lib, name));
#else
  return dlsym(lib, name);
#endif
}

// Pure C++ IPS patcher (standard "PATCH" ... "EOF" format)
bool apply_ips_patch(std::vector<uint8_t> &rom, const std::vector<uint8_t> &ips) {
  if (ips.size() < 8 || std::memcmp(ips.data(), "PATCH", 5) != 0) {
    return false;
  }
  size_t pos = 5;
  while (pos + 3 <= ips.size()) {
    if (std::memcmp(ips.data() + pos, "EOF", 3) == 0) {
      return true;  // only an explicit EOF marker makes the patch valid
    }
    uint32_t offset = (static_cast<uint32_t>(ips[pos]) << 16) |
                      (static_cast<uint32_t>(ips[pos + 1]) << 8) |
                      static_cast<uint32_t>(ips[pos + 2]);
    pos += 3;
    if (pos + 2 > ips.size()) return false;
    uint16_t size = (static_cast<uint16_t>(ips[pos]) << 8) | ips[pos + 1];
    pos += 2;
    if (size == 0) {
      // RLE hunk
      if (pos + 3 > ips.size()) return false;
      uint16_t rle_len = (static_cast<uint16_t>(ips[pos]) << 8) | ips[pos + 1];
      uint8_t val = ips[pos + 2];
      pos += 3;
      if (offset + rle_len > rom.size()) rom.resize(offset + rle_len, 0);
      std::memset(rom.data() + offset, val, rle_len);
    } else {
      if (pos + size > ips.size()) return false;
      if (offset + size > rom.size()) rom.resize(offset + size, 0);
      std::memcpy(rom.data() + offset, ips.data() + pos, size);
      pos += size;
    }
  }
  return false;  // ran off the end without an EOF marker: truncated / corrupted patch
}

void core_log_cb(enum retro_log_level /*level*/, const char * /*fmt*/, ...) {
  // Silent in production; prevents null log callback crashes in cores.
}

void parse_v0_variables(const retro_variable *vars) {
  if (!vars) return;
  for (const retro_variable *v = vars; v->key && v->value; ++v) {
    const char *semi = std::strchr(v->value, ';');
    if (!semi) continue;
    const char *start = semi + 1;
    while (*start == ' ' || *start == '\t') ++start;
    const char *pipe = std::strchr(start, '|');
    std::string def = pipe ? std::string(start, static_cast<size_t>(pipe - start))
                           : std::string(start);
    if (!def.empty()) {
      g_host.default_options[v->key] = def;
    }
  }
}

void parse_v1_options(const retro_core_option_definition *defs) {
  if (!defs) return;
  for (const auto *d = defs; d->key; ++d) {
    const char *val = d->default_value;
    if (!val || !val[0]) {
      val = d->values[0].value;
    }
    if (val && val[0]) {
      g_host.default_options[d->key] = val;
    }
  }
}

void parse_v2_options(const retro_core_options_v2 *opts) {
  if (!opts || !opts->definitions) return;
  for (const auto *d = opts->definitions; d->key; ++d) {
    const char *val = d->default_value;
    if (!val || !val[0]) {
      val = d->values[0].value;
    }
    if (val && val[0]) {
      g_host.default_options[d->key] = val;
    }
  }
}

bool env_callback(unsigned cmd, void *data) {
  switch (cmd) {
    case RETRO_ENVIRONMENT_SET_ROTATION:
      if (data) g_host.rotation = *static_cast<unsigned *>(data);
      return true;
    case RETRO_ENVIRONMENT_GET_OVERSCAN:
      if (data) *static_cast<bool *>(data) = false;
      return true;
    case RETRO_ENVIRONMENT_GET_CAN_DUPE:
      if (data) *static_cast<bool *>(data) = true;
      return true;
    case RETRO_ENVIRONMENT_SET_MESSAGE:
    case RETRO_ENVIRONMENT_SET_MESSAGE_EXT:
    case RETRO_ENVIRONMENT_SHUTDOWN:
    case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
    case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
    case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO:
    case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
    case RETRO_ENVIRONMENT_SET_MEMORY_MAPS:
    case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
    case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
      return true;
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT:
      if (data) {
        g_host.pixel_format = *static_cast<retro_pixel_format *>(data);
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
    case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
      if (data) *static_cast<const char **>(data) = g_host.system_dir.c_str();
      return true;
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
      if (data) *static_cast<const char **>(data) = g_host.save_dir.c_str();
      return true;
    case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH:
      if (data) *static_cast<const char **>(data) = g_host.core_path.c_str();
      return true;
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
      if (data) *static_cast<unsigned *>(data) = 2;
      return true;
    case RETRO_ENVIRONMENT_SET_VARIABLES:
      parse_v0_variables(static_cast<const retro_variable *>(data));
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
      parse_v1_options(static_cast<const retro_core_option_definition *>(data));
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
      if (data) {
        const auto *intl = static_cast<const retro_core_options_intl *>(data);
        parse_v1_options(intl->us ? intl->us : intl->local);
      }
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
      parse_v2_options(static_cast<const retro_core_options_v2 *>(data));
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
      if (data) {
        const auto *intl = static_cast<const retro_core_options_v2_intl *>(data);
        parse_v2_options(intl->us ? intl->us : intl->local);
      }
      return true;
    case RETRO_ENVIRONMENT_GET_VARIABLE:
      if (data) {
        auto *var = static_cast<retro_variable *>(data);
        var->value = nullptr;
        if (var->key) {
          auto it = g_host.options.find(var->key);
          if (it != g_host.options.end()) {
            var->value = it->second.c_str();
            return true;
          }
          auto dit = g_host.default_options.find(var->key);
          if (dit != g_host.default_options.end()) {
            var->value = dit->second.c_str();
            return true;
          }
        }
      }
      return false;
    case RETRO_ENVIRONMENT_SET_VARIABLE:
      if (data) {
        auto *var = static_cast<const retro_variable *>(data);
        if (var->key && var->value) {
          g_host.options[var->key] = var->value;
          return true;
        }
      }
      return false;
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
      if (data) {
        *static_cast<bool *>(data) = g_host.options_updated;
        g_host.options_updated = false;
      }
      return true;
    case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
      if (data) g_host.support_no_game = *static_cast<bool *>(data);
      return true;
    case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
      if (data) {
        g_host.frame_time_cb = *static_cast<retro_frame_time_callback *>(data);
        g_host.has_frame_time_cb = (g_host.frame_time_cb.callback != nullptr);
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
      if (data) {
        static_cast<retro_log_callback *>(data)->log = core_log_cb;
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_GET_USERNAME:
      if (data) *static_cast<const char **>(data) = "Player";
      return true;
    case RETRO_ENVIRONMENT_GET_LANGUAGE:
      if (data) *static_cast<unsigned *>(data) = 0;  // English default for core stability
      return true;
    case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
      if (data) *static_cast<unsigned *>(data) = 0;
      return true;
    case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
      return true;
    case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
      if (data) {
        *static_cast<uint64_t *>(data) =
            (1ULL << RETRO_DEVICE_JOYPAD) | (1ULL << RETRO_DEVICE_MOUSE) |
            (1ULL << RETRO_DEVICE_KEYBOARD) | (1ULL << RETRO_DEVICE_ANALOG) |
            (1ULL << RETRO_DEVICE_POINTER);
      }
      return true;
    case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
      if (data) *static_cast<unsigned *>(data) = 4;
      return true;
    case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
      if (data) *static_cast<int *>(data) = 3;  // Video (1) | Audio (2)
      return true;
    case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
      if (data) *static_cast<bool *>(data) = false;
      return true;
    case RETRO_ENVIRONMENT_SET_HW_RENDER:
      g_host.requested_hw_render = true;
      return false;  // Force software renderer fallback when supported
    case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK:
      if (data) {
        g_host.keyboard_cb =
            static_cast<retro_keyboard_callback *>(data)->callback;
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE:
      if (data) {
        g_host.disk_cb = *static_cast<retro_disk_control_callback *>(data);
        g_host.has_disk_cb = true;
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
      if (data) {
        g_host.av_info = *static_cast<retro_system_av_info *>(data);
        if (g_host.av_info.timing.sample_rate > 1000.0) {
          g_host.audio_engine.setSourceSampleRate(g_host.av_info.timing.sample_rate);
        }
        return true;
      }
      return false;
    case RETRO_ENVIRONMENT_SET_GEOMETRY:
      if (data) {
        g_host.av_info.geometry = *static_cast<retro_game_geometry *>(data);
        return true;
      }
      return false;
    default:
      return false;
  }
}

void video_callback(const void *data, unsigned width, unsigned height, size_t pitch) {
  if (!data || data == RETRO_HW_FRAME_BUFFER_VALID || width == 0 || height == 0) return;

  g_host.frame_width = static_cast<int32_t>(width);
  g_host.frame_height = static_cast<int32_t>(height);
  g_host.rgba_frame.resize(static_cast<size_t>(width) * height * 4);

  uint8_t *dst = g_host.rgba_frame.data();
  const auto *src_bytes = static_cast<const uint8_t *>(data);

  for (unsigned y = 0; y < height; ++y) {
    const uint8_t *row = src_bytes + y * pitch;
    uint8_t *out_row = dst + static_cast<size_t>(y) * width * 4;

    if (g_host.pixel_format == RETRO_PIXEL_FORMAT_XRGB8888) {
      const auto *px = reinterpret_cast<const uint32_t *>(row);
      for (unsigned x = 0; x < width; ++x) {
        uint32_t v = px[x];
        out_row[x * 4 + 0] = static_cast<uint8_t>((v >> 16) & 0xFF);
        out_row[x * 4 + 1] = static_cast<uint8_t>((v >> 8) & 0xFF);
        out_row[x * 4 + 2] = static_cast<uint8_t>(v & 0xFF);
        out_row[x * 4 + 3] = 0xFF;
      }
    } else if (g_host.pixel_format == RETRO_PIXEL_FORMAT_RGB565) {
      const auto *px = reinterpret_cast<const uint16_t *>(row);
      for (unsigned x = 0; x < width; ++x) {
        uint16_t v = px[x];
        uint8_t r = static_cast<uint8_t>(((v >> 11) & 0x1F) * 255 / 31);
        uint8_t g = static_cast<uint8_t>(((v >> 5) & 0x3F) * 255 / 63);
        uint8_t b = static_cast<uint8_t>((v & 0x1F) * 255 / 31);
        out_row[x * 4 + 0] = r;
        out_row[x * 4 + 1] = g;
        out_row[x * 4 + 2] = b;
        out_row[x * 4 + 3] = 0xFF;
      }
    } else {
      // 0RGB1555
      const auto *px = reinterpret_cast<const uint16_t *>(row);
      for (unsigned x = 0; x < width; ++x) {
        uint16_t v = px[x];
        uint8_t r = static_cast<uint8_t>(((v >> 10) & 0x1F) * 255 / 31);
        uint8_t g = static_cast<uint8_t>(((v >> 5) & 0x1F) * 255 / 31);
        uint8_t b = static_cast<uint8_t>((v & 0x1F) * 255 / 31);
        out_row[x * 4 + 0] = r;
        out_row[x * 4 + 1] = g;
        out_row[x * 4 + 2] = b;
        out_row[x * 4 + 3] = 0xFF;
      }
    }
  }
}

void audio_sample_cb(int16_t left, int16_t right) {
  g_host.audio_staging.push_back(left);
  g_host.audio_staging.push_back(right);
}

size_t audio_batch_cb(const int16_t *data, size_t frames) {
  if (!data || frames == 0) return 0;
  g_host.audio_engine.pushFrames(data, frames);
  return frames;
}

void input_poll_cb(void) {}

int16_t input_state_cb(unsigned port, unsigned device, unsigned index, unsigned id) {
  if (port >= 4) return 0;
  if (device == RETRO_DEVICE_JOYPAD) {
    if (id == RETRO_DEVICE_ID_JOYPAD_MASK) {
      return static_cast<int16_t>(g_host.joypad_mask[port] & 0xFFFFu);
    }
    if (id < 16) {
      return (g_host.joypad_mask[port] & (1u << id)) ? 1 : 0;
    }
  } else if (device == RETRO_DEVICE_ANALOG) {
    if (index < 2 && id < 2) {
      return g_host.analog[port][index][id];
    }
  } else if (device == RETRO_DEVICE_POINTER) {
    if (id == 0) return g_host.pointer_x;
    if (id == 1) return g_host.pointer_y;
    if (id == 2) return static_cast<int16_t>(g_host.pointer_pressed);
  } else if (device == RETRO_DEVICE_KEYBOARD) {
    auto it = g_host.key_down.find(id);
    return (it != g_host.key_down.end() && it->second) ? 1 : 0;
  } else if (device == RETRO_DEVICE_MOUSE) {
    switch (id) {
      case RETRO_DEVICE_ID_MOUSE_X:
        return g_host.mouse_dx;
      case RETRO_DEVICE_ID_MOUSE_Y:
        return g_host.mouse_dy;
      case RETRO_DEVICE_ID_MOUSE_LEFT:
        return static_cast<int16_t>(g_host.mouse_left ? 1 : 0);
      case RETRO_DEVICE_ID_MOUSE_RIGHT:
        return static_cast<int16_t>(g_host.mouse_right ? 1 : 0);
      case RETRO_DEVICE_ID_MOUSE_MIDDLE:
        return static_cast<int16_t>(g_host.mouse_middle ? 1 : 0);
      default:
        return 0;
    }
  }
  return 0;
}

uint16_t current_key_modifiers_locked() {
  uint16_t mods = 0;
  if (g_host.key_down[303] || g_host.key_down[304]) mods |= 0x0001;  // RETROKMOD_SHIFT
  if (g_host.key_down[305] || g_host.key_down[306]) mods |= 0x0002;  // RETROKMOD_CTRL
  if (g_host.key_down[307] || g_host.key_down[308]) mods |= 0x0004;  // RETROKMOD_ALT
  return mods;
}

void clear_keyboard_state_locked() {
  g_host.key_down.clear();
  g_host.key_event_queue.clear();
  g_host.key_hold_frames.clear();
  g_host.key_release_pending.clear();
  g_host.key_repress_pending.clear();
  g_host.colon_synthesized_shift = false;
}

void enqueue_single_key_locked(bool down, uint32_t retro_keycode, uint32_t character) {
  if (down) {
    if (!g_host.key_down[retro_keycode]) {
      g_host.key_release_pending[retro_keycode] = false;
      g_host.key_repress_pending[retro_keycode] = {};
      g_host.key_down[retro_keycode] = true;
      // Hold every key press for at least 4 emulated frames (~66 ms) so DOS BIOS
      // INT 16h / IRQ1 keyboard polling & DOS/V TSR drivers never drop quick taps.
      g_host.key_hold_frames[retro_keycode] = 4;
      g_host.key_event_queue.push_back(
          {true, retro_keycode, character, current_key_modifiers_locked()});
    } else if (g_host.key_release_pending[retro_keycode]) {
      // Rapid double-tap while Tap 1 is finishing its minimum hold window:
      // finish Tap 1 on the next frame (letting DOSBox-Pure clear 0x01->0x00),
      // then emit Tap 2 on the following frame.
      g_host.key_repress_pending[retro_keycode] = {true, character, false};
      if (g_host.key_hold_frames[retro_keycode] > 1) {
        g_host.key_hold_frames[retro_keycode] = 1;
      }
    } else if (g_host.key_hold_frames[retro_keycode] < 2) {
      g_host.key_hold_frames[retro_keycode] = 2;
    }
  } else {
    auto rp = g_host.key_repress_pending.find(retro_keycode);
    if (rp != g_host.key_repress_pending.end() && rp->second.pending) {
      rp->second.released = true;
      return;
    }
    if (g_host.key_down[retro_keycode]) {
      if (g_host.key_hold_frames[retro_keycode] > 0) {
        g_host.key_release_pending[retro_keycode] = true;
      } else {
        g_host.key_down[retro_keycode] = false;
        g_host.key_event_queue.push_back(
            {false, retro_keycode, 0, current_key_modifiers_locked()});
      }
    }
  }
}

void flush_keyboard_before_run_locked() {
  if (g_host.key_event_queue.empty()) return;
  auto batch = std::move(g_host.key_event_queue);
  g_host.key_event_queue.clear();
  if (!g_host.keyboard_cb) return;
  for (const auto &ev : batch) {
    g_host.keyboard_cb(ev.down, ev.keycode, ev.character, ev.modifiers);
  }
}

void tick_keyboard_after_run_locked() {
  // Keys whose Tap-1 KEY_UP was already delivered BEFORE this frame ran are ready for Tap-2.
  // Capturing them now guarantees a full retro_run() between KEY_UP and Tap-2 KEY_DOWN.
  std::vector<uint32_t> repress_ready;
  for (const auto &rp : g_host.key_repress_pending) {
    if (!rp.second.pending) continue;
    auto kd = g_host.key_down.find(rp.first);
    if (kd == g_host.key_down.end() || !kd->second) repress_ready.push_back(rp.first);
  }

  // Count down active key hold windows and emit KEY_UP cleanly once elapsed.
  std::vector<uint32_t> to_release;
  for (auto &kv : g_host.key_hold_frames) {
    if (kv.second > 0) {
      kv.second--;
    }
    if (kv.second <= 0 && g_host.key_release_pending[kv.first]) {
      to_release.push_back(kv.first);
    }
  }
  for (uint32_t keycode : to_release) {
    g_host.key_release_pending[keycode] = false;
    g_host.key_down[keycode] = false;
    g_host.key_event_queue.push_back(
        {false, keycode, 0, current_key_modifiers_locked()});
  }

  // Tap-2 is armed AFTER the countdown so it keeps its full 4-frame hold window.
  for (uint32_t keycode : repress_ready) {
    auto &rp = g_host.key_repress_pending[keycode];
    if (!rp.pending || g_host.key_down[keycode]) continue;
    const uint32_t ch = rp.character;
    const bool already_released = rp.released;
    rp = {};
    g_host.key_down[keycode] = true;
    g_host.key_hold_frames[keycode] = 4;
    g_host.key_release_pending[keycode] = already_released;
    g_host.key_event_queue.push_back(
        {true, keycode, ch, current_key_modifiers_locked()});
  }
}

#ifdef _WIN32
struct HeXInputGamepad {
  WORD wButtons;
  BYTE bLeftTrigger;
  BYTE bRightTrigger;
  SHORT sThumbLX;
  SHORT sThumbLY;
  SHORT sThumbRX;
  SHORT sThumbRY;
};

struct HeXInputState {
  DWORD dwPacketNumber;
  HeXInputGamepad Gamepad;
};

using FnXInputGetState = DWORD(WINAPI *)(DWORD, HeXInputState *);

FnXInputGetState resolve_xinput_get_state() {
  static std::atomic<bool> initialized{false};
  static FnXInputGetState fn = nullptr;
  if (!initialized.load(std::memory_order_acquire)) {
    static const char *kDlls[] = {"xinput1_4.dll", "xinput1_3.dll", "xinput9_1_0.dll"};
    for (const char *name : kDlls) {
      HMODULE mod = LoadLibraryA(name);
      if (mod) {
        auto sym = reinterpret_cast<FnXInputGetState>(GetProcAddress(mod, "XInputGetState"));
        if (sym) {
          fn = sym;
          break;
        }
        FreeLibrary(mod);
      }
    }
    initialized.store(true, std::memory_order_release);
  }
  return fn;
}
#endif

}  // namespace

extern "C" {

HE_API int32_t he_core_load(const char *core_path, const char *system_dir,
                            const char *save_dir) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (g_host.core_loaded) {
    if (g_host.game_loaded && g_host.retro_unload_game) {
      g_host.retro_unload_game();
    }
    if (g_host.retro_deinit) {
      g_host.retro_deinit();
    }
    if (g_host.lib) {
#ifdef _WIN32
      FreeLibrary(g_host.lib);
#else
      dlclose(g_host.lib);
#endif
    }
    g_host.lib = nullptr;
    g_host.core_loaded = false;
    g_host.game_loaded = false;
  }

  if (!core_path || !core_path[0]) {
    g_host.last_error = "Empty core path";
    return -1;
  }

  g_host.core_path = core_path;
  g_host.system_dir = utf8_to_core_path(system_dir);
  g_host.save_dir = utf8_to_core_path(save_dir);
  g_host.has_disk_cb = false;
  g_host.has_frame_time_cb = false;
  g_host.frame_time_cb = {};
  g_host.keyboard_cb = nullptr;
  g_host.support_no_game = false;
  g_host.requested_hw_render = false;
  g_host.rotation = 0;
  g_host.default_options.clear();
  g_host.frame_width = 0;
  g_host.frame_height = 0;
  g_host.rgba_frame.clear();
  g_host.pixel_format = RETRO_PIXEL_FORMAT_0RGB1555;

#ifdef _WIN32
  {
    const std::wstring wcore = utf8_to_wide(core_path);
    g_host.lib = LoadLibraryExW(wcore.c_str(), nullptr, LOAD_WITH_ALTERED_SEARCH_PATH);
    if (!g_host.lib) {
      g_host.lib = LoadLibraryW(wcore.c_str());
    }
    if (!g_host.lib) {
      const DWORD err = GetLastError();
      g_host.last_error = "LoadLibraryW failed for core (Win32 error " + std::to_string(err) + ")";
      return -2;
    }
  }
#else
  g_host.lib = dlopen(core_path, RTLD_LAZY);
  if (!g_host.lib) {
    const char *err = dlerror();
    g_host.last_error = err ? err : "dlopen failed";
    return -2;
  }
#endif

#define LOAD_REQUIRED(sym)                                                    \
  g_host.sym = reinterpret_cast<fn_##sym>(load_symbol(g_host.lib, #sym));     \
  if (!g_host.sym) {                                                          \
    g_host.last_error = std::string("Missing required Libretro symbol: ") + #sym; \
    return -3;                                                                \
  }

  LOAD_REQUIRED(retro_init);
  LOAD_REQUIRED(retro_deinit);
  LOAD_REQUIRED(retro_api_version);
  LOAD_REQUIRED(retro_get_system_info);
  LOAD_REQUIRED(retro_get_system_av_info);
  LOAD_REQUIRED(retro_set_environment);
  LOAD_REQUIRED(retro_set_video_refresh);
  LOAD_REQUIRED(retro_set_audio_sample);
  LOAD_REQUIRED(retro_set_audio_sample_batch);
  LOAD_REQUIRED(retro_set_input_poll);
  LOAD_REQUIRED(retro_set_input_state);
  LOAD_REQUIRED(retro_set_controller_port_device);
  LOAD_REQUIRED(retro_reset);
  LOAD_REQUIRED(retro_run);
  LOAD_REQUIRED(retro_serialize_size);
  LOAD_REQUIRED(retro_serialize);
  LOAD_REQUIRED(retro_unserialize);
  LOAD_REQUIRED(retro_cheat_reset);
  LOAD_REQUIRED(retro_cheat_set);
  LOAD_REQUIRED(retro_load_game);
  LOAD_REQUIRED(retro_unload_game);
  LOAD_REQUIRED(retro_get_memory_data);
  LOAD_REQUIRED(retro_get_memory_size);
#undef LOAD_REQUIRED

  g_host.retro_set_environment(env_callback);
  g_host.retro_set_video_refresh(video_callback);
  g_host.retro_set_audio_sample(audio_sample_cb);
  g_host.retro_set_audio_sample_batch(audio_batch_cb);
  g_host.retro_set_input_poll(input_poll_cb);
  g_host.retro_set_input_state(input_state_cb);

  g_host.retro_get_system_info(&g_host.sys_info);
  g_host.core_name = g_host.sys_info.library_name ? g_host.sys_info.library_name : "Unknown";
  g_host.core_version = g_host.sys_info.library_version ? g_host.sys_info.library_version : "0.0";
  g_host.core_extensions = g_host.sys_info.valid_extensions ? g_host.sys_info.valid_extensions : "";

  // Auto-seed verified software-renderer & direct-boot defaults for stability on CPU host
  if (g_host.core_path.find("parallel_n64") != std::string::npos ||
      g_host.core_name.find("ParaLLEl N64") != std::string::npos) {
    g_host.default_options["parallel-n64-gfxplugin"] = "angrylion";
    g_host.default_options["parallel-n64-rspplugin"] = "cxd4";
  }
  if (g_host.core_path.find("melonds") != std::string::npos ||
      g_host.core_name.find("melonDS") != std::string::npos) {
    g_host.default_options["melonds_boot_directly"] = "enabled";
  }

  g_host.retro_init();
  g_host.core_loaded = true;
  g_host.last_error.clear();
  return 0;
}

HE_API void he_core_unload(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  g_host.audio_engine.stop();
  g_host.audio_staging.clear();
  if (g_host.game_loaded && g_host.retro_unload_game) {
    g_host.retro_unload_game();
    g_host.game_loaded = false;
  }
  if (g_host.core_loaded && g_host.retro_deinit) {
    g_host.retro_deinit();
    g_host.core_loaded = false;
  }
  if (g_host.lib) {
#ifdef _WIN32
    FreeLibrary(g_host.lib);
#else
    dlclose(g_host.lib);
#endif
    g_host.lib = nullptr;
  }
  rewind_clear_locked();
  g_host.audio_fifo.clear();
  g_host.rom_buffer.clear();
  clear_keyboard_state_locked();
}

HE_API int32_t he_core_is_loaded(void) {
  return g_host.core_loaded ? 1 : 0;
}

HE_API const char *he_core_get_name(void) { return g_host.core_name.c_str(); }
HE_API const char *he_core_get_version(void) { return g_host.core_version.c_str(); }
HE_API const char *he_core_get_extensions(void) { return g_host.core_extensions.c_str(); }
HE_API const char *he_get_last_error(void) { return g_host.last_error.c_str(); }

HE_API int32_t he_game_load(const char *rom_path, const char *ips_patch_path) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.core_loaded) {
    g_host.last_error = "No Libretro core loaded";
    return -1;
  }
  g_host.audio_engine.stop();
  g_host.audio_staging.clear();
  clear_keyboard_state_locked();
  if (g_host.game_loaded) {
    g_host.retro_unload_game();
    g_host.game_loaded = false;
  }

  if (!rom_path || !rom_path[0]) {
    if (!g_host.retro_load_game(nullptr)) {
      g_host.last_error = "Core requires a ROM file";
      return -4;
    }
    g_host.retro_get_system_av_info(&g_host.av_info);
    g_host.retro_set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    g_host.game_loaded = true;
    rewind_clear_locked();
    g_host.audio_fifo.clear();
    g_host.audio_engine.start(
        g_host.av_info.timing.sample_rate > 1000.0 ? g_host.av_info.timing.sample_rate : 44100.0);
    g_host.last_error.clear();
    return 0;
  }

  const std::string core_rom_path = utf8_to_core_path(rom_path);
  retro_game_info info{};
  info.path = core_rom_path.c_str();

  if (!g_host.sys_info.need_fullpath) {
    std::ifstream f = open_utf8_ifstream(rom_path, std::ios::binary | std::ios::ate);
    if (!f.is_open()) {
      g_host.last_error = "Failed to open ROM file";
      return -2;
    }
    auto sz = f.tellg();
    if (sz <= 0) {
      g_host.last_error = "ROM file is empty";
      return -3;
    }
    g_host.rom_buffer.resize(static_cast<size_t>(sz));
    f.seekg(0, std::ios::beg);
    f.read(reinterpret_cast<char *>(g_host.rom_buffer.data()), sz);

    if (ips_patch_path && ips_patch_path[0]) {
      std::ifstream pf = open_utf8_ifstream(ips_patch_path, std::ios::binary | std::ios::ate);
      if (!pf.is_open()) {
        g_host.last_error = "Failed to open IPS patch file";
        return -5;
      }
      auto psz = pf.tellg();
      if (psz <= 0) {
        g_host.last_error = "IPS patch file is empty";
        return -5;
      }
      std::vector<uint8_t> ips(static_cast<size_t>(psz));
      pf.seekg(0, std::ios::beg);
      pf.read(reinterpret_cast<char *>(ips.data()), psz);
      if (!pf) {
        g_host.last_error = "Failed to read IPS patch file";
        return -5;
      }
      // Patch a copy; the original ROM buffer is only replaced when the whole patch is valid.
      std::vector<uint8_t> patched = g_host.rom_buffer;
      if (!apply_ips_patch(patched, ips)) {
        g_host.last_error = "IPS patch is invalid or corrupted (missing EOF marker)";
        return -5;
      }
      g_host.rom_buffer.swap(patched);
    }

    info.data = g_host.rom_buffer.data();
    info.size = g_host.rom_buffer.size();
  }

  if (!g_host.retro_load_game(&info)) {
    g_host.last_error = "Core rejected ROM file";
    return -4;
  }

  g_host.retro_get_system_av_info(&g_host.av_info);
  g_host.retro_set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
  g_host.game_loaded = true;
  rewind_clear_locked();
  g_host.audio_fifo.clear();
  g_host.audio_engine.start(
      g_host.av_info.timing.sample_rate > 1000.0 ? g_host.av_info.timing.sample_rate : 44100.0);
  g_host.last_error.clear();
  return 0;
}

HE_API void he_game_unload(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  g_host.audio_engine.stop();
  g_host.audio_staging.clear();
  clear_keyboard_state_locked();
  if (g_host.game_loaded && g_host.retro_unload_game) {
    g_host.retro_unload_game();
    g_host.game_loaded = false;
  }
  rewind_clear_locked();
  g_host.audio_fifo.clear();
}

HE_API void he_game_reset(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (g_host.game_loaded && g_host.retro_reset) {
    g_host.audio_engine.clearBuffer();
    g_host.audio_staging.clear();
    clear_keyboard_state_locked();
    g_host.retro_reset();
  }
}

HE_API void he_run_frame(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || !g_host.retro_run) return;
  g_host.audio_staging.clear();
  flush_keyboard_before_run_locked();
  if (g_host.has_frame_time_cb && g_host.frame_time_cb.callback) {
    const retro_usec_t dt =
        g_host.frame_time_cb.reference > 0 ? g_host.frame_time_cb.reference : 16667;
    g_host.frame_time_cb.callback(dt);
  }
  g_host.retro_run();
  tick_keyboard_after_run_locked();
  if (!g_host.audio_staging.empty()) {
    g_host.audio_engine.pushFrames(g_host.audio_staging.data(), g_host.audio_staging.size() / 2);
    g_host.audio_staging.clear();
  }
  g_host.mouse_dx = 0;
  g_host.mouse_dy = 0;

  // Capture rewind snapshot every 6 frames (~10Hz) when enabled
  if (g_host.rewind_enabled && g_host.retro_serialize_size && g_host.retro_serialize) {
    g_host.rewind_frame_counter++;
    if (g_host.rewind_frame_counter >= 6) {
      g_host.rewind_frame_counter = 0;
      size_t sz = g_host.retro_serialize_size();
      if (sz > 0 && sz <= 16 * 1024 * 1024) {
        std::vector<uint8_t> snap(sz);
        if (g_host.retro_serialize(snap.data(), sz)) {
          g_host.rewind_total_bytes += snap.size();
          g_host.rewind_ring.push_back(std::move(snap));
          rewind_evict_locked();
        }
      }
    }
  }
}

HE_API const uint8_t *he_video_get_rgba_buffer(void) {
  return g_host.rgba_frame.empty() ? nullptr : g_host.rgba_frame.data();
}

HE_API int32_t he_video_get_width(void) { return g_host.frame_width; }
HE_API int32_t he_video_get_height(void) { return g_host.frame_height; }
HE_API double he_get_fps(void) {
  return g_host.av_info.timing.fps > 1.0 ? g_host.av_info.timing.fps : 60.0;
}
HE_API double he_get_sample_rate(void) {
  return g_host.av_info.timing.sample_rate > 1000.0 ? g_host.av_info.timing.sample_rate : 44100.0;
}

HE_API int32_t he_audio_pop_samples(int16_t *out_buffer, int32_t max_frames) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!out_buffer || max_frames <= 0) return 0;
  size_t avail_frames = g_host.audio_fifo.size() / 2;
  size_t take_frames = std::min(avail_frames, static_cast<size_t>(max_frames));
  for (size_t i = 0; i < take_frames * 2; ++i) {
    out_buffer[i] = g_host.audio_fifo.front();
    g_host.audio_fifo.pop_front();
  }
  return static_cast<int32_t>(take_frames);
}

HE_API void he_audio_set_paused(int32_t paused) {
  g_host.audio_engine.setPaused(paused != 0);
}

HE_API void he_audio_set_muted(int32_t muted) {
  g_host.audio_engine.setMuted(muted != 0);
}

HE_API void he_audio_set_volume(float volume) {
  g_host.audio_engine.setVolume(volume);
}

HE_API void he_input_set_joypad_mask(int32_t port, uint32_t button_mask) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (port >= 0 && port < 4) g_host.joypad_mask[port] = button_mask;
}

HE_API void he_input_set_analog(int32_t port, int32_t stick_index, int16_t x, int16_t y) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (port >= 0 && port < 4 && stick_index >= 0 && stick_index < 2) {
    g_host.analog[port][stick_index][0] = x;
    g_host.analog[port][stick_index][1] = y;
  }
}

HE_API void he_input_clear_keyboard(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  // Emit KEY_UP for every key the core still believes is held, then drop all pending state.
  if (g_host.keyboard_cb) {
    for (const auto &kv : g_host.key_down) {
      if (kv.second) g_host.keyboard_cb(false, kv.first, 0, 0);
    }
  }
  clear_keyboard_state_locked();
}

HE_API void he_input_set_controller_device(int32_t port, uint32_t device) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (port < 0 || port >= 4) return;
  if (g_host.core_loaded && g_host.retro_set_controller_port_device) {
    g_host.retro_set_controller_port_device(static_cast<unsigned>(port), device);
  }
}

HE_API void he_input_set_pointer(int16_t x, int16_t y, int32_t pressed) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  g_host.pointer_x = x;
  g_host.pointer_y = y;
  g_host.pointer_pressed = pressed;
}

HE_API void he_input_send_key(int32_t down, uint32_t retro_keycode,
                              uint32_t character) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  const bool pressed = (down != 0);
  // Colon (58) is not mapped in DOSBox-Pure's US scancode table; synthesize Shift + ';'(59).
  if (retro_keycode == 58) {
    if (pressed) {
      // Only synthesize Shift if it is not already held (e.g. sticky SHFT on the virtual keyboard).
      if (!g_host.key_down[304]) {
        enqueue_single_key_locked(true, 304, 0);
        g_host.colon_synthesized_shift = true;
      }
      enqueue_single_key_locked(true, 59, 58);
    } else {
      enqueue_single_key_locked(false, 59, 0);
      if (g_host.colon_synthesized_shift) {
        enqueue_single_key_locked(false, 304, 0);
        g_host.colon_synthesized_shift = false;
      }
    }
    return;
  }
  enqueue_single_key_locked(pressed, retro_keycode, character);
}

HE_API void he_input_set_mouse(int16_t dx, int16_t dy, int32_t left,
                               int32_t right, int32_t middle) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  g_host.mouse_dx = static_cast<int16_t>(g_host.mouse_dx + dx);
  g_host.mouse_dy = static_cast<int16_t>(g_host.mouse_dy + dy);
  if (left >= 0) g_host.mouse_left = left;
  if (right >= 0) g_host.mouse_right = right;
  if (middle >= 0) g_host.mouse_middle = middle;
}

HE_API int32_t he_xinput_poll_state(int32_t port, uint32_t *out_mask, int16_t *out_lx,
                                    int16_t *out_ly, int16_t *out_rx, int16_t *out_ry) {
  if (out_mask) *out_mask = 0;
  if (out_lx) *out_lx = 0;
  if (out_ly) *out_ly = 0;
  if (out_rx) *out_rx = 0;
  if (out_ry) *out_ry = 0;
#ifdef _WIN32
  if (port < 0 || port >= 4) return 0;
  FnXInputGetState get_state = resolve_xinput_get_state();
  if (!get_state) return 0;
  HeXInputState st{};
  if (get_state(static_cast<DWORD>(port), &st) != ERROR_SUCCESS) return 0;
  auto axis = [](SHORT v, bool invert) -> int16_t {
    int32_t x = v;
    if (x > -4000 && x < 4000) return 0;
    if (invert) x = -x;
    if (x > 32767) x = 32767;
    if (x < -32767) x = -32767;
    return static_cast<int16_t>(x);
  };
  if (out_lx) *out_lx = axis(st.Gamepad.sThumbLX, false);
  if (out_ly) *out_ly = axis(st.Gamepad.sThumbLY, true);   // Libretro Y is down-positive
  if (out_rx) *out_rx = axis(st.Gamepad.sThumbRX, false);
  if (out_ry) *out_ry = axis(st.Gamepad.sThumbRY, true);
  if (out_mask) {
    const WORD b = st.Gamepad.wButtons;
    uint32_t mask = 0;
    if (b & 0x0001) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_UP);
    if (b & 0x0002) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_DOWN);
    if (b & 0x0004) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_LEFT);
    if (b & 0x0008) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_RIGHT);
    if (b & 0x0010) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_START);
    if (b & 0x0020) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_SELECT);
    if (b & 0x0040) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L3);
    if (b & 0x0080) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R3);
    if (b & 0x0100) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L);
    if (b & 0x0200) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R);
    if (b & 0x1000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_A);
    if (b & 0x2000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_B);
    if (b & 0x4000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_X);
    if (b & 0x8000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_Y);
    if (st.Gamepad.bLeftTrigger > 30) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L2);
    if (st.Gamepad.bRightTrigger > 30) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R2);
    *out_mask = mask;
  }
  return 1;
#else
  (void)port;
  return 0;
#endif
}

HE_API uint32_t he_xinput_poll_mask(int32_t port) {
#ifdef _WIN32
  if (port < 0 || port >= 4) return 0;
  FnXInputGetState get_state = resolve_xinput_get_state();
  if (!get_state) return 0;
  HeXInputState st{};
  if (get_state(static_cast<DWORD>(port), &st) != ERROR_SUCCESS) return 0;
  const WORD b = st.Gamepad.wButtons;
  uint32_t mask = 0;
  if ((b & 0x0001) || st.Gamepad.sThumbLY > 10000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_UP);
  if ((b & 0x0002) || st.Gamepad.sThumbLY < -10000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_DOWN);
  if ((b & 0x0004) || st.Gamepad.sThumbLX < -10000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_LEFT);
  if ((b & 0x0008) || st.Gamepad.sThumbLX > 10000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_RIGHT);
  if (b & 0x0010) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_START);
  if (b & 0x0020) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_SELECT);
  if (b & 0x0040) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L3);
  if (b & 0x0080) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R3);
  if (b & 0x0100) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L);
  if (b & 0x0200) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R);
  if (b & 0x1000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_A);
  if (b & 0x2000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_B);
  if (b & 0x4000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_X);
  if (b & 0x8000) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_Y);
  if (st.Gamepad.bLeftTrigger > 30) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_L2);
  if (st.Gamepad.bRightTrigger > 30) mask |= (1u << RETRO_DEVICE_ID_JOYPAD_R2);
  return mask;
#else
  (void)port;
  return 0;
#endif
}

HE_API int32_t he_state_save_to_file(const char *state_path) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || !state_path) return -1;
  size_t sz = g_host.retro_serialize_size();
  if (sz == 0) return -2;
  std::vector<uint8_t> buf(sz);
  if (!g_host.retro_serialize(buf.data(), sz)) return -3;
  std::ofstream out = open_utf8_ofstream(state_path, std::ios::binary | std::ios::trunc);
  if (!out.is_open()) return -4;
  out.write(reinterpret_cast<const char *>(buf.data()), static_cast<std::streamsize>(sz));
  out.flush();
  const bool write_ok = out.good();
  out.close();
  return (write_ok && !out.fail()) ? 0 : -5;
}

HE_API int32_t he_state_load_from_file(const char *state_path) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || !state_path) return -1;
  std::ifstream in = open_utf8_ifstream(state_path, std::ios::binary | std::ios::ate);
  if (!in.is_open()) return -2;
  auto sz = in.tellg();
  if (sz <= 0) return -3;
  std::vector<uint8_t> buf(static_cast<size_t>(sz));
  in.seekg(0, std::ios::beg);
  in.read(reinterpret_cast<char *>(buf.data()), sz);
  return g_host.retro_unserialize(buf.data(), buf.size()) ? 0 : -4;
}

HE_API int32_t he_sram_save_to_file(const char *sram_path) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || !sram_path) return -1;
  size_t sz = g_host.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
  void *ptr = g_host.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
  if (!ptr || sz == 0) return 1;  // No SRAM used by this game
  std::ofstream out = open_utf8_ofstream(sram_path, std::ios::binary | std::ios::trunc);
  if (!out.is_open()) return -2;
  out.write(reinterpret_cast<const char *>(ptr), static_cast<std::streamsize>(sz));
  out.flush();
  const bool write_ok = out.good();
  out.close();
  return (write_ok && !out.fail()) ? 0 : -3;
}

HE_API int32_t he_sram_load_from_file(const char *sram_path) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || !sram_path) return -1;
  size_t sz = g_host.retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
  void *ptr = g_host.retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
  if (!ptr || sz == 0) return 1;
  std::ifstream in = open_utf8_ifstream(sram_path, std::ios::binary | std::ios::ate);
  if (!in.is_open()) return -2;
  const auto end_pos = in.tellg();
  if (end_pos <= 0) return -3;  // tellg() == -1 on failure; empty file has nothing to load
  auto file_sz = static_cast<size_t>(end_pos);
  in.seekg(0, std::ios::beg);
  size_t to_read = std::min(sz, file_sz);
  in.read(reinterpret_cast<char *>(ptr), static_cast<std::streamsize>(to_read));
  return 0;
}

HE_API void he_rewind_configure(int32_t enabled, int32_t max_slots) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  g_host.rewind_enabled = enabled != 0;
  g_host.rewind_max_slots = std::max(10, std::min(600, max_slots));
  if (!g_host.rewind_enabled) {
    rewind_clear_locked();
  } else {
    rewind_evict_locked();
  }
}

HE_API void he_rewind_set_memory_limit_mb(int32_t max_mb) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  const int32_t mb = std::max(8, std::min(1024, max_mb));
  g_host.rewind_max_bytes = static_cast<size_t>(mb) * 1024u * 1024u;
  rewind_evict_locked();
}

HE_API int32_t he_rewind_step_back(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.game_loaded || g_host.rewind_ring.empty()) return -1;
  auto snap = std::move(g_host.rewind_ring.back());
  g_host.rewind_ring.pop_back();
  g_host.rewind_total_bytes -= std::min(g_host.rewind_total_bytes, snap.size());
  return g_host.retro_unserialize(snap.data(), snap.size()) ? 0 : -2;
}

HE_API int32_t he_rewind_available_slots(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  return static_cast<int32_t>(g_host.rewind_ring.size());
}

HE_API void he_cheat_reset(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (g_host.core_loaded && g_host.retro_cheat_reset) {
    g_host.retro_cheat_reset();
  }
}

HE_API void he_cheat_set(int32_t index, int32_t enabled, const char *code) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (g_host.core_loaded && g_host.retro_cheat_set && code) {
    g_host.retro_cheat_set(static_cast<unsigned>(index), enabled != 0, code);
  }
}

HE_API int32_t he_disc_get_count(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.has_disk_cb || !g_host.disk_cb.get_num_images) return 1;
  return static_cast<int32_t>(g_host.disk_cb.get_num_images());
}

HE_API int32_t he_disc_get_index(void) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.has_disk_cb || !g_host.disk_cb.get_image_index) return 0;
  return static_cast<int32_t>(g_host.disk_cb.get_image_index());
}

HE_API int32_t he_disc_swap(int32_t new_index) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (!g_host.has_disk_cb || !g_host.disk_cb.set_eject_state ||
      !g_host.disk_cb.set_image_index) {
    return -1;
  }
  g_host.disk_cb.set_eject_state(true);
  bool ok = g_host.disk_cb.set_image_index(static_cast<unsigned>(new_index));
  g_host.disk_cb.set_eject_state(false);
  return ok ? 0 : -2;
}

HE_API void he_option_set(const char *key, const char *value) {
  std::lock_guard<std::mutex> lock(g_host.mtx);
  if (key && value) {
    g_host.options[key] = value;
    g_host.options_updated = true;
  }
}

}  // extern "C"
