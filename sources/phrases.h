#pragma once

#include <filesystem>
#include <string>

namespace nova {

struct PhraseDraft {
    std::string text;
    std::string code;
    bool save(const std::filesystem::path &user) const;
};

} // namespace nova
