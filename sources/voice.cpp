#include "voice.h"

#include <array>
#include <cerrno>
#include <cstring>
#include <fcntl.h>
#include <spawn.h>
#include <sys/socket.h>
#include <unistd.h>

#include <fcitx-utils/utf8.h>
#include <fcitx/event.h>

namespace nova {
using namespace fcitx;

Voice::Voice(EventLoop &loop, std::filesystem::path helper, Allowed allowed, Result result)
    : loop_(loop), helper_(std::move(helper)), allowed_(std::move(allowed)), result_(std::move(result)) {}

Voice::~Voice() { drop(); }

void Voice::drop() {
    io_.reset();
    if (fd_ >= 0) {
        close(fd_);
        fd_ = -1;
    }
}

bool Voice::send(const char *command) {
    const auto len = std::strlen(command);
    return ::send(fd_, command, len, MSG_DONTWAIT | MSG_NOSIGNAL) == static_cast<ssize_t>(len);
}

bool Voice::start() {
    if (fd_ >= 0) {
        if (send("start")) {
            return true;
        }
        drop();
    }

    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sockets)) {
        return false;
    }
    posix_spawn_file_actions_t actions;
    auto path = helper_.string();
    char *argv[] = {path.data(), nullptr};
    pid_t pid;
    bool ok = false;
    if (posix_spawn_file_actions_init(&actions) == 0) {
        // Fcitx reaps its child processes through the event loop. Never inherit
        // the desktop bus, Wayland or other client descriptors into the helper.
        ok = posix_spawn_file_actions_adddup2(&actions, sockets[1], STDIN_FILENO) == 0 &&
             posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0 &&
             posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO) == 0 &&
             posix_spawn_file_actions_addclosefrom_np(&actions, 3) == 0 &&
             posix_spawn(&pid, path.c_str(), &actions, nullptr, argv, environ) == 0;
        posix_spawn_file_actions_destroy(&actions);
    }
    close(sockets[1]);
    if (!ok) {
        close(sockets[0]);
        return false;
    }
    fd_ = sockets[0];
    io_ = loop_.addIOEvent(fd_, IOEventFlag::In, [this](EventSourceIO *, int, IOEventFlags) {
        return receive();
    });
    if (!io_ || !send("start")) {
        drop();
        return false;
    }
    return true;
}

void Voice::finish(const std::string &text) {
    auto *ic = context_.get();
    context_ = {};
    phase_ = Phase::Idle;
    if (timer_) {
        timer_->setEnabled(false);
    }
    if (ic) {
        result_(ic, text, true);
    }
}

void Voice::cancel(InputContext *ic) {
    if (phase_ != Phase::Idle && (!ic || context_.get() == ic)) {
        if (phase_ == Phase::Recording || phase_ == Phase::Finishing) {
            drop();
        }
        finish({});
    }
}

void Voice::notice(const std::string &message) {
    if (auto *ic = context_.get()) {
        phase_ = Phase::Notice;
        result_(ic, message, false);
        timeout(2500000);
    } else {
        cancel(nullptr);
    }
}

bool Voice::receive() {
    std::array<char, 65536> buffer;
    const auto n = recv(fd_, buffer.data(), buffer.size(), MSG_DONTWAIT | MSG_TRUNC);
    if (n < 0 && (errno == EAGAIN || errno == EINTR)) {
        return true;
    }
    auto *ic = context_.get();
    const bool active = phase_ == Phase::Recording || phase_ == Phase::Finishing;
    if (n < 1 || n > static_cast<ssize_t>(buffer.size())) {
        drop();
        if (active && ic && allowed_(ic)) {
            notice("离线语音进程已退出");
        } else if (active) {
            cancel(nullptr);
        }
        return false;
    }
    if (!active || !ic || !allowed_(ic)) {
        cancel(nullptr);
        return false;
    }
    std::string text(buffer.data() + 1, n - 1);
    if (!utf8::validate(text) || text.find('\0') != std::string::npos) {
        cancel(nullptr);
        return false;
    }
    if (buffer[0] == 'S') {
        result_(ic, text, false);
    } else if (buffer[0] == 'T' && phase_ == Phase::Finishing) {
        if (text.empty()) {
            notice("没有听到语音");
        } else {
            finish(text);
        }
    } else {
        drop();
        notice(buffer[0] == 'E' ? text : "离线语音回复无效");
        return false;
    }
    return true;
}

void Voice::timeout(uint64_t delay) {
    const auto deadline = now(CLOCK_MONOTONIC) + delay;
    if (!timer_) {
        timer_ = loop_.addTimeEvent(CLOCK_MONOTONIC, deadline, 0, [this](EventSourceTime *, uint64_t) {
            auto *ic = context_.get();
            if (!ic || !allowed_(ic) || phase_ == Phase::Notice) {
                cancel(nullptr);
            } else if (phase_ == Phase::Arming) {
                if (start()) {
                    phase_ = Phase::Recording;
                    timeout(305000000);
                } else {
                    notice("无法启动离线语音，请检查安装");
                }
            } else {
                drop();
                notice("离线听写超时");
            }
            return true;
        });
    } else {
        timer_->setTime(deadline);
    }
    timer_->setOneShot();
}

bool Voice::keyEvent(KeyEvent &event, bool ctrl, bool mayStart) {
    auto *ic = event.inputContext();
    const auto key = event.rawKey();
    const auto sym = key.sym();
    const bool trigger = ctrl ? sym == FcitxKey_Control_R
                              : sym == FcitxKey_Alt_R || sym == FcitxKey_ISO_Level3_Shift;
    if (phase_ != Phase::Idle && ic != context_.get()) {
        cancel(nullptr);
    }
    // Electron and Qt may move focus to the menu bar on Alt-up. Hold both
    // halves of the modifier until we know whether this is speech or a chord.
    if (event.isRelease() && pressed_.get() == ic && sym == pressKey_.sym()) {
        pressed_ = {};
        event.filterAndAccept();
        if (phase_ == Phase::Arming) {
            cancel(ic);
            ic->forwardKey(pressKey_, false, pressTime_);
            ic->forwardKey(key, true, event.time());
        } else if (phase_ == Phase::Recording) {
            if (!send("finish")) {
                drop();
                notice("无法完成离线听写");
            } else {
                phase_ = Phase::Finishing;
                timeout(50000000);
            }
        }
        return true;
    }
    if (phase_ == Phase::Notice) {
        cancel(ic);
    }
    if (phase_ != Phase::Idle && !trigger) {
        if (event.isRelease()) {
            return true;
        }
        cancel(ic);
        if (sym == FcitxKey_Escape) {
            event.filterAndAccept();
            return true;
        }
        if (pressed_.get() == ic) {
            pressed_ = {};
            ic->forwardKey(pressKey_, false, pressTime_);
        }
        return false;
    }
    if (!trigger || event.isRelease()) {
        return false;
    }
    if (pressed_.get() == ic) {
        // Cancellation still consumes a late modifier-up so it cannot focus
        // the menu bar. If that release happened in another application,
        // the first fresh press here starts a new utterance.
        if (phase_ != Phase::Idle || key.states().test(KeyState::Repeat)) {
            event.filterAndAccept();
            return true;
        }
        pressed_ = {};
    }
    if (phase_ != Phase::Idle || !mayStart ||
        key.states().testAny(KeyStates{KeyState::Shift, KeyState::Super, KeyState::Super2,
                                       KeyState::Ctrl, KeyState::Mod1, KeyState::Mod5,
                                       KeyState::Repeat}) || !allowed_(ic)) {
        return false;
    }
    pressed_ = ic->watch();
    pressKey_ = key;
    pressTime_ = event.time();
    context_ = ic->watch();
    phase_ = Phase::Arming;
    event.filterAndAccept();
    timeout(200000);
    return true;
}

} // namespace nova
