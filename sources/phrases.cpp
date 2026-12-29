#include "phrases.h"

#include <algorithm>
#include <cerrno>
#include <fcntl.h>
#include <string_view>
#include <sys/file.h>
#include <sys/stat.h>
#include <fcitx-utils/fs.h>
#include <fcitx-utils/standardpath.h>
#include <fcitx-utils/unixfd.h>

namespace nova {

bool PhraseDraft::save(const std::filesystem::path &user) const {
    using namespace fcitx;
    if (text.empty() || text.front() == '#' || text.find_first_of("\t\r\n") != std::string::npos ||
        code.empty() || !std::all_of(code.begin(), code.end(), [](char c) { return c >= 'a' && c <= 'z'; })) {
        return false;
    }

    // The GTK editor takes the same lock and checks for conflicts before saving.
    // A busy lock must never stall the input event loop.
    auto lock = UnixFD::own(open((user / "nova_phrases.lock").c_str(),
                                O_CREAT | O_NOFOLLOW | O_RDWR | O_CLOEXEC, 0600));
    if (lock.fd() < 0 || flock(lock.fd(), LOCK_EX | LOCK_NB) != 0) {
        return false;
    }
    constexpr auto limit = 10 * 1024 * 1024;
    std::string data;
    const auto path = user / "nova_phrases.txt";
    auto file = UnixFD::own(open(path.c_str(), O_NOFOLLOW | O_RDONLY | O_CLOEXEC | O_NONBLOCK));
    if (file.fd() >= 0) {
        struct stat info{};
        if (fstat(file.fd(), &info) || !S_ISREG(info.st_mode) || info.st_size > limit || info.st_size < 0) {
            return false;
        }
        data.resize(info.st_size);
        if (fs::safeRead(file.fd(), data.data(), data.size()) != info.st_size) {
            return false;
        }
    } else if (errno != ENOENT) {
        return false;
    }
    const auto entry = text + "\t" + code;
    std::string_view remaining(data);
    if (remaining.starts_with("\xef\xbb\xbf")) {
        remaining.remove_prefix(3);
    }
    while (!remaining.empty()) {
        auto line = remaining.substr(0, remaining.find('\n'));
        if (line.starts_with(entry) && (line.size() == entry.size() ||
            line[entry.size()] == '\t' || line[entry.size()] == '\r')) {
            return true;
        }
        remaining.remove_prefix(std::min(line.size() + 1, remaining.size()));
    }
    if (!data.empty() && data.back() != '\n') {
        data += '\n';
    }
    data += entry + "\n";
    return data.size() <= limit &&
           StandardPath::global().safeSave(StandardPath::Type::PkgData, "nova/nova_phrases.txt", [&](int fd) {
               return fs::safeWrite(fd, data.data(), data.size()) == static_cast<ssize_t>(data.size());
           });
}

} // namespace nova
