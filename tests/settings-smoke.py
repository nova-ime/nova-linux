"""Exercise the installed Nova settings, including the cross-platform archive format."""

import hashlib
import importlib.machinery
import importlib.util
import os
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
    print("Market registry, verified download and install passed.")


def main():
    data = Path(os.environ["FCITX_DATA_HOME"])
    installed = load_settings(data / "nova-tools")
    app = installed.Settings()
    app.set_flags(Gio.ApplicationFlags.NON_UNIQUE)
    app.register()
    app.activate()
    require(app.window.get_visible(), "GTK settings window did not open")
    require(len(app.pages) == 7, "A settings page is missing")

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
    app.stack.set_visible_child_name("look")
    app.theme_editor()
    from gi.repository import Gtk
    dialogs = [win for win in Gtk.Window.get_toplevels() if isinstance(win, Gtk.Dialog)]
    require(len(dialogs) == 1, "The custom theme editor did not open")
    dialogs[0].response(Gtk.ResponseType.ACCEPT)
    finish_tasks(app)
    config = store.read()
    require(config["theme"] == "custom" and Path(config["theme_path"]).is_file(),
            "The custom theme was not saved")

    app.stack.set_visible_child_name("options")
    require(app.stack.get_visible_child_name() == "options", "Could not open the options page")
    with tempfile.TemporaryDirectory() as directory:
        verify_model_selection(app, directory)
    if market := os.environ.get("NOVA_TEST_MARKET"):
        verify_market_settings(app, Path(market))
        verify_market_install(app, Path(market))
    app.window.destroy()
    print("Settings window, data plugin import, activation, disable and removal passed.")


if __name__ == "__main__":
    main()
