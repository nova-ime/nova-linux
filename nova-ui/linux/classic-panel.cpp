#include "classic-panel.h"

#include <algorithm>
#include <cmath>
#include <memory>
#include <fcitx-utils/standardpaths.h>
#include <pango/pangocairo.h>

namespace nova {
namespace {

struct TextLayout {
    explicit TextLayout(PangoContext *context, NovaUITheme *selectedTheme,
                        double size)
        : layout(pango_layout_new(context), [](PangoLayout *p) { g_object_unref(p); }),
          font(pango_font_description_new(), pango_font_description_free),
          theme(selectedTheme), bodySize(size) {
        pango_layout_set_single_paragraph_mode(layout.get(), true);
    }

    static bool isLatinCodepoint(gunichar ch) {
        return (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') ||
               (ch >= '0' && ch <= '9') ||
               (ch >= 0x00C0 && ch <= 0x024F && ch != 0x00D7 && ch != 0x00F7) ||
               (ch >= 0x1E00 && ch <= 0x1EFF);
    }

    void setText(const char *text, NovaUIFont role, double size,
                 PangoAttrList *extraAttrs = nullptr) {
        const bool body = role == NOVA_FONT_BODY;
        const char *face = nova_ui_theme_get(theme, "font/face");
        const char *mono = nova_ui_theme_get(theme, "font/mono");
        const char *latin = nova_ui_theme_get(theme, "font/latin");
        const std::string faceStr = face ? face : "";
        const std::string monoStr = mono ? mono : "";
        const std::string latinStr = latin ? latin : "";
        const std::string &chosen = body ? faceStr : monoStr;
        const char *family = chosen.empty() ? (body ? "Sans" : "Monospace") : chosen.c_str();
        pango_font_description_set_family(font.get(), family);
        pango_font_description_set_absolute_size(font.get(), size * PANGO_SCALE);
        pango_layout_set_font_description(layout.get(), font.get());
        pango_layout_set_text(layout.get(), text, -1);

        PangoAttrList *attrs = extraAttrs ? pango_attr_list_copy(extraAttrs) : nullptr;
        if (body && !latinStr.empty() && latinStr != faceStr) {
            const char *p = text;
            while (*p) {
                const gunichar ch = g_utf8_get_char(p);
                if (!isLatinCodepoint(ch)) {
                    p = g_utf8_next_char(p);
                    continue;
                }
                const char *start = p;
                p = g_utf8_next_char(p);
                while (*p) {
                    const gunichar nc = g_utf8_get_char(p);
                    if (!isLatinCodepoint(nc) && !(nc >= 0x0300 && nc <= 0x036F))
                        break;
                    p = g_utf8_next_char(p);
                }
                if (!attrs)
                    attrs = pango_attr_list_new();
                auto *fam = pango_attr_family_new(latinStr.c_str());
                fam->start_index = static_cast<unsigned int>(start - text);
                fam->end_index = static_cast<unsigned int>(p - text);
                pango_attr_list_insert(attrs, fam);
            }
        }
        pango_layout_set_attributes(layout.get(), attrs);
        if (attrs)
            pango_attr_list_unref(attrs);
    }

    static double measureV2(const char *text, NovaUIFont role, double fontSize, void *context) {
        auto &self = *static_cast<TextLayout *>(context);
        self.setText(text, role, fontSize);
        int width = 0;
        pango_layout_get_size(self.layout.get(), &width, nullptr);
        return pango_units_to_double(width);
    }

    std::unique_ptr<PangoLayout, void (*)(PangoLayout *)> layout;
    std::unique_ptr<PangoFontDescription, decltype(&pango_font_description_free)> font;
    NovaUITheme *theme;
    double bodySize;
};

void fill(cairo_t *canvas, NovaUIRect rect, double radius) {
    radius = std::clamp(radius, 0.0, std::min(rect.width, rect.height) / 2);
    cairo_new_sub_path(canvas);
    if (radius == 0) {
        cairo_rectangle(canvas, rect.x, rect.y, rect.width, rect.height);
    } else {
        constexpr double quarter = 1.5707963267948966;
        const double right = rect.x + rect.width;
        const double bottom = rect.y + rect.height;
        cairo_arc(canvas, right - radius, rect.y + radius, radius, -quarter, 0);
        cairo_arc(canvas, right - radius, bottom - radius, radius, 0, quarter);
        cairo_arc(canvas, rect.x + radius, bottom - radius, radius, quarter, 2 * quarter);
        cairo_arc(canvas, rect.x + radius, rect.y + radius, radius, 2 * quarter, 3 * quarter);
    }
    cairo_close_path(canvas);
    cairo_fill(canvas);
}

void setColor(cairo_t *canvas, const NovaUITheme *theme, NovaUIColor color) {
    double rgba[4];
    nova_ui_theme_color(theme, color, rgba);
    cairo_set_source_rgba(canvas, rgba[0], rgba[1], rgba[2], rgba[3]);
}

unsigned int utf8Byte(const char *text, int utf16) {
    const char *p = text;
    while (*p && utf16 > 0) {
        utf16 -= g_utf8_get_char(p) > 0xffff ? 2 : 1;
        p = g_utf8_next_char(p);
    }
    return static_cast<unsigned int>(p - text);
}

bool contains(const NovaUIRect &rect, double x, double y) {
    return x >= rect.x && y >= rect.y && x < rect.x + rect.width &&
           y < rect.y + rect.height;
}

} // namespace

ClassicPanel::Theme ClassicPanel::loadTheme(const char *filename) {
    using fcitx::StandardPaths;
    using fcitx::StandardPathsType;
    const auto relative = std::filesystem::path("nova-data/nova_themes") / filename;
    const auto path = StandardPaths::global().locate(StandardPathsType::PkgData, relative);
    auto *theme = path.empty() ? nullptr : nova_ui_theme_load(path.c_str());
    return {theme ? theme : nova_ui_theme_new(), nova_ui_theme_free};
}

ClassicPanel::ClassicPanel()
    : darkTheme_(loadTheme("dark.yaml")), lightTheme_(loadTheme("light.yaml")) {}

void ClassicPanel::reset() {
    hovered_ = nullptr;
    layout_.reset();
}

std::pair<int, int> ClassicPanel::update(const NovaUIContent &content,
                                        PangoContext *context, bool dark,
                                        const std::string &themePath) {
    std::error_code error;
    const auto time = themePath.empty() ? std::filesystem::file_time_type{}
                                        : std::filesystem::last_write_time(themePath, error);
    if (themePath != customPath_ || time != customTime_) {
        customPath_ = themePath;
        customTime_ = time;
        customTheme_.reset(themePath.empty() || error ? nullptr : nova_ui_theme_load(themePath.c_str()));
    }
    reset();
    dark_ = dark;
    NovaUIStyle style{};
    nova_ui_theme_style(activeTheme(), &style);
    TextLayout text(context, activeTheme(), style.font_size);
    NovaUILayoutOptions options{};
    options.max_width = 620;
    options.font_scale = 1.0;
    layout_.reset(nova_ui_layout_create_v2(&content, activeTheme(), &options, TextLayout::measureV2, &text));
    const auto &view = *nova_ui_layout_view(layout_.get());
    if (view.width == 0 || view.height == 0) {
        reset();
        return {0, 0};
    }
    return {static_cast<int>(std::ceil(view.width)),
            static_cast<int>(std::ceil(view.height))};
}

void ClassicPanel::paint(cairo_t *canvas, PangoContext *context) const {
    const auto &view = *nova_ui_layout_view(layout_.get());
    const auto *theme = activeTheme();
    NovaUIStyle style{};
    nova_ui_theme_style(theme, &style);
    cairo_save(canvas);
    cairo_set_operator(canvas, CAIRO_OPERATOR_CLEAR);
    cairo_paint(canvas);
    cairo_set_operator(canvas, CAIRO_OPERATOR_OVER);
    const auto *regions = nova_ui_layout_regions(layout_.get());
    if (regions && regions->has_backdrop) {
        setColor(canvas, theme, NOVA_COLOR_CARD);
        fill(canvas, regions->backdrop_rect, nova_ui_style_corner_radius(&style));
    } else if (view.card) {
        setColor(canvas, theme, NOVA_COLOR_CARD);
        fill(canvas, {0, 0, view.width, view.height}, nova_ui_style_corner_radius(&style));
    }
    for (int i = 0; i < view.link_count; ++i) {
        const auto &box = view.links[i];
        setColor(canvas, theme, box.color);
        fill(canvas, box.rect, box.radius);
    }
    if (view.path_count) {
        cairo_new_path(canvas);
        for (int i = 0; i < view.path_count; ++i) {
            const auto &seg = view.path[i];
            switch (seg.kind) {
            case NOVA_PATH_MOVE: cairo_move_to(canvas, seg.x, seg.y); break;
            case NOVA_PATH_LINE: cairo_line_to(canvas, seg.x, seg.y); break;
            case NOVA_PATH_CURVE:
                cairo_curve_to(canvas, seg.c1x, seg.c1y, seg.c2x, seg.c2y, seg.x, seg.y);
                break;
            }
        }
        cairo_set_line_width(canvas, 1);
        setColor(canvas, theme, NOVA_COLOR_BRANCH);
        cairo_stroke(canvas);
    }
    for (int i = 0; i < view.box_count; ++i) {
        const auto &box = view.boxes[i];
        const bool hovered = hovered_ && box.color == NOVA_COLOR_ALT_FILL &&
                             (hovered_->action == NOVA_ACTION_PIN ||
                              hovered_->action == NOVA_ACTION_SELECT) &&
                             contains(hovered_->rect, box.rect.x + box.rect.width / 2,
                                      box.rect.y + box.rect.height / 2);
        setColor(canvas, theme, hovered ? NOVA_COLOR_ALT_HOVER : box.color);
        fill(canvas, box.rect, box.radius);
    }

    TextLayout text(context, activeTheme(), style.font_size);
    for (int i = 0; i < view.run_count; ++i) {
        const auto &run = view.runs[i];
        PangoAttrList *hlAttrs = nullptr;
        if (run.hl_start >= 0 && run.hl_end > run.hl_start) {
            double rgba[4];
            nova_ui_theme_color(theme, run.hl_color, rgba);
            hlAttrs = pango_attr_list_new();
            auto *foreground = pango_attr_foreground_new(rgba[0] * 65535, rgba[1] * 65535,
                                                         rgba[2] * 65535);
            foreground->start_index = utf8Byte(run.text, run.hl_start);
            foreground->end_index = utf8Byte(run.text, run.hl_end);
            pango_attr_list_insert(hlAttrs, foreground);
        }
        text.setText(run.text, run.font, run.font_size, hlAttrs);
        if (hlAttrs) {
            pango_attr_list_unref(hlAttrs);
        }
        setColor(canvas, theme, run.color);
        cairo_move_to(canvas, run.x, run.baseline -
            pango_units_to_double(pango_layout_get_baseline(text.layout.get())));
        pango_cairo_show_layout(canvas, text.layout.get());
    }
    cairo_restore(canvas);
}

const NovaUIHit *ClassicPanel::hit(int x, int y) const {
    if (!layout_) {
        return nullptr;
    }
    const auto &view = *nova_ui_layout_view(layout_.get());
    for (int i = view.hit_count; i > 0; --i) {
        if (contains(view.hits[i - 1].rect, x, y)) {
            return &view.hits[i - 1];
        }
    }
    return nullptr;
}

bool ClassicPanel::hover(int x, int y) {
    const auto *next = hit(x, y);
    return std::exchange(hovered_, next) != next;
}

} // namespace nova
