// Render a sample with the same renderer as the Fcitx candidate window.
// Only the chosen theme path is passed in. The preview has no input session.
#include "classic-panel.h"

#include <cstdio>
#include <memory>
#include <pango/pangocairo.h>

namespace {

cairo_status_t writePng(void *, const unsigned char *data, unsigned int size) {
    return std::fwrite(data, 1, size, stdout) == size ? CAIRO_STATUS_SUCCESS : CAIRO_STATUS_WRITE_ERROR;
}

} // namespace

int main(int argc, char **argv) {
    if (argc != 2) {
        std::fputs("Usage: nova-preview THEME.yaml > preview.png\n", stderr);
        return 2;
    }
    std::unique_ptr<PangoContext, decltype(&g_object_unref)> context(
        pango_font_map_create_context(pango_cairo_font_map_get_default()), g_object_unref);
    const NovaUIChoice choices[]{{"星宇"}, {"星雨"}, {"星域"}};
    const NovaUIBlock blocks[]{{.from = 0, .to = 6, .focused = 1, .word = {"星语"},
                                .alts = choices, .alt_count = 3, .page = "", .flags = ""},
                               {.from = 6, .to = 11, .word = {"输入"}, .page = "", .flags = ""},
                               {.from = 11, .to = 13, .word = {"法"}, .page = "", .flags = ""}};
    const NovaUIContent sample{.preedit = "星语输入法", .blocks = blocks, .block_count = 3,
                               .letters = "xingyushurufa", .cursor = 6};
    nova::ClassicPanel panel;
    const auto [width, height] = panel.update(sample, context.get(), false, argv[1]);
    if (width <= 0 || height <= 0 || width > 2048 || height > 1536) {
        return 1;
    }
    std::unique_ptr<cairo_surface_t, decltype(&cairo_surface_destroy)> surface(
        cairo_image_surface_create(CAIRO_FORMAT_ARGB32, width, height), cairo_surface_destroy);
    std::unique_ptr<cairo_t, decltype(&cairo_destroy)> canvas(cairo_create(surface.get()), cairo_destroy);
    panel.paint(canvas.get(), context.get());
    if (cairo_status(canvas.get()) != CAIRO_STATUS_SUCCESS) {
        return 1;
    }
    return cairo_surface_write_to_png_stream(surface.get(), writePng, nullptr) == CAIRO_STATUS_SUCCESS ? 0 : 1;
}
