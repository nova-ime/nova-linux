"""GTK controls for Nova's versioned, two-level theme format."""

import json
import re

from gi.repository import Gdk, Gtk

from novaplugin import check_theme, parse_finite_num, scalar, strip_comment


LABELS = {
    "segmented": "分词词块", "classic": "经典整句", "horizontal": "横排", "input_box": "输入框",
    "vertical": "竖排", "auto": "自动", "panel": "整窗", "main_row": "整句行", "top": "顶部",
    "bar": "粗线", "line": "细线", "dot": "圆点", "none": "无", "rounded": "圆角", "square": "直角",
    "space": "空格", "apostrophe": "单引号", "invert": "反色", "underline": "下划线",
    "solid": "实底", "dashed": "虚线", "pills": "胶囊", "card": "卡片", "fill": "实底",
    "indicator": "指示条", "border": "边框", "text": "仅字色", "plain": "数字", "tint": "淡色",
}


def fields(text, aliases):
    """Index the original lines, including v1 shape aliases, without reformatting them."""
    section = ""
    for i, line in enumerate(text.splitlines()):
        raw = strip_comment(line)
        key, sep, val = raw.partition(":")
        if not sep:
            continue
        if not raw.startswith(" "):
            section = "" if val.strip() else scalar(key)
            path = scalar(key)
        else:
            path = f"{section}/{scalar(key)}"
        yield aliases.get(path, path), (i, scalar(val))


def replace(text, aliases, key, value):
    section, name = key.split("/")
    lines = text.splitlines()
    found = dict(fields(text, aliases))
    if key in found:
        i, _ = found[key]
        raw = strip_comment(lines[i])
        lines[i] = raw.partition(":")[0] + ": " + value + lines[i][len(raw):]
    elif section in found:
        i, _ = found[section]
        lines.insert(i + 1, f"  {name}: {value}")
    else:
        lines.extend(("", section + ":", f"  {name}: {value}"))
    return "\n".join(lines) + "\n"


class ThemeEditor(Gtk.Notebook):
    def __init__(self, spec_path, source):
        super().__init__(vexpand=True, hexpand=True)
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        self.aliases = spec["legacy_aliases"]
        self.controls = {}
        self.syncing = False
        editor = Gtk.TextView(monospace=True, left_margin=10, right_margin=10)
        self.buffer = editor.get_buffer()
        self.buffer.set_text(source)
        for section, label in (("layout", "排版"), ("style", "样式"), ("font", "字体"), ("colors", "配色")):
            panel = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
            for edge in ("start", "end", "top", "bottom"):
                getattr(panel, "set_margin_" + edge)(12)
            for field in spec["fields"]:
                key = field["key"]
                if not key.startswith(section + "/"):
                    continue
                row = Gtk.Box(spacing=10)
                row.append(Gtk.Label(label=field["label"], hexpand=True, xalign=0))
                control = self.create_control(field, row)
                control.set_name(key)
                row.set_tooltip_text(field.get("note") or key)
                row.append(control)
                self.controls[key] = (field, control)
                panel.append(row)
            self.tab(label, panel)
        self.tab("源码", editor)
        self.load()
        self.connect("switch-page", self.on_switch)

    def tab(self, title, child):
        scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.AUTOMATIC)
        scroll.set_child(child)
        self.append_page(scroll, Gtk.Label(label=title))

    def text(self):
        return self.buffer.get_text(*self.buffer.get_bounds(), False)

    def create_control(self, field, row):
        def update(value):
            if not self.syncing:
                self.buffer.set_text(replace(self.text(), self.aliases, field["key"], value))

        if field["kind"] == "choice":
            choices = field["choices"]
            labels = [LABELS.get(choice, choice) for choice in choices]
            if field["key"] == "layout/mode":
                labels[choices.index("horizontal")] = "横排单行"
            control = Gtk.DropDown.new_from_strings(labels)
            control.connect("notify::selected", lambda w, *_: update(choices[w.get_selected()]))
        elif field["kind"] == "number":
            control = Gtk.SpinButton.new_with_range(field["min"], field["max"], field["step"])
            control.connect("value-changed", lambda w: update(f"{w.get_value():g}"))
        else:
            control = Gtk.Entry(width_chars=20)
            control.connect("changed", lambda w: update(json.dumps(w.get_text(), ensure_ascii=False)))
            if field["kind"] == "color":
                picker = Gtk.ColorButton(use_alpha=True)
                row.append(picker)

                def pick(widget):
                    color = widget.get_rgba()
                    values = [color.red, color.green, color.blue]
                    if color.alpha < 1:
                        values.append(color.alpha)
                    control.set_text("#" + "".join(f"{round(v * 255):02x}" for v in values))

                def swatch(widget):
                    color = Gdk.RGBA()
                    if color.parse("#" + widget.get_text().lstrip("#")):
                        picker.set_rgba(color)
                    else:
                        picker.set_rgba(Gdk.RGBA())

                picker.connect("color-set", pick)
                control.connect("changed", swatch)
                if field.get("optional"):
                    control.set_placeholder_text("留空自动取色")
        return control

    def on_switch(self, notebook, page, index):
        if notebook.get_current_page() == notebook.get_n_pages() - 1:
            self.load()

    def load(self):
        found = dict(fields(self.text(), self.aliases))
        self.syncing = True
        try:
            for key, (field, control) in self.controls.items():
                value = found.get(key, (None, str(field["default"])))[1]
                if field["kind"] == "choice":
                    choices = field["choices"]
                    control.set_selected(choices.index(value if value in choices else field["default"]))
                elif field["kind"] == "number":
                    number = parse_finite_num(value)
                    control.set_value(number if number is not None else field["default"])
                else:
                    control.set_text(value)
        finally:
            self.syncing = False

    def problem(self):
        text = self.text()
        errors = []
        check_theme(text.encode(), {}, errors)
        if errors:
            return errors[0]
        found = dict(fields(text, self.aliases))
        if not found.get("name", (None, ""))[1].strip():
            return "请填写主题名字。"
        for key, (field, _) in self.controls.items():
            if key not in found:
                continue
            value = found[key][1]
            if field["kind"] == "choice" and value not in field["choices"]:
                return f"请重新选择「{field['label']}」。"
            if field["kind"] == "number" and parse_finite_num(value) is None:
                return f"「{field['label']}」需要数字。"
            if field["kind"] == "color" and (value or not field.get("optional")):
                if not re.fullmatch(r"#?[0-9a-fA-F]{6}([0-9a-fA-F]{2})?", value):
                    return f"「{field['label']}」需要 6 位或 8 位十六进制颜色。"
        return None
