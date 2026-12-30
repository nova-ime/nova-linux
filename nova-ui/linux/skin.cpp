#include "skin.h"

#include <cmath>
#include <cstring>
#include <fcntl.h>
#include <glib.h>
#include <string_view>
#include <sys/stat.h>
#include <unistd.h>
#include <yaml-cpp/yaml.h>

namespace nova {
namespace {

struct File {
    int fd;
    ~File() {
        if (fd >= 0) {
            close(fd);
        }
    }
};

std::string readFile(int directory, const std::string &name, size_t limit) {
    if (name.empty() || name.find('/') != std::string::npos) {
        return {};
    }
    File file{openat(directory, name.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)};
    struct stat info{};
    if (file.fd < 0 || fstat(file.fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_size <= 0 || static_cast<size_t>(info.st_size) > limit) {
        return {};
    }
    std::string bytes(info.st_size, '\0');
    for (size_t offset = 0; offset < bytes.size();) {
        const auto n = read(file.fd, bytes.data() + offset, bytes.size() - offset);
        if (n <= 0) {
            return {};
        }
        offset += n;
    }
    return bytes;
}

std::string digest(const std::string &data) {
    std::unique_ptr<char, decltype(&g_free)> hash(
        g_compute_checksum_for_data(G_CHECKSUM_SHA256,
                                    reinterpret_cast<const guchar *>(data.data()), data.size()), g_free);
    return hash.get();
}

cairo_status_t readPng(void *context, unsigned char *data, unsigned int length) {
    auto &input = *static_cast<std::string_view *>(context);
    if (input.size() < length) {
        return CAIRO_STATUS_READ_ERROR;
    }
    std::memcpy(data, input.data(), length);
    input.remove_prefix(length);
    return CAIRO_STATUS_SUCCESS;
}

// Reject oversized images before asking Cairo to allocate the decoded surface.
int pngEdge(const char *bytes) {
    guint32 value;
    std::memcpy(&value, bytes, sizeof(value));
    value = GUINT32_FROM_BE(value);
    return value <= NOVA_SKIN_MAX_EDGE ? static_cast<int>(value) : 0;
}

} // namespace

std::unique_ptr<Skin> Skin::load(const std::filesystem::path &theme) {
    const auto directory = theme.parent_path();
    if (theme.filename() != "theme.yaml" || directory.filename().string().size() != 64) {
        return {};
    }
    File root{open(directory.c_str(), O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)};
    if (root.fd < 0) {
        return {};
    }
    const auto manifest = readFile(root.fd, "manifest.yaml", 65536);
    if (manifest.empty() || digest(manifest) != directory.filename()) {
        return {};
    }
    try {
        const auto metadata = YAML::Load(manifest);
        if (metadata["type"].as<std::string>() != "theme" || !metadata["files"].IsMap()) {
            return {};
        }
        const auto hashes = metadata["files"];
        auto verified = [&](const std::string &name, size_t limit) {
            auto bytes = readFile(root.fd, name, limit);
            if (bytes.empty() || digest(bytes) != hashes[name].as<std::string>("")) {
                return std::string{};
            }
            return bytes;
        };
        auto yaml = verified("skin.yaml", NOVA_SKIN_MAX_BYTES);
        if (yaml.empty() || verified("theme.yaml", 65536).empty()) {
            return {};
        }
        auto skin = std::make_unique<Skin>();
        skin->spec_.reset(nova_skin_spec_parse(yaml.c_str(), nullptr, 0));
        if (!skin->spec_) {
            return {};
        }
        size_t remaining = 8 * 1024 * 1024;
        int pixels = NOVA_SKIN_MAX_TOTAL_PIXELS;
        for (int i = 0; i < nova_skin_spec_image_count(skin->spec_.get()); ++i) {
            const auto png = verified(nova_skin_spec_image_name(skin->spec_.get(), i), remaining);
            if (png.size() < 24 || png.compare(0, 8, "\x89PNG\r\n\x1a\n") != 0 ||
                png.compare(12, 4, "IHDR") != 0) {
                return {};
            }
            const int w = pngEdge(png.data() + 16);
            const int h = pngEdge(png.data() + 20);
            if (!w || !h || w * h > pixels) {
                return {};
            }
            remaining -= png.size();
            pixels -= w * h;
            std::string_view input(png);
            Surface surface(cairo_image_surface_create_from_png_stream(readPng, &input), cairo_surface_destroy);
            if (cairo_surface_status(surface.get()) != CAIRO_STATUS_SUCCESS ||
                cairo_image_surface_get_width(surface.get()) != w ||
                cairo_image_surface_get_height(surface.get()) != h) {
                return {};
            }
            skin->images_.push_back(std::move(surface));
            skin->sizes_.push_back({w, h});
        }
        return skin;
    } catch (const YAML::Exception &) {
        return {};
    }
}

NovaSkinInsets Skin::arrange(const NovaUILayout *layout) {
    int count = 0;
    const auto *chips = nova_ui_layout_chips(layout, &count);
    plan_.reset(nova_skin_arrange_v2(spec_.get(), sizes_.data(), sizes_.size(),
                                     nova_ui_layout_regions(layout), chips, count));
    return plan_ ? nova_skin_plan_view(plan_.get())->extra : NovaSkinInsets{};
}

unsigned int Skin::replaces() const {
    return plan_ ? nova_skin_plan_view(plan_.get())->replaces : 0;
}

void Skin::paint(cairo_t *canvas, int layer) const {
    if (!plan_) {
        return;
    }
    const auto &plan = *nova_skin_plan_view(plan_.get());
    for (int i = 0; i < plan.cmd_count; ++i) {
        const auto &cmd = plan.cmds[i];
        if (cmd.z_layer != layer) {
            continue;
        }
        const auto &src = cmd.src_rect;
        auto dst = cmd.dst_rect;
        cairo_save(canvas);
        if (cmd.is_frame_patch) {
            // Round both shared edges in device space so fractional scaling
            // does not expose hairline seams between nine-slice patches.
            double right = dst.x + dst.width, bottom = dst.y + dst.height;
            auto snap = [&](double &x, double &y) {
                cairo_user_to_device(canvas, &x, &y);
                double sx, sy;
                cairo_surface_get_device_scale(cairo_get_target(canvas), &sx, &sy);
                x = std::round(x * sx) / sx;
                y = std::round(y * sy) / sy;
                cairo_device_to_user(canvas, &x, &y);
            };
            snap(dst.x, dst.y);
            snap(right, bottom);
            dst.width = right - dst.x;
            dst.height = bottom - dst.y;
            cairo_set_antialias(canvas, CAIRO_ANTIALIAS_NONE);
        }
        if (dst.width > 0 && dst.height > 0) {
            cairo_rectangle(canvas, dst.x, dst.y, dst.width, dst.height);
            cairo_clip(canvas);
            cairo_translate(canvas, dst.x, dst.y);
            cairo_scale(canvas, dst.width / src.width, dst.height / src.height);
            cairo_set_source_surface(canvas, images_[cmd.image_index].get(), -src.x, -src.y);
            cairo_pattern_set_extend(cairo_get_source(canvas), CAIRO_EXTEND_PAD);
            cairo_paint_with_alpha(canvas, cmd.opacity);
        }
        cairo_restore(canvas);
    }
}

} // namespace nova
