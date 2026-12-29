#pragma once

#include <memory>
#include <string>
#include <string_view>
#include <fontconfig/fontconfig.h>

namespace nova {

class FontSupport {
public:
    void refresh(const std::string &generation);
    const std::string &missingBlocks() const { return blocks_; }
    bool missing(const char *text) const;

private:
    std::string generation_;
    std::string blocks_;
    std::unique_ptr<FcCharSet, decltype(&FcCharSetDestroy)> coverage_{nullptr, FcCharSetDestroy};
};

} // namespace nova
