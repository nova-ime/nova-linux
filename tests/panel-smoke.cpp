#include "classic-panel.h"
#include "popup-anchor.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <pango/pangocairo.h>
#include <set>

int main(int argc, char **argv) {
    assert(argc > 1);
    nova::PopupAnchor anchor;
    int queries = 0;
    const auto pointer = [&] { ++queries; return fcitx::Rect(220, 150, 220, 150); };
    const fcitx::Rect missing;
    const fcitx::Rect first(72, 40, 72, 60);
    const fcitx::Rect topLeft(0, 0, 0, 16);
    const std::vector<std::pair<fcitx::Rect, int>> screens{{fcitx::Rect(0, 0, 800, 600), 96}};
    assert(anchor.resolve(missing, screens, pointer).left() == 220);
    assert(anchor.resolve(missing, screens, pointer).top() == 150 && queries == 1);
    assert(anchor.resolve(first, screens, pointer) == first);
    assert(anchor.resolve(missing, screens, pointer) == first);
    assert(anchor.resolve(topLeft, screens, pointer) == first);
    assert(anchor.resolve(fcitx::Rect(-1, -1, -1, -1), screens, pointer) == first);
    anchor.reset();
    assert(anchor.resolve(topLeft, screens, pointer).left() == 220 && queries == 2);
    anchor.reset();
    assert(anchor.resolve(missing, screens, [&] { return missing; }) == fcitx::Rect(400, 300, 400, 300));
    auto *context = pango_font_map_create_context(pango_cairo_font_map_get_default());
    const NovaUIChoice alts[]{{"星宇"}, {"星雨"}, {"星域"}};
    NovaUIBlock blocks[]{{.from = 0, .to = 6, .focused = 1, .word = {"星语"},
                          .alts = alts, .alt_count = 3, .page = "", .flags = ""},
                         {.from = 6, .to = 11, .word = {"输入"}, .page = "", .flags = ""},
                         {.from = 11, .to = 13, .word = {"法"}, .page = "", .flags = ""}};
    const NovaUIContent content{.preedit = "", .blocks = blocks, .block_count = 3,
                                .letters = "xingyushurufa", .cursor = 6};
    for (int i = 1; i < argc; ++i) {
        auto path = std::filesystem::path(argv[i]);
        auto dir = path.parent_path();
        if (std::filesystem::exists(dir / "skin.yaml")) {
            assert(nova::Skin::load(path));
            assert(!nova::Skin::load(dir.parent_path() / "changed" / dir.filename() / "theme.yaml"));
        }
        nova::ClassicPanel panel;
        const auto [width, height] = panel.update(content, context, false, path);
        assert(width > 0 && height > 0 && width < 2000 && height < 2000);
        std::set<int> choices;
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                if (const auto *hit = panel.hit(x, y); hit && hit->action == NOVA_ACTION_PIN) {
                    choices.insert(hit->value);
                }
            }
        }
        assert(choices == std::set<int>({1, 2, 3}));
        assert(!panel.hit(-1, -1) && !panel.hit(width, height));
        for (double scale : {1., 1.25, 1.5, 2.}) {
            auto *surface = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, std::ceil(scale * width),
                                                       std::ceil(scale * height));
            cairo_surface_set_device_scale(surface, scale, scale);
            auto *canvas = cairo_create(surface);
            panel.paint(canvas, context);
            assert(cairo_status(canvas) == CAIRO_STATUS_SUCCESS);
            cairo_destroy(canvas);
            cairo_surface_flush(surface);
            const auto *pixels = cairo_image_surface_get_data(surface);
            const auto size = cairo_image_surface_get_stride(surface) * cairo_image_surface_get_height(surface);
            assert(std::any_of(pixels, pixels + size, [](auto c) { return c != 0; }));
            if (dir.parent_path().filename() == "smoke-components") {
                auto *argb = reinterpret_cast<const uint32_t *>(pixels);
                for (uint32_t color : {0xff123456u, 0xff654321u, 0xff2198abu, 0xffef3456u}) {
                    assert(std::count(argb, argb + size / sizeof(*argb), color) > 8);
                }
            }
            const auto filename = "panel-" + std::to_string(i) + "-" + std::to_string(int(scale * 100)) + ".png";
            assert(cairo_surface_write_to_png(surface, filename.c_str()) == CAIRO_STATUS_SUCCESS);
            cairo_surface_destroy(surface);
        }
        panel.reset();
        assert(!panel.visible() && !panel.hit(0, 0));
        std::cout << "Nova skin " << i << ": " << width << "x" << height
                  << ", four scales and hit testing passed.\n";
    }
    g_object_unref(context);
}
