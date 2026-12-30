"""Exercise the installed Nova settings, including the cross-platform archive format."""

import hashlib
import importlib.machinery
import importlib.util
import os
import struct
from pathlib import Path
import tempfile
import zipfile

from gi.repository import Gio, GLib


def load_settings(directory):
    import sys
    sys.path.insert(0, str(directory))
    loader = importlib.machinery.SourceFileLoader("settings_app", str(directory / "nova-settings"))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def finish_tasks(app):
    context = GLib.MainContext.default()
    while app.busy:
        context.iteration(True)


def descendants(widget):
    child = widget.get_first_child()
    while child is not None:
        yield child
        yield from descendants(child)
        child = child.get_next_sibling()


def verify_market_settings(app, market):
    from gi.repository import Gtk

    app.import_files([market / "symbols", market / "idle-reveal"])
    finish_tasks(app)
    app.stack.set_visible_child_name("plugins")
    controls = app.panel("plugins")
    lead = next(widget for widget in descendants(controls) if isinstance(widget, Gtk.DropDown) and
                widget.get_model().get_string(0).startswith("o 键"))
    require(lead.get_selected() == 0, f"The imported symbol lead key defaulted to {lead.get_selected()}")
    lead.set_selected(1)
    finish_tasks(app)

    checkbox = next(widget for widget in descendants(app.panel("plugins"))
                    if isinstance(widget, Gtk.CheckButton))
    checkbox.set_active(False)
    finish_tasks(app)

    delay = next(widget for widget in descendants(app.panel("plugins")) if isinstance(widget, Gtk.SpinButton))
    delay.set_value(0.5)
    finish_tasks(app)

    store = app.store
    plugins = store.plugins(store.read())
    require(store.plugin_settings(plugins["symbols"])["lead"] == "slash", "The slash setting was not saved")
    timing = store.plugin_settings(plugins["idle-reveal"])
    require(timing == {"auto_show": "false", "idle_sec": "0.5"}, "The hook settings were not saved")
    print("Market plugin settings controls passed.")


def dropdown(app, page, first):
    from gi.repository import Gtk
    return next(widget for widget in descendants(app.panel(page)) if isinstance(widget, Gtk.DropDown) and
                widget.get_model().get_string(0) == first)


def verify_engines(app):
    from store import CLASSIC, ENGINES, PHONOSHAPE

    for index, expected in ((1, CLASSIC), (0, PHONOSHAPE)):
        dropdown(app, "input", ENGINES[PHONOSHAPE]).set_selected(index)
        finish_tasks(app)
        config = app.store.read()
        plugins = app.store.plugins(config)
        require(config["engine"] == expected and
                [pid for pid in ENGINES if app.store.enabled(config, plugins[pid])] == [expected],
                "The engine selector and plugin state disagree")
    control = dropdown(app, "input", "大写或其它")
    require(not control.get_sensitive(), "Full pinyin incorrectly allows lowercase auxiliary codes")
    dropdown(app, "options", "3 个").set_selected(6)
    finish_tasks(app)
    require(app.store.read()["candidate_count"] == 9, "Candidate count was not saved")
    print("Engine selection, plugin exclusivity and candidate count passed.")


def verify_theme_editor(app):
    from gi.repository import Gtk
    from theme_editor import ThemeEditor, fields

    app.stack.set_visible_child_name("look")
    app.theme_editor("light")
    dialog = next(win for win in Gtk.Window.get_toplevels() if isinstance(win, Gtk.Dialog))
    editor = next(w for w in descendants(dialog) if isinstance(w, ThemeEditor))
    for path in sorted((app.store.shared / "nova_themes").glob("*.yaml")):
        text = path.read_text(encoding="utf-8")
        editor.buffer.set_text(text)
        editor.load()
        require(editor.text() == text and not editor.problem(), f"{path.name}: {editor.problem()}")
    text = (app.store.shared / "nova_themes/light.yaml").read_text(encoding="utf-8")
    editor.buffer.set_text(text)
    editor.load()
    controls = {key: widget for key, (_, widget) in editor.controls.items()}
    controls["layout/mode"].set_selected(3)
    controls["layout/candidate_direction"].set_selected(1)
    controls["layout/item_gap"].set_value(8)
    controls["layout/edge"].set_value(14)
    controls["style/chip_border"].set_value(1.5)
    controls["style/highlight"].set_selected(2)
    controls["colors/card_border"].set_text("oops")
    require(editor.problem(), "Malformed color accepted")
    controls["colors/card_border"].set_text("#ABCDEF")
    require(not editor.problem(), f"Editor generated invalid YAML: {editor.problem()}")
    editor.set_current_page(editor.get_n_pages() - 1)
    editor.buffer.set_text(editor.text().replace("item_gap: 8", "item_gap: 7"))
    editor.set_current_page(0)
    require(controls["layout/item_gap"].get_value_as_int() == 7, "YAML edits did not update controls")
    dialog.response(Gtk.ResponseType.ACCEPT)
    finish_tasks(app)
    config = app.store.read()
    saved = Path(config["theme_path"]).read_text(encoding="utf-8")
    found = dict(fields(saved, editor.aliases))
    require(config["theme"] == "custom" and "shape:" in saved and "# 四周留白" in saved,
            "Legacy theme or comments lost during editing")
    for key, value in {"layout/mode": "input_box", "layout/candidate_direction": "horizontal",
                       "layout/item_gap": "7", "layout/edge": "14", "style/chip_border": "1.5",
                       "style/highlight": "border", "colors/card_border": "#ABCDEF"}.items():
        require(found[key][1] == value, f"Incorrect theme value for {key}")
    print("Built-in themes, live controls, v1 aliases, color validation and YAML round trip passed.")


def verify_phrases(app, directory):
    from gi.repository import Gtk
    import phrases

    def dialog():
        return next(w for w in Gtk.Window.get_toplevels() if isinstance(w, Gtk.Dialog) and w.get_visible())

    def buffer(win):
        return next(w for w in descendants(win.get_content_area()) if isinstance(w, Gtk.TextView)).get_buffer()

    path = app.store.user / "nova_phrases.txt"
    original = "# 保留原优先级\n星语\txy\talt\n"
    path.write_text(original, encoding="utf-8")
    raw = "星语\tXY\ttop\ncs\t测试短语\ncy,2=常用语\n非法编码\tc1\n你好\tnh\ttop\n"
    for encoding in ("utf-8-sig", "utf-16", "gb18030"):
        source = Path(directory) / encoding
        source.write_bytes(raw.encode(encoding))
        merged, _ = phrases.merge(original, phrases.read_source(source))
        require(merged == original + "测试短语\tcs\n常用语\tcy\n你好\tnh\ttop\n",
                f"Phrase import failed for {encoding} or changed an existing priority")
    app.personal_editor()
    win = dialog()
    fields = [w for w in descendants(win.get_content_area()) if isinstance(w, Gtk.Entry)]
    fields[0].set_text("XYSRF")
    fields[1].set_text("星语输入法")
    win.response(Gtk.ResponseType.ACCEPT)
    require(phrases.read_current(path) == original + "星语输入法\txysrf\n", "Adding a phrase dropped user data")
    app.personal_editor()
    win = dialog()
    buffer(win).set_text("覆盖\tfg\n")
    path.write_text(merged, encoding="utf-8")
    win.response(Gtk.ResponseType.ACCEPT)
    require(win.get_visible() and phrases.read_current(path) == merged, "Concurrent phrase changes were lost")
    win.response(Gtk.ResponseType.CANCEL)
    blocked = path.with_name("nova_dict_blocked.txt")
    blocked.write_text("测试\tce shi\n", encoding="utf-8")
    app.personal_editor(blocked=True)
    win = dialog()
    buffer(win).set_text("")
    win.response(Gtk.ResponseType.ACCEPT)
    require(not phrases.read_current(blocked), "Restoring a blocked dictionary term failed")
    print("Phrase editor, bulk import, concurrent writes and restoring blocked terms passed.")


def verify_model_selection(app, directory):
    """A model plugin is imported, picked as the sentence model, protected while active, then dropped."""
    store = app.store
    weights = b"GGUF" + bytes(64)
    package = Path(directory) / "smoke-model.novaplugin"
    manifest = ("id: smoke-model\ntype: model\nname: Smoke Model\nversion: 1.0.0\nauthor: Nova\n"
                "license: GPL-3.0\nrole: primary\ntau: \"0.3\"\nfiles:\n"
                f"  model.gguf: {hashlib.sha256(weights).hexdigest()}\n")
    with zipfile.ZipFile(package, "w") as archive:
        archive.writestr("manifest.yaml", manifest)
        archive.writestr("model.gguf", weights)
    app.import_files([package])
    finish_tasks(app)
    plugin = store.plugins(store.read())["smoke-model"]
    require(store.read()["properties"]["nova_lm_model"] == "", "An imported model became active by itself")

    app.stack.set_visible_child_name("options")
    models = dropdown(app, "options", "Nova-1（内置）")
    require(models.get_model().get_n_items() == 2, "The model menu does not list the imported model")
    models.set_selected(1)
    finish_tasks(app)
    properties = store.read()["properties"]
    require(properties["nova_lm_model"] == str(plugin.path.resolve()) + "/model.gguf",
            "The chosen model did not reach runtime settings")
    require(properties["nova_lm_tau"] == "0.3", "The model's tau did not reach runtime settings")
    try:
        store.change_plugin("smoke-model", False)
    except ValueError:
        pass
    else:
        raise RuntimeError("The active model could be disabled")

    dropdown(app, "options", "Nova-1（内置）").set_selected(0)
    finish_tasks(app)
    require(store.read()["properties"]["nova_lm_model"] == "", "Switching back did not restore the bundled model")
    store.change_plugin("smoke-model")
    require(not plugin.path.exists(), "The removed model is still installed")
    print("Model plugin import, selection and fallback passed.")


def verify_market_install(app, market):
    """Install from a registry.json checkout through the same path as the public market."""
    os.environ["NOVA_MARKET_URL"] = market.parent.as_uri()
    app.stack.set_visible_child_name("plugins")
    app.open_market()
    finish_tasks(app)
    require(app.market, f"The market did not load: {app.status.get_text()}")
    entry = next(e for e in app.market if e.id == "emoji")
    if entry.id in app.store.plugins(app.store.read()):
        app.store.change_plugin(entry.id)
        app.redraw()
    app.install_entry(entry)
    finish_tasks(app)
    plugin = app.store.plugins(app.store.read()).get("emoji")
    require(plugin is not None and plugin.imported, f"Market install failed: {app.status.get_text()}")
    require(not [p for p in app.store.user.iterdir() if p.name.startswith(".emoji-")],
            "A market download was left behind")
    from dataclasses import replace
    app.store.change_plugin(entry.id, False)
    app.redraw()
    app.update_all([replace(entry, sha256="0" * 64), entry])
    finish_tasks(app)
    require("更新失败" in app.status.get_text() and "已更新" in app.status.get_text(),
            "A failed download prevented subsequent updates or was reported as a success")
    require(not app.store.enabled(app.store.read(), plugin), "Updating turned on a disabled plugin")
    app.store.change_plugin(entry.id, True)
    app.redraw()
    print("Market registry, verified download and batch updates passed.")


def verify_local_dictionaries(app, directory):
    from store import dictionary_id
    from gi.repository import Gtk
    from scel2plugin import SCEL_MAGICS, PY_TABLE_OFFSET, WORD_TABLE_OFFSET

    ids = [dictionary_id(s) for s in ("化学2026", "医学2026", "化学", "MyDict", "dict-foo", "中文-词库_2")]
    require(ids == ["dict-2026-1389b8b7", "dict-2026-ff48b658", "dict-0316d311", "dict-mydict",
                    "dict-foo", "dict-2-f8fc0ada"], "Dictionary IDs differ from macOS/Windows")
    rime = directory / "化学2026.dict.yaml"
    rime.write_text("---\nname: test\n...\n星语\txing yu\t2\n星语\txing yu\t7\n错误\txxx wu\n")
    scel = directory / "医学2026.scel"
    payload = bytearray(WORD_TABLE_OFFSET)
    payload[:8] = SCEL_MAGICS[0]
    pos = PY_TABLE_OFFSET + 4
    for i, syllable in enumerate(("xing", "yu")):
        encoded = syllable.encode("utf-16-le")
        struct.pack_into("<HH", payload, pos, i, len(encoded))
        payload[pos+4:pos+4+len(encoded)] = encoded
        pos += 4 + len(encoded)
    payload.extend(struct.pack("<HHHHH", 1, 4, 0, 1, 4))
    payload.extend("星语".encode("utf-16-le") + struct.pack("<HH", 2, 7))
    scel.write_bytes(payload)
    app.import_files([rime, scel, rime])
    finish_tasks(app)
    store = app.store
    plugins = store.plugins(store.read())
    for pid in ids[:2]:
        require((plugins[pid].path / "words.tsv").read_text() == "星语\txing yu\t7\n",
                f"Invalid rows or duplicates after importing {pid}")
    controls = [w for w in descendants(app.panel("plugins")) if isinstance(w, Gtk.CheckButton)
                and w.get_label() == "优先出词"]
    require(len(controls) >= 2, "Missing dictionary boost switches")
    controls[0].set_active(True)
    finish_tasks(app)
    require(any(store.plugin_settings(plugins[pid])["boost"] == "true" for pid in ids[:2]),
            "Dictionary boost was not saved")
    for pid in ids[:2]:
        store.change_plugin(pid)
    app.redraw()
    print("SCEL, Rime, collision-safe dictionary IDs, deduplication and boost passed.")


def verify_font_activation(store, directory):
    package = directory / "test-font.novaplugin"
    font = b"OTTO" + bytes(24)
    with zipfile.ZipFile(package, "w") as archive:
        archive.writestr("manifest.yaml", "id: test-font\ntype: font\nname: Test\nversion: 1.0.0\n"
                         "author: Nova\nlicense: Custom\nfiles:\n"
                         f"  sample.otf: {hashlib.sha256(font).hexdigest()}\n")
        archive.writestr("sample.otf", font)
    fonts = Path(os.environ["XDG_DATA_HOME"]) / "fonts"
    fonts.mkdir(exist_ok=True, parents=True)
    existing = fonts / "sample.otf"
    existing.write_bytes(b"unrelated")
    store.import_plugin(package)
    link, = fonts.glob("nova-ime-*")
    require(link.is_symlink() and (link / "0-sample.otf").read_bytes() == font, "Font was not linked")
    store.change_plugin("test-font", False)
    require(not link.is_symlink() and not store.read()["font_set"], "Font link survived disabling")
    store.change_plugin("test-font", True)
    store.change_plugin("test-font")
    require(existing.read_bytes() == b"unrelated" and not link.is_symlink(), "Font cleanup touched user files")
    print("Font activation, disable, removal and unrelated user files passed.")


def verify_migration(app, market):
    store = app.store
    store.import_plugin(market / "fuzzy-south")
    with store.edit() as config:
        config.pop("migrated_fuzzy", None)
    store.upgrade()
    config = store.read()
    require(config["properties"]["nova_fuzzy"].split(",") ==
            ["z-zh", "c-ch", "s-sh", "an-ang", "en-eng", "in-ing", "ian-iang", "uan-uang"],
            "Fuzzy settings were not migrated")
    require(not config["properties"]["nova_algebra_dirs"], "Fuzzy rules still applied twice")
    with store.edit() as config:
        config["fuzzy"]["z-zh"] = False
    store.upgrade()
    require(not store.read()["fuzzy"]["z-zh"], "An upgrade overwrote the user's fuzzy settings")
    store.change_plugin("fuzzy-south")
    print("One-time migration of legacy fuzzy plugin settings passed.")


def main():
    data = Path(os.environ["FCITX_DATA_HOME"])
    installed = load_settings(data / "nova-tools")
    from gi.repository import Gtk
    app = installed.Settings()
    app.set_flags(Gio.ApplicationFlags.NON_UNIQUE)
    app.register()
    app.activate()
    require(app.window.get_visible(), "GTK settings window did not open")
    require(len(app.pages) == 8 and "voice" in app.pages, "A settings page is missing")

    store = app.store
    with tempfile.TemporaryDirectory() as directory:
        package = Path(directory) / "example.novaplugin"
        payload = "跨平台插件验证\tnova\n".encode()
        manifest = ("id: smoke-phrase\ntype: phrase\nname: Smoke Phrase\nversion: 1.0\n"
                    "author: Nova\nlicense: GPL-3.0\nfiles:\n"
                    f"  phrases.tsv: {hashlib.sha256(payload).hexdigest()}\n")
        with zipfile.ZipFile(package, "w") as archive:
            archive.writestr("manifest.yaml", manifest)
            archive.writestr("phrases.tsv", payload)
        app.import_files([package])
        finish_tasks(app)
        config = store.read()
        plugin = store.plugins(config)["smoke-phrase"]
        require(store.enabled(config, plugin), "Imported plugin was not enabled")
        require(config["properties"]["nova_phrases_dirs"] == str(plugin.path) + "/",
                "The imported phrase directory did not reach runtime settings")

        with zipfile.ZipFile(package, "a") as archive:
            archive.writestr("../outside.tsv", payload)
        try:
            store.import_plugin(package)
        except ValueError:
            pass
        else:
            raise RuntimeError("Invalid archive was accepted")
        require(not (Path(directory) / "outside.tsv").exists(), "Archive wrote outside the plugin directory")
        store.change_plugin("smoke-phrase", False)
        require(not store.read()["properties"]["nova_phrases_dirs"],
                "Disabled phrase plugin is still active")
        store.change_plugin("smoke-phrase")
        require(not plugin.path.exists(), "Removed plugin files are still installed")

    app.redraw()
    verify_engines(app)
    verify_theme_editor(app)

    app.stack.set_visible_child_name("options")
    require(app.stack.get_visible_child_name() == "options", "Could not open the options page")
    with tempfile.TemporaryDirectory() as directory:
        verify_model_selection(app, directory)
        verify_phrases(app, directory)
    if market := os.environ.get("NOVA_TEST_MARKET"):
        verify_market_settings(app, Path(market))
        verify_market_install(app, Path(market))
        require(not any(e.id == "fuzzy-south" for e in app.market), "Retired plugins are still listed")
        app.browse("theme")
        require(app.market_type == "theme", "Theme category was not selected")
        entry = next(e for e in app.market if e.id.startswith("studio-"))
        app.preview_entry(entry)
        finish_tasks(app)
        dialogs = [win for win in Gtk.Window.get_toplevels() if isinstance(win, Gtk.Dialog) and win.get_visible()]
        require(len(dialogs) == 1 and entry.id not in app.plugins, "Preview installed a theme or failed to open")
        dialogs[0].response(Gtk.ResponseType.CLOSE)
        app.install_entry(entry)
        finish_tasks(app)
        app.close_market()
        skin = app.plugins[entry.id]
        app.stack.set_visible_child_name("look")
        themes = dropdown(app, "look", "跟随系统")
        items = themes.get_model()
        themes.set_selected(next(i for i in range(items.get_n_items())
                                 if items.get_string(i) == skin.manifest["name"]))
        require(store.read()["theme"] == "custom", "Preview switched the active theme")
        require(any(isinstance(w, Gtk.Picture) for w in descendants(app.panel("look"))),
                "The selected studio theme preview is missing")
        apply = next(w for w in descendants(app.panel("look"))
                     if isinstance(w, Gtk.Button) and w.get_label() == "应用主题")
        apply.emit("clicked")
        finish_tasks(app)
        require(store.read()["theme"] == "plugin:" + skin.id, "Apply did not change the active theme")
        from store import export_theme, read_theme
        with tempfile.TemporaryDirectory() as temp:
            dest = Path(temp) / "主题副本.novaplugin"
            export_theme(skin, dest)
            require(read_theme(skin.path) == read_theme(dest, expected=entry),
                    "The Studio copy lost the original assets or changed the manifest")
        print("Theme preview, explicit apply and lossless Studio copy passed.")
        app.set_value("theme", "auto")
        finish_tasks(app)
        store.change_plugin(skin.id)
        verify_migration(app, Path(market))
    with tempfile.TemporaryDirectory() as directory:
        verify_local_dictionaries(app, Path(directory))
        verify_font_activation(store, Path(directory))
    app.window.destroy()
    print("Settings window, data plugin import, activation, disable and removal passed.")


if __name__ == "__main__":
    main()
