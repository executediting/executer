#include "engine_api.h"
#include <algorithm>
#include <atomic>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#ifdef __ANDROID__
  #include <sys/sysinfo.h>
#elif defined(_WIN32)
  #ifndef NOMINMAX
    #define NOMINMAX
  #endif
  #ifndef WIN32_LEAN_AND_MEAN
    #define WIN32_LEAN_AND_MEAN
  #endif
  #include <windows.h>
#else
  #include <unistd.h>
#endif

namespace {
std::mutex g_mu;
std::string g_workspace;
std::string g_active_project;
std::vector<std::string> g_plugins;
std::atomic<int32_t> g_proxy_mode{PROXY_AUTO};
std::atomic<int32_t> g_decoder_cap{3};

int32_t detect_ram_mb() {
#ifdef __ANDROID__
    struct sysinfo si;
    if (sysinfo(&si) == 0) {
        return static_cast<int32_t>((static_cast<uint64_t>(si.totalram) * si.mem_unit) / (1024ULL * 1024ULL));
    }
    return 4096;
#elif defined(_WIN32)
    MEMORYSTATUSEX ms;
    ms.dwLength = sizeof(ms);
    if (GlobalMemoryStatusEx(&ms)) {
        return static_cast<int32_t>(ms.ullTotalPhys / (1024ULL * 1024ULL));
    }
    return 8192;
#else
    long pages = sysconf(_SC_PHYS_PAGES);
    long psize = sysconf(_SC_PAGE_SIZE);
    if (pages > 0 && psize > 0) {
        return static_cast<int32_t>((static_cast<uint64_t>(pages) * static_cast<uint64_t>(psize)) / (1024ULL * 1024ULL));
    }
    return 8192;
#endif
}
} // namespace

extern "C" {

EXEC_API void exec_probe_device(ExecDeviceProfile* out_profile) {
    if (!out_profile) return;
    std::memset(out_profile, 0, sizeof(ExecDeviceProfile));
    const int32_t ram_mb = detect_ram_mb();
    const int32_t cores = (std::max)(2, static_cast<int32_t>(std::thread::hardware_concurrency()));
#ifdef EXECUTOR_DESKTOP
    const int32_t is_desktop = 1;
#else
    const int32_t is_desktop = 0;
#endif
    out_profile->total_ram_mb = ram_mb;
    out_profile->cpu_cores = cores;
    out_profile->is_desktop = is_desktop;

    if (is_desktop) {
        out_profile->supports_2k = (ram_mb >= 8192 && cores >= 4) ? 1 : 0;
        out_profile->supports_4k = (ram_mb >= 16384 && cores >= 6) ? 1 : 0;
        out_profile->recommended_proxy = (ram_mb >= 16384) ? PROXY_ORIGINAL : PROXY_720P;
        out_profile->recommended_fps = 30;
        out_profile->max_decoder_pool = (ram_mb >= 16384) ? 6 : 4;
    } else {
        out_profile->supports_2k = 0;
        out_profile->supports_4k = 0;
        if (ram_mb <= 4200) {
            out_profile->recommended_proxy = PROXY_480P;
            out_profile->recommended_fps = 30;
            out_profile->max_decoder_pool = 2;
        } else {
            out_profile->recommended_proxy = PROXY_720P;
            out_profile->recommended_fps = 30;
            out_profile->max_decoder_pool = 3;
        }
    }
}

EXEC_API int32_t exec_init_engine(const char* workspace_dir) {
    std::lock_guard<std::mutex> lk(g_mu);
    g_workspace = workspace_dir ? workspace_dir : "";
    ExecDeviceProfile prof{};
    exec_probe_device(&prof);
    g_decoder_cap.store(prof.max_decoder_pool);
    return 1;
}

EXEC_API void exec_shutdown_engine(void) {
    std::lock_guard<std::mutex> lk(g_mu);
    g_active_project.clear();
    g_plugins.clear();
}

EXEC_API void exec_on_memory_pressure(int32_t level) {
    g_decoder_cap.store(level >= 15 ? 1 : 2);
}

EXEC_API int32_t exec_open_project(const char* project_id, const char* /*project_json_path*/) {
    std::lock_guard<std::mutex> lk(g_mu);
    if (!project_id || !project_id[0]) return 0;
    g_active_project = project_id;
    return 1;
}

EXEC_API int32_t exec_apply_timeline_json(const char* project_id, const char* timeline_json) {
    std::lock_guard<std::mutex> lk(g_mu);
    if (!project_id || !timeline_json) return 0;
    g_active_project = project_id;
    return 1;
}

EXEC_API void exec_set_proxy_mode(int32_t proxy_mode) {
    if (proxy_mode >= PROXY_AUTO && proxy_mode <= PROXY_480P) {
        g_proxy_mode.store(proxy_mode);
    }
}

EXEC_API int32_t exec_get_proxy_mode(void) {
    return g_proxy_mode.load();
}

EXEC_API int32_t exec_register_plugin(const char* plugin_type, const char* path_utf8) {
    std::lock_guard<std::mutex> lk(g_mu);
    if (!plugin_type || !path_utf8) return 0;
    g_plugins.push_back(std::string(plugin_type) + ":" + path_utf8);
    return 1;
}

EXEC_API double exec_eval_keyframe_linear(const double* times, const double* values, int32_t count, double t, double fallback_val) {
    if (!times || !values || count <= 0) return fallback_val;
    if (t <= times[0]) return values[0];
    if (t >= times[count - 1]) return values[count - 1];
    for (int32_t i = 0; i < count - 1; ++i) {
        if (t >= times[i] && t <= times[i + 1]) {
            const double span = times[i + 1] - times[i];
            const double frac = (span > 1e-6) ? ((t - times[i]) / span) : 0.0;
            return values[i] + (values[i + 1] - values[i]) * frac;
        }
    }
    return fallback_val;
}

} // extern "C"
