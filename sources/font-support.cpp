#include "font-support.h"

#include <fcitx-utils/utf8.h>

namespace nova {

void FontSupport::refresh(const std::string &generation) {
    if (coverage_ && generation_ == generation) {
        return;
    }
    if (generation != generation_) {
        // A new set of user fonts has been published (or removed) by settings.
        FcInitReinitialize();
    }
    generation_ = generation;
    blocks_.clear();
    coverage_.reset(FcCharSetCreate());
    if (!coverage_) {
        return;
    }
    for (auto kind : {FcSetSystem, FcSetApplication}) {
        auto *set = FcConfigGetFonts(nullptr, kind);
        for (int i = 0; set && i < set->nfont; ++i) {
            FcCharSet *chars = nullptr;
            if (FcPatternGetCharSet(set->fonts[i], FC_CHARSET, 0, &chars) == FcResultMatch) {
                FcBool changed;
                FcCharSetMerge(coverage_.get(), chars, &changed);
            }
        }
    }
    // Keep the same samples as NovaFontSupport on macOS.
    static constexpr std::pair<char, FcChar32> probes[]{
        {'A', 0x3400}, {'B', 0x20974}, {'C', 0x2A7F2}, {'D', 0x2B740}, {'E', 0x2B820},
        {'F', 0x2CEB0}, {'I', 0x2EBF0}, {'G', 0x30000}, {'H', 0x31350}};
    for (const auto &[name, sample] : probes) {
        if (!FcCharSetHasChar(coverage_.get(), sample)) {
            if (!blocks_.empty()) {
                blocks_ += ',';
            }
            blocks_ += name;
        }
    }
}

bool FontSupport::missing(const char *text) const {
    if (!text || !coverage_) {
        return false;
    }
    const std::string_view view(text);
    if (!fcitx::utf8::validate(view)) {
        return false;
    }
    for (auto cp : fcitx::utf8::MakeUTF8CharRange(view)) {
        if (((cp >= 0x3400 && cp < 0x4E00) || (cp >= 0x20000 && cp <= 0x2EE5F) ||
             (cp >= 0x30000 && cp <= 0x323AF)) && !FcCharSetHasChar(coverage_.get(), cp)) {
            return true;
        }
    }
    return false;
}

} // namespace nova
