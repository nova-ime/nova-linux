#pragma once

#include <memory>
#include <filesystem>
#include <string>
#include <utility>
#include <cairo.h>
#include <pango/pango-layout.h>
#include <nova_ui.h>
#include "skin.h"

namespace nova {

class ClassicPanel {
public:
    ClassicPanel();
    void reset();
    std::pair<int, int> update(const NovaUIContent &content,
                               PangoContext *context, bool dark, const std::string &themePath);
    bool visible() const { return layout_ != nullptr; }
    void paint(cairo_t *canvas, PangoContext *context) const;
    const NovaUIHit *hit(int x, int y) const;
    bool hover(int x, int y);

private:
    using Theme = std::unique_ptr<NovaUITheme, decltype(&nova_ui_theme_free)>;
    using Layout = std::unique_ptr<NovaUILayout, decltype(&nova_ui_layout_free)>;

    static Theme loadTheme(const char *filename);
    NovaUITheme *activeTheme() const { return customTheme_ ? customTheme_.get() : (dark_ ? darkTheme_.get() : lightTheme_.get()); }

    Theme darkTheme_;
    Theme lightTheme_;
    Theme customTheme_{nullptr, nova_ui_theme_free};
    std::string customPath_;
    std::filesystem::file_time_type customTime_{};
    Layout layout_{nullptr, nova_ui_layout_free};
    std::unique_ptr<Skin> skin_;
    NovaSkinInsets padding_{};
    bool dark_ = true;
    const NovaUIHit *hovered_ = nullptr;
};

} // namespace nova
