#pragma once

#include <cairo.h>
#include <filesystem>
#include <memory>
#include <vector>

#include <nova_skin.h>

namespace nova {

// Keep the decoded images across keystrokes. The geometry changes on every
// composition, but the asset directory is immutable for an installed version.
class Skin {
public:
    static std::unique_ptr<Skin> load(const std::filesystem::path &theme);
    NovaSkinInsets arrange(const NovaUILayout *layout);
    unsigned int replaces() const;
    void paint(cairo_t *canvas, int layer) const;

private:
    using Surface = std::unique_ptr<cairo_surface_t, decltype(&cairo_surface_destroy)>;
    std::unique_ptr<NovaSkinSpec, decltype(&nova_skin_spec_free)> spec_{nullptr, nova_skin_spec_free};
    std::unique_ptr<NovaSkinPlanHandle, decltype(&nova_skin_plan_free)> plan_{nullptr, nova_skin_plan_free};
    std::vector<Surface> images_;
    std::vector<NovaSkinImageSize> sizes_;
};

} // namespace nova
