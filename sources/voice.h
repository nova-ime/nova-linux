#pragma once

#include <filesystem>
#include <functional>
#include <memory>
#include <string>

#include <fcitx-utils/event.h>
#include <fcitx-utils/trackableobject.h>
#include <fcitx/inputcontext.h>

namespace nova {

// One private channel per Fcitx process. The recognizer can stay warm across
// completed utterances. Cancellation closes the channel and drops all replies.
class Voice {
public:
    using Allowed = std::function<bool(fcitx::InputContext *)>;
    using Result = std::function<void(fcitx::InputContext *, const std::string &, bool)>;

    Voice(fcitx::EventLoop &loop, std::filesystem::path helper, Allowed allowed, Result result);
    ~Voice();
    bool keyEvent(fcitx::KeyEvent &event, bool ctrl, bool mayStart);
    void cancel(fcitx::InputContext *ic);

private:
    enum class Phase { Idle, Arming, Recording, Finishing, Notice };
    bool start();
    bool send(const char *command);
    bool receive();
    void drop();
    void timeout(uint64_t delay);
    void notice(const std::string &message);
    void finish(const std::string &text);

    fcitx::EventLoop &loop_;
    const std::filesystem::path helper_;
    Allowed allowed_;
    Result result_;
    fcitx::TrackableObjectReference<fcitx::InputContext> context_;
    fcitx::TrackableObjectReference<fcitx::InputContext> pressed_;
    fcitx::Key pressKey_;
    int pressTime_ = 0;
    Phase phase_ = Phase::Idle;
    int fd_ = -1;
    std::unique_ptr<fcitx::EventSourceIO> io_;
    std::unique_ptr<fcitx::EventSourceTime> timer_;
};

} // namespace nova
