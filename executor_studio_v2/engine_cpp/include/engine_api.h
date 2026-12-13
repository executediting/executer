#pragma once
#include <stdint.h>

#ifdef _WIN32
  #ifdef EXECUTOR_EXPORTS
    #define EXEC_API __declspec(dllexport)
  #else
    #define EXEC_API __declspec(dllimport)
  #endif
#else
  #define EXEC_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    PROXY_AUTO = 0,
    PROXY_ORIGINAL = 1,
    PROXY_720P = 2,
    PROXY_480P = 3
} ExecProxyMode;

typedef enum {
    RES_720P = 0,
    RES_1080P = 1,
    RES_1440P_2K = 2,
    RES_2160P_4K = 3
} ExecExportRes;

typedef enum {
    CODEC_H264 = 0,
    CODEC_H265 = 1
} ExecExportCodec;

typedef struct {
    int32_t total_ram_mb;
    int32_t cpu_cores;
    int32_t is_desktop;
    int32_t supports_2k;
    int32_t supports_4k;
    int32_t recommended_proxy;   // ExecProxyMode
    int32_t recommended_fps;     // 30 or 60
    int32_t max_decoder_pool;    // 2..8
} ExecDeviceProfile;

typedef struct {
    int32_t resolution;          // ExecExportRes (default RES_1080P on both Phone & Desktop)
    int32_t fps;                 // 24, 30, 60
    int32_t bitrate_kbps;        // e.g. 15000 = 15 Mbps
    int32_t codec;               // ExecExportCodec
} ExecExportConfig;

EXEC_API void exec_probe_device(ExecDeviceProfile* out_profile);
EXEC_API int32_t exec_init_engine(const char* workspace_dir);
EXEC_API void exec_shutdown_engine(void);
EXEC_API void exec_on_memory_pressure(int32_t level);

EXEC_API int32_t exec_open_project(const char* project_id, const char* project_json_path);
EXEC_API int32_t exec_apply_timeline_json(const char* project_id, const char* timeline_json);
EXEC_API void exec_set_proxy_mode(int32_t proxy_mode);
EXEC_API int32_t exec_get_proxy_mode(void);
EXEC_API int32_t exec_register_plugin(const char* plugin_type, const char* path_utf8);
EXEC_API double exec_eval_keyframe_linear(const double* times, const double* values, int32_t count, double t, double fallback_val);

#ifdef __cplusplus
}
#endif
