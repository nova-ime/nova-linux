// 静态皮肤（L3 Skin）的纯数学解析与几何规划。
// 零平台依赖、零文件/图片解码依赖；与 layout.cc 一样关闭浮点融合以保持三端与工坊像素一致。
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
#include <algorithm>
#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <map>
#include <memory>
#include <set>
#include <sstream>
#include <string>
#include <vector>

#include "../include/nova_skin.h"

namespace {

void WriteError(char* buf, size_t cap, const std::string& msg) {
  if (!buf || cap == 0) return;
  const size_t n = std::min(msg.size(), cap - 1);
  std::memcpy(buf, msg.data(), n);
  buf[n] = '\0';
}

bool ValidUtf8(const char* s, size_t len) {
  size_t i = 0;
  while (i < len) {
    const unsigned char c = static_cast<unsigned char>(s[i]);
    if (c == 0) return false;
    if (c < 0x80) {
      i++;
    } else if ((c & 0xE0) == 0xC0) {
      if (i + 1 >= len || (s[i + 1] & 0xC0) != 0x80) return false;
      const unsigned int cp = ((c & 0x1F) << 6) | (static_cast<unsigned char>(s[i + 1]) & 0x3F);
      if (cp < 0x80) return false;
      i += 2;
    } else if ((c & 0xF0) == 0xE0) {
      if (i + 2 >= len || (s[i + 1] & 0xC0) != 0x80 || (s[i + 2] & 0xC0) != 0x80) return false;
      const unsigned int cp = ((c & 0x0F) << 12) | ((static_cast<unsigned char>(s[i + 1]) & 0x3F) << 6) |
                              (static_cast<unsigned char>(s[i + 2]) & 0x3F);
      if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) return false;
      i += 3;
    } else if ((c & 0xF8) == 0xF0) {
      if (i + 3 >= len || (s[i + 1] & 0xC0) != 0x80 || (s[i + 2] & 0xC0) != 0x80 || (s[i + 3] & 0xC0) != 0x80)
        return false;
      const unsigned int cp = ((c & 0x07) << 18) | ((static_cast<unsigned char>(s[i + 1]) & 0x3F) << 12) |
                              ((static_cast<unsigned char>(s[i + 2]) & 0x3F) << 6) |
                              (static_cast<unsigned char>(s[i + 3]) & 0x3F);
      if (cp < 0x10000 || cp > 0x10FFFF) return false;
      i += 4;
    } else {
      return false;
    }
  }
  return true;
}

std::string Trim(const std::string& s) {
  size_t a = s.find_first_not_of(" \t\r");
  if (a == std::string::npos) return "";
  size_t b = s.find_last_not_of(" \t\r");
  return s.substr(a, b - a + 1);
}

std::string Lower(std::string s) {
  for (char& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
  return s;
}

std::string StripComment(const std::string& raw, bool* quote_ok) {
  *quote_ok = true;
  char quote = 0;
  for (size_t i = 0; i < raw.size(); i++) {
    const char c = raw[i];
    if (quote) {
      if (quote == '"' && c == '\\' && i + 1 < raw.size()) {
        i++;
      } else if (quote == '\'' && c == '\'' && i + 1 < raw.size() && raw[i + 1] == '\'') {
        i++;
      } else if (c == quote) {
        quote = 0;
      }
    } else {
      if (c == '"' || c == '\'') {
        quote = c;
      } else if (c == '#' && (i == 0 || raw[i - 1] == ' ' || raw[i - 1] == '\t')) {
        return raw.substr(0, i);
      }
    }
  }
  if (quote) *quote_ok = false;
  return raw;
}

bool Unquote(const std::string& raw, std::string* out) {
  const std::string s = Trim(raw);
  if (s.empty()) {
    *out = "";
    return true;
  }
  if (s[0] == '"' || s[0] == '\'') {
    const char q = s[0];
    std::string res;
    for (size_t i = 1; i < s.size(); i++) {
      if (q == '"' && s[i] == '\\' && i + 1 < s.size()) {
        res += s[++i];
      } else if (q == '\'' && s[i] == '\'' && i + 1 < s.size() && s[i + 1] == '\'') {
        res += '\'';
        i++;
      } else if (s[i] == q) {
        if (i + 1 != s.size()) return false;
        *out = res;
        return true;
      } else {
        res += s[i];
      }
    }
    return false;
  }
  *out = s;
  return true;
}

bool ParseBoundedInt(const std::string& raw, int low, int high, int* out) {
  std::string s;
  if (!Unquote(raw, &s) || s.empty()) return false;
  int v = 0;
  const char* end = s.data() + s.size();
  auto r = std::from_chars(s.data(), end, v);
  if (r.ec != std::errc{} || r.ptr != end || v < low || v > high) return false;
  *out = v;
  return true;
}

bool SplitFlow(const std::string& inside, std::vector<std::string>* items) {
  items->clear();
  std::string cur;
  char quote = 0;
  int depth = 0;
  for (size_t i = 0; i < inside.size(); i++) {
    const char c = inside[i];
    if (quote) {
      cur += c;
      if (quote == '"' && c == '\\' && i + 1 < inside.size()) {
        cur += inside[++i];
      } else if (quote == '\'' && c == '\'' && i + 1 < inside.size() && inside[i + 1] == '\'') {
        cur += inside[++i];
      } else if (c == quote) {
        quote = 0;
      }
    } else if (c == '"' || c == '\'') {
      quote = c;
      cur += c;
    } else if (c == '[' || c == '{') {
      depth++;
      cur += c;
    } else if (c == ']' || c == '}') {
      depth--;
      if (depth < 0) return false;
      cur += c;
    } else if (c == ',' && depth == 0) {
      items->push_back(Trim(cur));
      cur.clear();
    } else {
      cur += c;
    }
  }
  if (quote || depth != 0) return false;
  const std::string tail = Trim(cur);
  if (!tail.empty() || !items->empty()) items->push_back(tail);
  return true;
}

bool ParseIntInsets(const std::string& raw, int max_val, NovaSkinInsets* out) {
  const std::string s = Trim(raw);
  if (s.size() < 2 || s.front() != '[' || s.back() != ']') return false;
  std::vector<std::string> parts;
  if (!SplitFlow(s.substr(1, s.size() - 2), &parts) || parts.size() != 4) return false;
  int v[4];
  for (int i = 0; i < 4; i++) {
    if (!ParseBoundedInt(parts[i], 0, max_val, &v[i])) return false;
  }
  out->left = v[0];
  out->top = v[1];
  out->right = v[2];
  out->bottom = v[3];
  return true;
}

bool IsWinReservedName(const std::string& name) {
  const size_t dot = name.find('.');
  const std::string stem = Lower(dot == std::string::npos ? name : name.substr(0, dot));
  if (stem == "con" || stem == "prn" || stem == "aux" || stem == "nul") return true;
  if (stem.size() == 4 && (stem.compare(0, 3, "com") == 0 || stem.compare(0, 3, "lpt") == 0) &&
      stem[3] >= '1' && stem[3] <= '9') {
    return true;
  }
  return false;
}

bool ValidPngFileName(const std::string& name) {
  if (name.empty() || name.size() > 128) return false;
  const unsigned char first = static_cast<unsigned char>(name[0]);
  if (!std::isalnum(first)) return false;
  for (char ch : name) {
    const unsigned char c = static_cast<unsigned char>(ch);
    if (!std::isalnum(c) && ch != '.' && ch != '_' && ch != '-') return false;
  }
  if (IsWinReservedName(name)) return false;
  if (name.size() < 5) return false;
  return Lower(name.substr(name.size() - 4)) == ".png";
}

bool ParseInlineMap(const std::string& raw, std::map<std::string, std::string>* out) {
  out->clear();
  const std::string s = Trim(raw);
  if (s.size() < 2 || s.front() != '{' || s.back() != '}') return false;
  std::vector<std::string> pairs;
  if (!SplitFlow(s.substr(1, s.size() - 2), &pairs)) return false;
  for (const std::string& item : pairs) {
    if (item.empty()) return false;
    const size_t colon = item.find(':');
    if (colon == std::string::npos) return false;
    std::string k, v;
    if (!Unquote(item.substr(0, colon), &k) || !Unquote(item.substr(colon + 1), &v) || k.empty()) return false;
    if (out->count(k)) return false;  // 不允许重复键
    (*out)[k] = v;
  }
  return !out->empty();
}

struct SkinSlot {
  bool present = false;
  int image_index = -1;
  NovaSkinInsets slice{};
  NovaSkinInsets padding{};
  int opacity = 100;
};

constexpr const char* kComponentSlotNames[] = {
    "preedit_skin",    "candidates_skin", "chip_skin",       "chip_blue_skin",
    "chip_purple_skin", "chip_orange_skin", "chip_green_skin", "chip_focus_skin",
};

bool IsComponentSlotKey(const std::string& key) {
  for (const char* name : kComponentSlotNames) {
    if (key == name) return true;
  }
  return false;
}

}  // namespace

struct NovaSkinSpec {
  int version = 1;
  bool has_frame = false;
  int frame_image_index = -1;
  NovaSkinWrap wrap = NOVA_SKIN_WRAP_PANEL;
  NovaSkinInsets slice{};
  NovaSkinInsets frame_padding{};
  int min_width = 0;
  int frame_height = 0;
  std::vector<std::string> images;  // 有外框时 images[0] 为 frame
  std::vector<NovaSkinDecorationInfo> decorations;
  SkinSlot preedit_skin;
  SkinSlot candidates_skin;
  SkinSlot chip_skin;
  SkinSlot chip_tone_skins[5];  // 下标对应 NovaUIChipTone 0..4

  int InternImage(const std::string& name) {
    for (size_t i = 0; i < images.size(); i++) {
      if (images[i] == name) return static_cast<int>(i);
    }
    images.push_back(name);
    return static_cast<int>(images.size() - 1);
  }

  SkinSlot* SlotByName(const std::string& key) {
    if (key == "preedit_skin") return &preedit_skin;
    if (key == "candidates_skin") return &candidates_skin;
    if (key == "chip_skin") return &chip_skin;
    if (key == "chip_blue_skin") return &chip_tone_skins[NOVA_CHIP_TONE_BLUE];
    if (key == "chip_purple_skin") return &chip_tone_skins[NOVA_CHIP_TONE_PURPLE];
    if (key == "chip_orange_skin") return &chip_tone_skins[NOVA_CHIP_TONE_ORANGE];
    if (key == "chip_green_skin") return &chip_tone_skins[NOVA_CHIP_TONE_GREEN];
    if (key == "chip_focus_skin") return &chip_tone_skins[NOVA_CHIP_TONE_FOCUS];
    return nullptr;
  }
};

struct NovaSkinPlanHandle {
  std::vector<NovaSkinDrawCmd> cmds;
  NovaSkinPlan view{};
};

extern "C" {

NovaSkinSpec* nova_skin_spec_parse(const char* yaml, char* error_buf, size_t error_cap) {
  WriteError(error_buf, error_cap, "");
  if (!yaml) {
    WriteError(error_buf, error_cap, "skin.yaml 为空");
    return nullptr;
  }
  const size_t len = std::strlen(yaml);
  if (len == 0 || len > NOVA_SKIN_MAX_BYTES) {
    WriteError(error_buf, error_cap, "skin.yaml 大小超出限制（1..16384 字节）");
    return nullptr;
  }
  if (!ValidUtf8(yaml, len)) {
    WriteError(error_buf, error_cap, "skin.yaml 不是合法 UTF-8");
    return nullptr;
  }

  std::string text(yaml, len);
  if (text.size() >= 3 && text.compare(0, 3, "\xEF\xBB\xBF") == 0) text = text.substr(3);

  std::istringstream in(text);
  std::string line;
  bool in_decorations = false;
  std::set<std::string> seen;
  std::string frame_name;
  std::vector<std::string> raw_decorations;
  std::map<std::string, std::string> raw_component_slots;
  auto spec = std::make_unique<NovaSkinSpec>();
  bool has_version = false, has_slice = false, has_frame = false;

  int line_no = 0;
  auto fail = [&](const std::string& msg) -> NovaSkinSpec* {
    WriteError(error_buf, error_cap, "第 " + std::to_string(line_no) + " 行：" + msg);
    return nullptr;
  };

  while (std::getline(in, line)) {
    line_no++;
    bool qok = true;
    const std::string no_comment = StripComment(line, &qok);
    if (!qok) return fail("引号没有闭合");
    const std::string trimmed = Trim(no_comment);
    if (trimmed.empty()) continue;

    const bool indented = !no_comment.empty() && (no_comment[0] == ' ' || no_comment[0] == '\t');
    if (indented) {
      if (!in_decorations || trimmed[0] != '-') return fail("不合法的缩进行");
      const std::string item = Trim(trimmed.substr(1));
      raw_decorations.push_back(item);
      if (raw_decorations.size() > NOVA_SKIN_MAX_DECORATIONS) return fail("decorations 不能超过 16 项");
      continue;
    }

    in_decorations = false;
    const size_t colon = trimmed.find(':');
    if (colon == std::string::npos) return fail("缺少冒号");
    std::string key;
    if (!Unquote(trimmed.substr(0, colon), &key) || key.empty()) return fail("键名不合法");
    const std::string val_raw = Trim(trimmed.substr(colon + 1));

    // 规范化互斥别名检查
    const std::string canonical = (key == "padding") ? "frame_padding" : (key == "layout") ? "wrap" : key;
    if (seen.count(canonical)) return fail("重复字段：" + key);
    seen.insert(canonical);

    if (key == "version") {
      int v = 0;
      if (!ParseBoundedInt(val_raw, 1, 2, &v)) return fail("version 必须为 1 或 2");
      spec->version = v;
      has_version = true;
    } else if (key == "wrap") {
      std::string v;
      if (!Unquote(val_raw, &v) || (v != "panel" && v != "main_row")) return fail("wrap 只能是 panel 或 main_row");
      spec->wrap = (v == "main_row") ? NOVA_SKIN_WRAP_MAIN_ROW : NOVA_SKIN_WRAP_PANEL;
    } else if (key == "layout") {
      std::string v;
      if (!Unquote(val_raw, &v) || (v != "classic" && v != "layered"))
        return fail("layout 别名只能是 classic 或 layered");
      spec->wrap = (v == "layered") ? NOVA_SKIN_WRAP_MAIN_ROW : NOVA_SKIN_WRAP_PANEL;
    } else if (key == "frame") {
      if (!Unquote(val_raw, &frame_name) || !ValidPngFileName(frame_name)) return fail("frame 必须是合法 PNG 文件名");
      has_frame = true;
    } else if (key == "slice") {
      if (!ParseIntInsets(val_raw, NOVA_SKIN_MAX_EDGE, &spec->slice)) return fail("slice 必须为 4 个 0..2048 整数");
      has_slice = true;
    } else if (key == "frame_padding" || key == "padding") {
      if (!ParseIntInsets(val_raw, 256, &spec->frame_padding)) return fail("frame_padding 必须为 4 个 0..256 整数");
    } else if (key == "min_width") {
      if (!ParseBoundedInt(val_raw, 0, NOVA_SKIN_MAX_EDGE, &spec->min_width))
        return fail("min_width 必须为 0..2048 整数");
    } else if (key == "frame_height") {
      if (!ParseBoundedInt(val_raw, 0, NOVA_SKIN_MAX_EDGE, &spec->frame_height))
        return fail("frame_height 必须为 0..2048 整数");
    } else if (key == "decorations") {
      if (val_raw.empty()) {
        in_decorations = true;
      } else if (val_raw == "[]") {
        in_decorations = false;
      } else {
        return fail("decorations 应为多行列表或 []");
      }
    } else if (IsComponentSlotKey(key)) {
      raw_component_slots[key] = val_raw;
    } else {
      return fail("未知字段：" + key);
    }
  }

  if (!has_version) {
    WriteError(error_buf, error_cap, "缺少必填字段 version");
    return nullptr;
  }
  if (spec->version == 1) {
    if (!raw_component_slots.empty()) {
      WriteError(error_buf, error_cap, "部件皮肤槽位需要 version: 2");
      return nullptr;
    }
    if (!has_frame) {
      WriteError(error_buf, error_cap, "缺少必填字段 frame");
      return nullptr;
    }
    if (!has_slice) {
      WriteError(error_buf, error_cap, "缺少必填字段 slice");
      return nullptr;
    }
  } else {
    if (has_frame != has_slice) {
      WriteError(error_buf, error_cap, "frame 与 slice 必须同时指定");
      return nullptr;
    }
    if (!has_frame && raw_component_slots.empty()) {
      WriteError(error_buf, error_cap, "version 2 至少需要 frame 或一个部件皮肤槽位");
      return nullptr;
    }
  }

  // 有外框时下标 0 永远是 frame
  if (has_frame) {
    spec->has_frame = true;
    spec->frame_image_index = spec->InternImage(frame_name);
  }

  // 解析 v2 部件九宫格槽位（按固定顺序 intern 图片保证确定性）
  static const std::set<std::string> kSlotKeys = {"image", "slice", "padding", "opacity"};
  for (const char* slot_name : kComponentSlotNames) {
    auto it = raw_component_slots.find(slot_name);
    if (it == raw_component_slots.end()) continue;
    std::map<std::string, std::string> f;
    if (!ParseInlineMap(it->second, &f)) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 不是合法单行映射");
      return nullptr;
    }
    for (const auto& kv : f) {
      if (!kSlotKeys.count(kv.first)) {
        WriteError(error_buf, error_cap, std::string(slot_name) + " 含未知字段：" + kv.first);
        return nullptr;
      }
    }
    if (!f.count("image") || !ValidPngFileName(f["image"])) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 缺少合法 image");
      return nullptr;
    }
    if (!f.count("slice")) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 缺少必填字段 slice");
      return nullptr;
    }
    SkinSlot* slot = spec->SlotByName(slot_name);
    slot->present = true;
    slot->image_index = spec->InternImage(f["image"]);
    if (!ParseIntInsets(f["slice"], NOVA_SKIN_MAX_EDGE, &slot->slice)) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 的 slice 必须为 4 个 0..2048 整数");
      return nullptr;
    }
    if (f.count("padding") && !ParseIntInsets(f["padding"], 256, &slot->padding)) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 的 padding 必须为 4 个 0..256 整数");
      return nullptr;
    }
    if (f.count("opacity") && !ParseBoundedInt(f["opacity"], 0, 100, &slot->opacity)) {
      WriteError(error_buf, error_cap, std::string(slot_name) + " 的 opacity 必须为 0..100 整数");
      return nullptr;
    }
  }

  static const std::set<std::string> kDecoKeys = {
      "image", "side", "mode", "layer", "width", "x", "y", "opacity", "spacing", "count", "avoid"};
  for (size_t idx = 0; idx < raw_decorations.size(); idx++) {
    std::map<std::string, std::string> f;
    if (!ParseInlineMap(raw_decorations[idx], &f)) {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] 不是合法单行映射");
      return nullptr;
    }
    for (const auto& kv : f) {
      if (!kDecoKeys.count(kv.first)) {
        WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] 含未知字段：" + kv.first);
        return nullptr;
      }
    }
    auto get = [&](const char* k, const char* def) -> std::string {
      auto it = f.find(k);
      return it == f.end() ? std::string(def) : it->second;
    };

    if (!f.count("image") || !ValidPngFileName(f["image"])) {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] 缺少合法 image");
      return nullptr;
    }
    if (!f.count("side")) {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] 缺少 side");
      return nullptr;
    }

    NovaSkinDecorationInfo d{};
    d.image_index = spec->InternImage(f["image"]);

    const std::string& side = f["side"];
    if (side == "left") d.side = NOVA_SKIN_SIDE_LEFT;
    else if (side == "right") d.side = NOVA_SKIN_SIDE_RIGHT;
    else if (side == "top") d.side = NOVA_SKIN_SIDE_TOP;
    else if (side == "bottom") d.side = NOVA_SKIN_SIDE_BOTTOM;
    else {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] side 无效");
      return nullptr;
    }

    const std::string mode = get("mode", "center");
    if (mode == "start") d.mode = NOVA_SKIN_MODE_START;
    else if (mode == "center") d.mode = NOVA_SKIN_MODE_CENTER;
    else if (mode == "end") d.mode = NOVA_SKIN_MODE_END;
    else if (mode == "repeat") d.mode = NOVA_SKIN_MODE_REPEAT;
    else if (mode == "space-between") d.mode = NOVA_SKIN_MODE_SPACE_BETWEEN;
    else if (mode == "stretch") d.mode = NOVA_SKIN_MODE_STRETCH;
    else {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] mode 无效");
      return nullptr;
    }
    if ((d.side == NOVA_SKIN_SIDE_LEFT || d.side == NOVA_SKIN_SIDE_RIGHT) &&
        d.mode != NOVA_SKIN_MODE_START && d.mode != NOVA_SKIN_MODE_CENTER && d.mode != NOVA_SKIN_MODE_END) {
      WriteError(error_buf, error_cap, "left/right 装饰仅支持 start/center/end");
      return nullptr;
    }

    const std::string layer = get("layer", "foreground");
    if (layer == "background") d.layer = NOVA_SKIN_LAYER_BACKGROUND;
    else if (layer == "foreground") d.layer = NOVA_SKIN_LAYER_FOREGROUND;
    else {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] layer 无效");
      return nullptr;
    }

    const std::string avoid = get("avoid", "none");
    if (avoid == "none") d.avoid = NOVA_SKIN_AVOID_NONE;
    else if (avoid == "left") d.avoid = NOVA_SKIN_AVOID_LEFT;
    else if (avoid == "right") d.avoid = NOVA_SKIN_AVOID_RIGHT;
    else if (avoid == "top") d.avoid = NOVA_SKIN_AVOID_TOP;
    else if (avoid == "bottom") d.avoid = NOVA_SKIN_AVOID_BOTTOM;
    else {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] avoid 无效");
      return nullptr;
    }

    d.width = 0;
    if (f.count("width") && !ParseBoundedInt(f["width"], 1, 512, &d.width)) {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] width 须在 1..512");
      return nullptr;
    }
    if (!ParseBoundedInt(get("x", "0"), -512, 512, &d.x) ||
        !ParseBoundedInt(get("y", "0"), -512, 512, &d.y) ||
        !ParseBoundedInt(get("opacity", "100"), 0, 100, &d.opacity) ||
        !ParseBoundedInt(get("spacing", "64"), 4, 2048, &d.spacing) ||
        !ParseBoundedInt(get("count", "3"), 2, 64, &d.count)) {
      WriteError(error_buf, error_cap, "decorations[" + std::to_string(idx) + "] 数值参数越界");
      return nullptr;
    }
    spec->decorations.push_back(d);
  }
  return spec.release();
}

void nova_skin_spec_free(NovaSkinSpec* spec) { delete spec; }

int nova_skin_spec_version(const NovaSkinSpec* spec) { return spec ? spec->version : 0; }
NovaSkinWrap nova_skin_spec_wrap(const NovaSkinSpec* spec) { return spec ? spec->wrap : NOVA_SKIN_WRAP_PANEL; }
NovaSkinInsets nova_skin_spec_slice(const NovaSkinSpec* spec) { return spec ? spec->slice : NovaSkinInsets{}; }
NovaSkinInsets nova_skin_spec_frame_padding(const NovaSkinSpec* spec) {
  return spec ? spec->frame_padding : NovaSkinInsets{};
}
int nova_skin_spec_min_width(const NovaSkinSpec* spec) { return spec ? spec->min_width : 0; }
int nova_skin_spec_frame_height(const NovaSkinSpec* spec) { return spec ? spec->frame_height : 0; }
int nova_skin_spec_image_count(const NovaSkinSpec* spec) { return spec ? static_cast<int>(spec->images.size()) : 0; }

const char* nova_skin_spec_image_name(const NovaSkinSpec* spec, int index) {
  if (!spec || index < 0 || index >= static_cast<int>(spec->images.size())) return nullptr;
  return spec->images[static_cast<size_t>(index)].c_str();
}

int nova_skin_spec_decoration_count(const NovaSkinSpec* spec) {
  return spec ? static_cast<int>(spec->decorations.size()) : 0;
}

int nova_skin_spec_decoration(const NovaSkinSpec* spec, int index, NovaSkinDecorationInfo* out) {
  if (!spec || !out || index < 0 || index >= static_cast<int>(spec->decorations.size())) return 0;
  *out = spec->decorations[static_cast<size_t>(index)];
  return 1;
}

NovaSkinPlanHandle* nova_skin_arrange(const NovaSkinSpec* spec, const NovaSkinImageSize* image_sizes, int image_count,
                                      const NovaUIRegions* regions) {
  return nova_skin_arrange_v2(spec, image_sizes, image_count, regions, nullptr, 0);
}

NovaSkinPlanHandle* nova_skin_arrange_v2(const NovaSkinSpec* spec, const NovaSkinImageSize* image_sizes,
                                         int image_count, const NovaUIRegions* regions,
                                         const NovaUIChipRegion* chips, int chip_count) {
  if (!spec || !image_sizes || !regions) return nullptr;
  if (chip_count < 0 || (chip_count > 0 && !chips)) return nullptr;
  if (image_count != static_cast<int>(spec->images.size()) || image_count <= 0) return nullptr;
  if (!(regions->panel_rect.width > 0 && regions->panel_rect.width <= 65536) ||
      !(regions->panel_rect.height > 0 && regions->panel_rect.height <= 65536)) {
    return nullptr;
  }

  // 校验每张图尺寸与去重总像素预算
  size_t total_pixels = 0;
  for (int i = 0; i < image_count; i++) {
    const int w = image_sizes[i].width, h = image_sizes[i].height;
    if (w <= 0 || h <= 0 || w > NOVA_SKIN_MAX_EDGE || h > NOVA_SKIN_MAX_EDGE) return nullptr;
    total_pixels += static_cast<size_t>(w) * static_cast<size_t>(h);
    if (total_pixels > NOVA_SKIN_MAX_TOTAL_PIXELS) return nullptr;
  }

  auto valid_slice = [&](int img_idx, const NovaSkinInsets& s) {
    if (img_idx < 0 || img_idx >= image_count) return false;
    const double iw = static_cast<double>(image_sizes[img_idx].width);
    const double ih = static_cast<double>(image_sizes[img_idx].height);
    return s.left + s.right < iw && s.top + s.bottom < ih;
  };

  if (spec->has_frame && !valid_slice(spec->frame_image_index, spec->slice)) return nullptr;
  const SkinSlot* all_slots[] = {
      &spec->preedit_skin,        &spec->candidates_skin,    &spec->chip_skin,
      &spec->chip_tone_skins[0],  &spec->chip_tone_skins[1], &spec->chip_tone_skins[2],
      &spec->chip_tone_skins[3],  &spec->chip_tone_skins[4],
  };
  for (const SkinSlot* slot : all_slots) {
    if (slot->present && !valid_slice(slot->image_index, slot->slice)) return nullptr;
  }

  // 校验所有装饰目标宽高 <= 512
  std::vector<double> deco_w(spec->decorations.size(), 0);
  std::vector<double> deco_h(spec->decorations.size(), 0);
  for (size_t i = 0; i < spec->decorations.size(); i++) {
    const auto& d = spec->decorations[i];
    const auto& im = image_sizes[d.image_index];
    const double dw = d.width > 0 ? static_cast<double>(d.width) : static_cast<double>(im.width);
    const double dh = dw * static_cast<double>(im.height) / static_cast<double>(im.width);
    if (dw <= 0 || dw > 512.0 || dh <= 0 || dh > 512.0) return nullptr;
    deco_w[i] = dw;
    deco_h[i] = dh;
  }

  const NovaUIRect base =
      (spec->wrap == NOVA_SKIN_WRAP_MAIN_ROW && regions->has_blocks) ? regions->main_row_rect : regions->panel_rect;
  if (!(base.width > 0 && base.height > 0)) return nullptr;

  const NovaSkinInsets& pad = spec->frame_padding;
  const double left = base.x - pad.left;
  const double raw_right = base.x + base.width + pad.right;
  const double right = std::max(raw_right, left + static_cast<double>(spec->min_width));

  // 高度公式：先保 frame_padding，再补足 frame_height，多余高度按上下留白比例分配。
  const double H = base.height;
  const double T = pad.top;
  const double B = pad.bottom;
  const double fh = std::max(H + T + B, static_cast<double>(spec->frame_height));
  const double extra_h = fh - (H + T + B);
  const double top_extra = (T + B > 0) ? std::floor(extra_h * T / (T + B)) : std::floor(extra_h / 2.0);
  const double top = base.y - T - top_extra;

  const double fw = right - left;
  const NovaUIRect frame_rect = {left, top, fw, fh};

  auto handle = std::make_unique<NovaSkinPlanHandle>();
  handle->view.frame_rect = frame_rect;
  handle->view.replaces = 0;
  const double pw = regions->panel_rect.width;
  const double ph = regions->panel_rect.height;

  auto add_cmd = [&](int image_index, NovaUIRect dst, NovaUIRect src, double opacity, int is_patch, int z_layer) {
    if (dst.width <= 0 || dst.height <= 0 || src.width <= 0 || src.height <= 0 || opacity <= 0) return;
    auto& e = handle->view.extra;
    e.left = std::max(e.left, -dst.x);
    e.top = std::max(e.top, -dst.y);
    e.right = std::max(e.right, dst.x + dst.width - pw);
    e.bottom = std::max(e.bottom, dst.y + dst.height - ph);
    handle->cmds.push_back({image_index, src, dst, opacity, is_patch, z_layer});
  };

  auto emit_nine_slice = [&](int image_index, const NovaUIRect& target, const NovaSkinInsets& s, double opacity,
                             int z_layer) {
    if (target.width <= 0 || target.height <= 0 || opacity <= 0) return;
    const double iw = static_cast<double>(image_sizes[image_index].width);
    const double ih = static_cast<double>(image_sizes[image_index].height);
    const double sx[4] = {0, s.left, iw - s.right, iw};
    const double sy[4] = {0, s.top, ih - s.bottom, ih};
    const double kx = (s.left + s.right > 0 && target.width < s.left + s.right) ? target.width / (s.left + s.right) : 1.0;
    const double ky = (s.top + s.bottom > 0 && target.height < s.top + s.bottom) ? target.height / (s.top + s.bottom) : 1.0;
    const double dx[4] = {target.x, target.x + s.left * kx, target.x + target.width - s.right * kx,
                          target.x + target.width};
    const double dy[4] = {target.y, target.y + s.top * ky, target.y + target.height - s.bottom * ky,
                          target.y + target.height};
    for (int j = 0; j < 3; j++) {
      for (int i = 0; i < 3; i++) {
        add_cmd(image_index, {dx[i], dy[j], dx[i + 1] - dx[i], dy[j + 1] - dy[j]},
                {sx[i], sy[j], sx[i + 1] - sx[i], sy[j + 1] - sy[j]}, opacity, 1, z_layer);
      }
    }
  };

  auto expand_rect = [](const NovaUIRect& r, const NovaSkinInsets& p) -> NovaUIRect {
    return {r.x - p.left, r.y - p.top, r.width + p.left + p.right, r.height + p.top + p.bottom};
  };

  auto emit_decorations = [&](NovaSkinLayer target_layer, int z_layer) {
    for (size_t idx = 0; idx < spec->decorations.size(); idx++) {
      const auto& d = spec->decorations[idx];
      if (d.layer != target_layer) continue;
      const bool vertical_side = (d.side == NOVA_SKIN_SIDE_LEFT || d.side == NOVA_SKIN_SIDE_RIGHT);
      const double w = (d.mode == NOVA_SKIN_MODE_STRETCH) ? fw : deco_w[idx];
      const double h = deco_h[idx];
      double x = frame_rect.x + static_cast<double>(d.x);
      double y = frame_rect.y + static_cast<double>(d.y);
      if (d.side == NOVA_SKIN_SIDE_RIGHT) x += fw - w;
      if (d.side == NOVA_SKIN_SIDE_BOTTOM) y += fh - h;
      const double align = (d.mode == NOVA_SKIN_MODE_CENTER) ? 0.5 : (d.mode == NOVA_SKIN_MODE_END) ? 1.0 : 0.0;
      if (vertical_side)
        y += (fh - h) * align;
      else
        x += (fw - w) * align;

      int count = 1;
      double step = 0;
      if (d.mode == NOVA_SKIN_MODE_REPEAT) {
        const int raw = 1 + static_cast<int>(std::floor((fw - w) / static_cast<double>(d.spacing)));
        count = std::clamp(raw, 0, NOVA_SKIN_MAX_REPEAT);
        step = static_cast<double>(d.spacing);
      } else if (d.mode == NOVA_SKIN_MODE_SPACE_BETWEEN) {
        const int fit = std::max(1, static_cast<int>(fw / w));
        count = std::min(d.count, fit);
        if (count > 1)
          step = (fw - w) / static_cast<double>(count - 1);
        else
          x += (fw - w) / 2.0;
      }

      const auto& im = image_sizes[d.image_index];
      const NovaUIRect src = {0, 0, static_cast<double>(im.width), static_cast<double>(im.height)};
      const double opacity = static_cast<double>(d.opacity) / 100.0;
      for (int i = 0; i < count; i++, x += step) {
        add_cmd(d.image_index, {x, y, w, h}, src, opacity, 0, z_layer);
      }
    }
  };

  // z_layer 0: panel background decorations + outer 9-slice frame
  emit_decorations(NOVA_SKIN_LAYER_BACKGROUND, NOVA_SKIN_Z_PANEL_BG);
  if (spec->has_frame) {
    emit_nine_slice(spec->frame_image_index, frame_rect, spec->slice, 1.0, NOVA_SKIN_Z_PANEL_BG);
    handle->view.replaces |= NOVA_SKIN_REPLACE_BACKDROP;
  }

  // z_layer 1: component 9-slices (preedit -> candidates -> per-chip)
  if (spec->preedit_skin.present && regions->has_preedit && regions->preedit_rect.width > 0 &&
      regions->preedit_rect.height > 0) {
    const NovaUIRect dst = expand_rect(regions->preedit_rect, spec->preedit_skin.padding);
    emit_nine_slice(spec->preedit_skin.image_index, dst, spec->preedit_skin.slice,
                    static_cast<double>(spec->preedit_skin.opacity) / 100.0, NOVA_SKIN_Z_COMPONENT_BG);
    handle->view.replaces |= NOVA_SKIN_REPLACE_PREEDIT;
  }

  if (spec->candidates_skin.present) {
    NovaUIRect cand_base{};
    if (regions->has_candidate_list) {
      cand_base = regions->candidate_list_rect;
    } else if (!regions->has_blocks && regions->has_candidates) {
      cand_base = regions->candidates_rect;
    }
    if (cand_base.width > 0 && cand_base.height > 0) {
      const NovaUIRect dst = expand_rect(cand_base, spec->candidates_skin.padding);
      emit_nine_slice(spec->candidates_skin.image_index, dst, spec->candidates_skin.slice,
                      static_cast<double>(spec->candidates_skin.opacity) / 100.0, NOVA_SKIN_Z_COMPONENT_BG);
      handle->view.replaces |= NOVA_SKIN_REPLACE_CANDIDATES;
    }
  }

  for (int i = 0; i < chip_count; i++) {
    const NovaUIChipRegion& chip = chips[i];
    if (!(chip.rect.width > 0 && chip.rect.height > 0)) continue;
    const int tone = (chip.tone >= NOVA_CHIP_TONE_BLUE && chip.tone <= NOVA_CHIP_TONE_FOCUS)
                         ? static_cast<int>(chip.tone)
                         : static_cast<int>(NOVA_CHIP_TONE_BLUE);
    const SkinSlot* slot = spec->chip_tone_skins[tone].present ? &spec->chip_tone_skins[tone]
                           : spec->chip_skin.present           ? &spec->chip_skin
                                                               : nullptr;
    if (!slot) continue;
    const NovaUIRect dst = expand_rect(chip.rect, slot->padding);
    emit_nine_slice(slot->image_index, dst, slot->slice, static_cast<double>(slot->opacity) / 100.0,
                    NOVA_SKIN_Z_COMPONENT_BG);
    handle->view.replaces |= (1u << (3 + static_cast<unsigned int>(tone)));
  }

  // z_layer 2: foreground decorations
  // v1 皮肤向后兼容：旧版 foreground 装饰紧随外框九宫格、画在候选文字之下（z_layer = 0），保持逐像素零变化；
  // 仅 v2 皮肤将 foreground 装饰放到前景层（z_layer = 2）。
  emit_decorations(NOVA_SKIN_LAYER_FOREGROUND, spec->version == 1 ? NOVA_SKIN_Z_PANEL_BG : NOVA_SKIN_Z_PANEL_FG);

  handle->view.cmds = handle->cmds.data();
  handle->view.cmd_count = static_cast<int>(handle->cmds.size());
  return handle.release();
}

const NovaSkinPlan* nova_skin_plan_view(const NovaSkinPlanHandle* handle) { return handle ? &handle->view : nullptr; }

void nova_skin_plan_free(NovaSkinPlanHandle* handle) { delete handle; }

}  // extern "C"
