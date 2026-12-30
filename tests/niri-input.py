"""Synthetic input on the private Xvfb started by niri-session.sh."""
import ctypes
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

work = Path("/work")
state = work / "fields.json"


def probe(kind):
    def publish(value, count):
        temporary = state.with_suffix(".new")
        temporary.write_text(json.dumps([value, count]))
        temporary.replace(state)

    if kind == "gtk":
        import gi
        gi.require_version("Gtk", "4.0")
        from gi.repository import Gtk, GLib
        window = Gtk.Window(title="Nova GTK")
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, valign=Gtk.Align.CENTER)
        plain, secret = Gtk.Entry(), Gtk.PasswordEntry()
        for field in (plain, secret):
            field.connect("changed", lambda *_: publish(plain.get_text(), len(secret.get_text())))
            box.append(field)
        window.set_child(box)
        window.present()
        plain.grab_focus()
        publish("", 0)
        GLib.MainLoop().run()
    else:
        from PySide6.QtWidgets import QApplication, QLineEdit, QVBoxLayout, QWidget
        app = QApplication([])
        window = QWidget()
        window.setWindowTitle("Nova Qt")
        box = QVBoxLayout(window)
        box.addStretch()
        plain, secret = QLineEdit(), QLineEdit()
        secret.setEchoMode(QLineEdit.Password)
        for field in (plain, secret):
            field.setFixedHeight(50)
            field.setStyleSheet("font-size: 23px;")
            field.textChanged.connect(lambda *_: publish(plain.text(), len(secret.text())))
            box.addWidget(field)
        box.addStretch()
        window.show()
        plain.setFocus()
        publish("", 0)
        app.exec()


def output(*command):
    return subprocess.check_output(command, text=True, timeout=5).strip()


def wait_for(condition, description, timeout=5):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if condition():
            return
        time.sleep(0.06)
    raise AssertionError(description)


def focus():
    return json.loads(output("niri", "msg", "-j", "focused-window")) or {}


def attach():
    if (Path.cwd() != work or Path.home() != work / "home" or
            os.environ["XDG_RUNTIME_DIR"] != "/work/run" or
            Path("/tmp/.X199-lock").read_text().strip() != os.environ["TEST_XPID"] or
            Path("/proc", os.environ["TEST_XPID"], "comm").read_text().strip() != "Xvfb"):
        raise SystemExit("Run inside scripts/test-niri.sh only")
    x.XOpenDisplay.restype = ctypes.c_void_p
    connection = ctypes.c_void_p(x.XOpenDisplay(b":199"))
    if not connection:
        raise RuntimeError("Xvfb connection failed")
    tree = output("xwininfo", "-display", ":199", "-root", "-tree")
    window = int(next(row.split()[0] for row in tree.splitlines() if '"niri"' in row), 16)
    x.XSetInputFocus(connection, window, 2, 0)
    xt.XTestFakeMotionEvent(connection, 0, 300, 350, 0)
    x.XSync(connection, False)
    return connection


def key(symbol, pressed=None):
    code = x.XKeysymToKeycode(display, x.XStringToKeysym(symbol.encode()))
    assert 8 <= code <= 255
    for value in ([True, False] if pressed is None else [pressed]):
        xt.XTestFakeKeyEvent(display, code, value, 0)
        x.XSync(display, False)
        time.sleep(0.025)


def chord(modifier, symbol):
    key(modifier, True)
    key(symbol)
    key(modifier, False)


def type_text(letters):
    for symbol in letters:
        key(symbol)


def expect(value, count=0):
    wait_for(lambda: json.loads(state.read_text()) == [value, count],
             f"Expected {value!r} and password length {count}")


def click_alternative():
    type_text("nihao")
    time.sleep(0.6)
    tree = output("xwininfo", "-root", "-tree")
    panel = next(line for line in tree.splitlines() if '"Fcitx5 Input Window"' in line)
    width, height, left, top = map(int, re.search(r"(\d+)x(\d+)([-+]\d+)([-+]\d+)", panel).groups())
    layout = focus()["layout"]
    tile_x, tile_y = layout["tile_pos_in_workspace_view"]
    # The default panel has eight rows plus the coding line, top choice and
    # margins. The pager widens the last row, not the first alternative.
    row = height / (8 + 3)
    xt.XTestFakeMotionEvent(display, 0, round(tile_x + left + min(width * .4, row * 2)),
                            round(tile_y + top + row * 3), 0)
    x.XSync(display, False)
    time.sleep(.2)
    for down in (True, False):
        xt.XTestFakeButtonEvent(display, 1, down, 0)
        x.XSync(display, False)
        time.sleep(.05)
    expect("拟好")


def check_client(kind):
    state.unlink(missing_ok=True)
    env = os.environ.copy()
    if kind == "xcb":
        env.update(QT_QPA_PLATFORM="xcb", QT_IM_MODULE="fcitx")
    client = subprocess.Popen([sys.executable, "-IB", __file__, "probe", kind], env=env)
    try:
        wait_for(lambda: state.exists() and focus().get("title") == "Nova " + (
            "GTK" if kind == "gtk" else "Qt"), f"{kind} focus")
        time.sleep(.65)
        if kind == "xcb":
            click_alternative()
        elif kind == "restarted":
            type_text("nihao")
            key("space")
            expect("你好")
        else:
            type_text("nihao")
            time.sleep(.5)
            expect("")
            key("Escape")
            type_text("nihaox")
            key("BackSpace")
            key("space")
            expect("你好")
            for i in range(4):
                chord("Control_L", "space")
                target = "nova" if i % 2 else "keyboard-us"
                wait_for(lambda: output("fcitx5-remote", "-n") == target, target)
            key("Shift_L")
            type_text("abc")
            key("Shift_L")
            type_text("zhongguo")
            key("space")
            expect("你好abc中国")
            key("Shift_R")
            type_text("xyz")
            key("Shift_R")
            type_text("shijie")
            key("space")
            expect("你好abc中国xyz世界")
            key("Tab")
            time.sleep(.25)
            type_text("nihao")
            time.sleep(.65)
            expect("你好abc中国xyz世界", 5)
            chord("Shift_L", "Tab")
            time.sleep(.25)
            key("End")
            type_text("nihao")
            key("space")
            expect("你好abc中国xyz世界你好", 5)
        print(f"{kind} input passed", flush=True)
    finally:
        client.terminate()
        client.wait(timeout=4)
        time.sleep(.25)


def check_browser(browser):
    page = work / "input.html"
    page.write_text("""<!doctype html><meta charset=utf-8>
<input id=t autofocus autocomplete=off><input type=password id=p autocomplete=off>
<script>
function update() {
  document.title='NovaReady'+t.value+'|'+p.value.length+':'+document.activeElement.id;
}
window.addEventListener('focusin',update);
document.oninput=update;
window.onload=()=>{t.focus();update()};
</script>""")
    if browser == "firefox":
        profile = work / "firefox"
        profile.mkdir()
        (profile / "user.js").write_text("""
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.aboutwelcome.enabled", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
""")
        args = ["firefox", "--no-remote", "--profile", str(profile)]
    else:
        args = ["chromium", "--ozone-platform=wayland", "--enable-wayland-ime",
                "--wayland-text-input-version=3", "--user-data-dir=/work/chromium",
                "--no-first-run", "--no-default-browser-check", "--password-store=basic",
                "--disable-gpu", "--disable-background-networking", "--disable-sync"]

    def verify(n, length, field):
        expected = "NovaReady" + "你好" * n + f"|{length}:{field}"
        wait_for(lambda: expected in (focus().get("title") or ""),
                 f"{browser} round {n+1}, field {field}, expected length {length}", 15)

    with open(browser + ".log", "w") as log:
        app = subprocess.Popen([*args, page.as_uri()], stdout=log, stderr=log,
                               env=dict(os.environ, MOZ_ENABLE_WAYLAND="1"))
        try:
            verify(0, 0, "t")
            time.sleep(.6)
            for i in range(10):
                key("Tab")
                verify(i, 5 if i else 0, "p")
                if i:
                    chord("Control_L", "a")
                    key("BackSpace")
                    verify(i, 0, "p")
                type_text("nihao")
                time.sleep(.21 if i else .77)
                verify(i, 5, "p")
                assert output("fcitx5-remote", "-n") == "keyboard-us"
                chord("Shift_L", "Tab")
                verify(i, 5, "t")
                key("Right")
                key("End")
                type_text("nihao")
                key("space")
                verify(i + 1, 5, "t")
            print(browser, "10 keyboard focus cycles passed", flush=True)
        finally:
            app.terminate()
            app.wait(timeout=6)


if __name__ == "__main__":
    if sys.argv[1:2] == ["probe"]:
        probe(sys.argv[2])
        sys.exit()
    x = ctypes.CDLL("libX11.so.6")
    xt = ctypes.CDLL("libXtst.so.6")
    display = attach()
    if sys.argv[1:2] == ["restarted"]:
        check_client("restarted")
    else:
        for kind in ("qt", "gtk"):
            check_client(kind)
        if os.environ.get("NOVA_TEST_BROWSERS") == "1":
            for browser in ("firefox", "chromium"):
                check_browser(browser)
        check_client("xcb")
        subprocess.run(["gtk-launch", "org.novaime.Niri.Settings"], check=True, timeout=8)
        wait_for(lambda: focus().get("app_id") == "org.novaime.Niri.Settings", "settings")
        output("niri", "msg", "action", "close-window")
        print("Niri settings menu passed", flush=True)
    x.XCloseDisplay(display)
