#pragma once

#include <fcitx-utils/event.h>
#include <fcitx-utils/unixfd.h>
#include <functional>
#include <memory>
#include <string_view>
#include <xcb/xcb_ewmh.h>

namespace nova {

// Satellite positions X11 popups relative to the decorated Wayland window.
// Only the X11 path needs a correction. Never wait for Niri on a key event.
class NiriPopup {
public:
    void reset();
    void measure(fcitx::EventLoop &loop, xcb_ewmh_connection_t *ewmh, int screen,
                 std::function<void()> reposition);
    int offset() const { return offset_; }

private:
    fcitx::UnixFD socket_;
    std::unique_ptr<fcitx::EventSourceIO> response_;
    std::unique_ptr<fcitx::EventSourceTime> timeout_;
    int offset_ = 0;
};

int satelliteOffset(std::string_view reply, int clientWidth, int clientHeight);

} // namespace nova
