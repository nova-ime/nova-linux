#pragma once

#include <filesystem>
#include <rime_api.h>

namespace nova {

class RimeRuntime {
public:
    RimeRuntime(const std::filesystem::path &sharedData,
                const std::filesystem::path &userData,
                const std::filesystem::path &prebuilt = {});
    ~RimeRuntime();
    RimeRuntime(const RimeRuntime &) = delete;
    RimeRuntime &operator=(const RimeRuntime &) = delete;

    RimeApi &api() const { return *api_; }
    void restart(const std::filesystem::path &prebuilt);

private:
    void initialize(const std::filesystem::path &prebuilt);
    RimeApi *api_;
    const std::filesystem::path sharedData_, userData_;
};

} // namespace nova
