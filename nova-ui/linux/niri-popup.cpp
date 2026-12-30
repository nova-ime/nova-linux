#include "niri-popup.h"

#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <nlohmann/json.hpp>
#include <string>
#include <sys/socket.h>
#include <sys/un.h>
#include <utility>
#include <xcb/xcb.h>

namespace nova {
namespace {

bool satellite(xcb_ewmh_connection_t *ewmh, int screen) {
    xcb_window_t wm = XCB_NONE;
    const auto check = xcb_ewmh_get_supporting_wm_check(ewmh, ewmh->screens[screen]->root);
    if (!xcb_ewmh_get_supporting_wm_check_reply(ewmh, check, &wm, nullptr) || !wm) {
        return false;
    }
    const auto query = xcb_get_property(ewmh->connection, 0, wm, ewmh->_NET_WM_NAME,
                                        XCB_ATOM_ANY, 0, 16);
    std::unique_ptr<xcb_get_property_reply_t, decltype(&std::free)> reply(
        xcb_get_property_reply(ewmh->connection, query, nullptr), std::free);
    constexpr std::string_view name = "xwayland-satellite";
    return reply && reply->format == 8 && reply->bytes_after == 0 &&
           reply->value_len == name.size() &&
           std::memcmp(xcb_get_property_value(reply.get()), name.data(), name.size()) == 0;
}

xcb_window_t activeWindow(xcb_ewmh_connection_t *ewmh, int screen) {
    xcb_window_t window = XCB_NONE;
    const auto query = xcb_ewmh_get_active_window(ewmh, screen);
    return xcb_ewmh_get_active_window_reply(ewmh, query, &window, nullptr) ? window : XCB_NONE;
}

} // namespace

int satelliteOffset(std::string_view reply, int clientWidth, int clientHeight) {
    // A focus reply may also contain a title. Only use the geometry and
    // discard the reply immediately. Never print it, including on errors.
    try {
        const auto json = nlohmann::json::parse(reply, nullptr, false);
        if (json.is_discarded()) {
            return 0;
        }
        const auto &window = json.at("Ok").at("FocusedWindow");
        if (window.at("is_focused") != true) {
            return 0;
        }
        const auto &size = window.at("layout").at("window_size");
        if (!size.is_array() || size.size() != 2 || !size[0].is_number_unsigned() ||
            !size[1].is_number_unsigned()) {
            return 0;
        }
        const double width = size[0].get<double>();
        const double height = size[1].get<double>();
        if (width < 1 || height < 1 || clientWidth < 1 || clientHeight < 1) {
            return 0;
        }
        // The X window is in physical pixels, the Niri geometry in logical
        // pixels. Satellite 0.8.3 adds exactly 25 logical pixels for its
        // titlebar. Require a measured match including rounding at e.g. 125%.
        const double scale = clientWidth / width;
        const double difference = height - clientHeight / scale;
        if (scale < 0.5 || scale > 4 || std::abs(difference - 25) > 2) {
            return 0;
        }
        return static_cast<int>(std::lround(25 * scale));
    } catch (const nlohmann::json::exception &) {
        return 0;
    }
}

void NiriPopup::reset() {
    timeout_.reset();
    response_.reset();
    socket_.reset();
    offset_ = 0;
}

void NiriPopup::measure(fcitx::EventLoop &loop, xcb_ewmh_connection_t *ewmh, int screen,
                        std::function<void()> reposition) {
    reset();
    const char *path = std::getenv("NIRI_SOCKET");
    sockaddr_un addr{};
    if (!path || path[0] != '/' || std::strlen(path) >= sizeof(addr.sun_path) ||
        !ewmh || screen < 0 || screen >= ewmh->nb_screens || !satellite(ewmh, screen)) {
        return;
    }
    const auto window = activeWindow(ewmh, screen);
    if (!window) {
        return;
    }
    addr.sun_family = AF_UNIX;
    std::strcpy(addr.sun_path, path);
    auto channel = fcitx::UnixFD::own(socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0));
    constexpr std::string_view request = "\"FocusedWindow\"\n";
    if (!channel.isValid() ||
        connect(channel.fd(), reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) != 0 ||
        send(channel.fd(), request.data(), request.size(), MSG_NOSIGNAL) !=
            static_cast<ssize_t>(request.size())) {
        return;
    }
    shutdown(channel.fd(), SHUT_WR);
    socket_ = std::move(channel);
    // SOCK_STREAM doesn't guarantee a complete line in a single read.
    // Bound the lifetime and size even if the compositor never replies.
    timeout_ = loop.addTimeEvent(
        CLOCK_MONOTONIC, fcitx::now(CLOCK_MONOTONIC) + 150000, 1000,
        [this](fcitx::EventSourceTime *, uint64_t) {
            response_.reset();
            socket_.reset();
            return true;
        });
    timeout_->setOneShot();
    response_ = loop.addIOEvent(
        socket_.fd(), fcitx::IOEventFlag::In,
        [this, ewmh, screen, window, reposition = std::move(reposition), line = std::string{}](
            fcitx::EventSourceIO *source, int fd, fcitx::IOEventFlags) mutable {
            char buffer[4096];
            const auto count = recv(fd, buffer, sizeof(buffer), 0);
            if (count < 0 && (errno == EAGAIN || errno == EINTR)) {
                return true;
            }
            if (count > 0) {
                line.append(buffer, count);
                if (line.size() < 16384 && line.back() != '\n') {
                    return true;
                }
            }
            source->setEnabled(false);
            timeout_.reset();
            socket_.reset();
            const auto reply = std::exchange(line, {});
            if (count <= 0 || reply.back() != '\n' || activeWindow(ewmh, screen) != window) {
                return true;
            }
            const auto query = xcb_get_geometry(ewmh->connection, window);
            std::unique_ptr<xcb_get_geometry_reply_t, decltype(&std::free)> geometry(
                xcb_get_geometry_reply(ewmh->connection, query, nullptr), std::free);
            if (geometry) {
                offset_ = satelliteOffset(reply, geometry->width, geometry->height);
                if (offset_) {
                    reposition();
                }
            }
            return true;
        });
}

} // namespace nova
