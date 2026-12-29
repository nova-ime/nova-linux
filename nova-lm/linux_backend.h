#pragma once

#include <array>
#include <cstdlib>
#include <filesystem>
#include <mutex>
#include <string>
#include <ggml-backend.h>

namespace nova_lm {

// The CPU backend is always statically linked. Do not scan the process's
// library path for backends: only load the matching module from this release.
inline ggml_backend_t embedded_backend(const std::string &directory, const std::string &model,
                                       bool prefer_gpu, bool integrated_first, bool &gpu) {
  static std::mutex mutex;
  std::lock_guard<std::mutex> lock(mutex);
  gpu = false;
  if (prefer_gpu && !directory.empty() && !std::getenv("GGML_DISABLE_VULKAN")) {
    namespace fs = std::filesystem;
    try {
      static const auto reg = [&]() -> ggml_backend_reg_t {
        const auto path = fs::path(directory) / "libnova-vulkan.so";
        return path.is_absolute() && fs::is_regular_file(path) ? ggml_backend_load(path.c_str()) : nullptr;
      }();
      if (reg) {
        std::array order{GGML_BACKEND_DEVICE_TYPE_GPU, GGML_BACKEND_DEVICE_TYPE_IGPU};
        if (integrated_first) std::swap(order[0], order[1]);
        for (auto type : order) {
          for (size_t i = 0; i < ggml_backend_reg_dev_count(reg); ++i) {
            auto dev = ggml_backend_reg_dev_get(reg, i);
            if (ggml_backend_dev_type(dev) != type) continue;
            size_t free = 0, total = 0;
            ggml_backend_dev_memory(dev, &free, &total);
            if (free && free < fs::file_size(model) + 256 * 1024 * 1024) continue;
            if (auto backend = ggml_backend_dev_init(dev, nullptr)) {
              gpu = true;
              return backend;
            }
          }
        }
      }
    } catch (const std::exception &) {
      // Driver unavailable or failed device initialization. CPU remains usable.
    }
  }
  return ggml_backend_init_by_type(GGML_BACKEND_DEVICE_TYPE_CPU, nullptr);
}

} // namespace nova_lm
