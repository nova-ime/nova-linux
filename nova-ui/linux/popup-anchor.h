#pragma once

#include <fcitx-utils/rect.h>
#include <optional>
#include <utility>
#include <vector>

namespace nova {

// Some X11 clients send the empty default rectangle until their text view
// finishes layout. The next CursorRectChanged event supplies the actual caret.
class PopupAnchor {
public:
    void reset() { last_.reset(); }

    template <typename Pointer>
    fcitx::Rect resolve(const fcitx::Rect &caret, const std::vector<std::pair<fcitx::Rect, int>> &screens,
                        Pointer pointer) {
        const auto valid = [&](const fcitx::Rect &rect) {
            if (!rect.left() && !rect.top()) {
                return false; // Some empty locations still carry a line height.
            }
            for (const auto &screen : screens) {
                if (screen.first.contains(rect.left(), rect.top()) && rect.width() <= screen.first.width() &&
                    rect.height() <= screen.first.height()) {
                    return true;
                }
            }
            return screens.empty();
        };
        if (valid(caret)) {
            last_ = caret;
        } else if (!last_ || !valid(*last_)) {
            last_ = pointer();
            if (!valid(*last_) && !screens.empty()) {
                const auto &screen = screens.front().first;
                last_->setPosition(screen.left() + screen.width() / 2,
                                   screen.top() + screen.height() / 2).setSize(0, 0);
            }
        }
        return *last_;
    }

private:
    std::optional<fcitx::Rect> last_;
};

} // namespace nova
