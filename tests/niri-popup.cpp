// SPDX-License-Identifier: GPL-3.0-or-later
#include "niri-popup.h"

#include <cassert>
#include <iostream>
#include <string>

int main() {
    using nova::satelliteOffset;
    auto measure = [](const std::string &size, int width, int height, bool focused = true) {
        return satelliteOffset(
            R"({"Ok":{"FocusedWindow":{"is_focused":)" + std::string(focused ? "true" : "false") +
                R"(,"title":"test","layout":{"window_size":)" + size + "}}}}",
            width, height);
    };
    // Same Qt client on Satellite 0.8.3, with fractional rounding.
    assert(measure("[625,780]", 625, 755) == 25);
    assert(measure("[496,619]", 620, 742) == 31);
    assert(measure("[411,513]", 616, 732) == 37);
    assert(measure("[400,400]", 800, 750) == 50);
    assert(measure("[1280,800]", 1280, 800) == 0);
    assert(measure("[625,780]", 625, 755, false) == 0);
    assert(measure("[625,780]", 625, 760) == 0);
    assert(measure("[625,780]", 625, 0) == 0);
    assert(measure("[100,100]", 500, 375) == 0);
    assert(measure("[0,780]", 625, 755) == 0);
    assert(measure("[625,-1]", 625, 755) == 0);
    assert(measure("[625]", 625, 755) == 0);
    assert(measure(R"([625,"780"])", 625, 755) == 0);
    assert(satelliteOffset(R"({"Ok":{"FocusedWindow":null}})", 625, 755) == 0);
    assert(satelliteOffset(R"({"Err":"unsupported"})", 625, 755) == 0);
    assert(satelliteOffset("partial", 625, 755) == 0);
    std::cout << "Niri popup geometry and fallback checks passed.\n";
}
