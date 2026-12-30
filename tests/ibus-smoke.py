"""Exercise the IBus frontend against a separate Fcitx session."""

import argparse
from contextlib import contextmanager
from datetime import date
import hashlib
import os
import shutil
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import dbus
from dbus.mainloop.glib import DBusGMainLoop
from gi.repository import GLib


IBUS = "org.freedesktop.IBus"
CONTROLLER = "org.fcitx.Fcitx.Controller1"
PREEDIT = 1 << 0
FOCUS = 1 << 3
KEY_SHIFT = 1 << 0
RELEASE = 1 << 30
LEFT_SHIFT = 0xffe1
RIGHT_SHIFT = 0xffe2
NIHAO_KEYS = (("n", 49), ("i", 23), ("h", 35), ("a", 30), ("o", 24), (" ", 57))


@contextmanager
def start_process(*args, **kwargs):
    with subprocess.Popen(args, **kwargs) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


def wait_for(predicate, description, seconds=10):
    deadline = time.monotonic() + seconds
    loop = GLib.MainContext.default()
    while time.monotonic() < deadline:
        while loop.pending():
            loop.iteration(False)
        if predicate():
            return
        time.sleep(0.02)
    raise RuntimeError(description)


def send_keys(context, keys):
    for char, code in keys:
        context.ProcessKeyEvent(ord(char), code, 0)
        context.ProcessKeyEvent(ord(char), code, RELEASE)


def verify_engines(store, market, context, commits, preedits):
    """Use the installed settings writer, not hand-written Rime properties."""
    if store.read().get("engine") != "engine-phonoshape":
        raise RuntimeError("A clean installation didn't default to engine 2.0")
    keycodes = {k: start + i for start, keys in ((2, "1234567890"), (16, "qwertyuiop"),
                (30, "asdfghjkl;'"), (44, "zxcvbnm,./")) for i, k in enumerate(keys)}
    keycodes.update({"@": 3, " ": 57})

    def expect(raw, expected):
        commits.clear()
        preedits.clear()
        for key in raw:
            mask = KEY_SHIFT if key == "@" or key.isupper() else 0
            code = keycodes[key.lower()]
            context.ProcessKeyEvent(ord(key), code, mask)
            context.ProcessKeyEvent(ord(key), code, mask | RELEASE)
        wait_for(lambda: bool(preedits) or bool(commits), f"No composition for {raw}")
        if commits:
            raise RuntimeError(f"Premature commit for {raw}: {commits!r}")
        send_keys(context, ((" ", 57),))
        wait_for(lambda: bool(commits), f"No commit for {raw}")
        if commits != [expected]:
            raise RuntimeError(f"{raw} expected {expected!r}, commits={commits!r}")

    expect("wm", "wm")
    expect("sho", "sho")
    commits.clear()
    send_keys(context, [(ch, keycodes[ch]) for ch in "zzsj "])
    wait_for(lambda: bool(commits), "The compact time phrase did not commit")
    if len(commits) != 1 or len(commits[0]) != 6 or not commits[0].isascii() or not commits[0].isdigit():
        raise RuntimeError(f"Invalid compact time: {commits!r}")
    time.strptime(commits[0], "%H%M%S")
    with store.edit() as config:
        config.update(layout="zrm", ps_aux_mode="lower", options={"jianpin": True})
    expect("wopd", "我")
    expect("wm", "我们")
    expect("wo'm", "我们")
    expect("rmb", "人民币")
    store.select_aux("aux-moqi")
    if store.read().get("aux_build"):
        raise RuntimeError("2.0 compiled a classic dictionary")
    expect("woga", "我")
    with store.edit() as config:
        config.update(layout="quanpin", options={"typo_correct": True}, ps_lead=";")
    expect("ni;rx", "你")
    expect("sho", "说")
    expect("zhognguo", "中国")
    store.select_aux("aux-zrm")
    store.import_plugin(market / "wubi86")
    with store.edit() as config:
        config["layout"] = "wubi86"
    expect("wqiy", "你")
    store.import_plugin(market / "aux-moran")
    store.select_aux("aux-moran")
    with store.edit() as config:
        config.update(layout="quanpin", theme="inputbox-light", ps_lead="", options={})
    expect("niRE", "你")
    expect("jintian,3dian", "今天，3点")
    expect("zhangsan123@qq.com", "zhangsan123@qq.com")
    # Exercise both directions of an actual prebuilt directory change while
    # Fcitx is running, including returning to the original built-in table.
    store.select_aux("aux-flypy")
    store.change_plugin("engine-classic", True)
    if not Path(store.read()["aux_build"]).joinpath("nova_wx.table.bin").is_file():
        raise RuntimeError("Returning to classic did not prepare the selected auxiliary table")
    expect("niRX", "你")
    expect("jintian,3dian", "今天，3点")
    store.select_aux("aux-zrm")
    expect("niRE", "你")
    with store.edit() as config:
        config.update(theme="auto", options={"english": True})
    expect("wo'nova", "我nova")
    expect("zhege'novahaoyong", "这个nova好用")
    expect("xi'an", "西安")
    store.change_plugin("engine-phonoshape", True)
    expect("ba'nova", "把nova")
    expect("zhege'novahaoyong", "这个nova好用")
    expect("nihao", "你好")
    print("nova: both engines, live auxiliary dictionaries, Wubi, toggles, input box and email passed")


def verify_market(store, market, context, commits, preedits):
    for name in ("symbols", "datetime", "emoji", "pending-punctuation", "sp-single-letter"):
        store.import_plugin(market / name)
    plugins = store.plugins(store.read())
    store.set_plugin_setting(plugins["symbols"], "lead", "slash")

    def expect_commit(keys, expected):
        commits.clear()
        send_keys(context, keys)
        sequence = "".join(char for char, _ in keys).strip()
        wait_for(lambda: bool(commits), f"The imported plugin did not commit {sequence}")
        if commits != [expected]:
            raise RuntimeError(f"Imported {sequence}: expected {expected!r}, commits={commits!r}")

    expect_commit((("/", 53), ("f", 33), ("h", 35), (" ", 57)), "©")
    expect_commit((("o", 24), ("r", 19), ("q", 16), (" ", 57)), date.today().isoformat())
    expect_commit((("o", 24), ("b", 48), ("q", 16), (" ", 57)), "😂")

    commits.clear()
    preedits.clear()
    send_keys(context, (*NIHAO_KEYS[:-1], (",", 51)))
    wait_for(lambda: "你好，" in preedits, "The punctuation plugin did not queue the previous clause")
    if commits:
        raise RuntimeError(f"Queued punctuation reached the application: {commits!r}")
    expect_commit(NIHAO_KEYS, "你好，你好")
    expect_commit(((".", 52),), "。")
    expect_commit((("x", 45), ("i", 23), ("e", 18), ("x", 45), ("i", 23), ("e", 18), (" ", 57)), "谢谢")

    # The optional single-letter keymap is specific to classic shuangpin.
    store.change_plugin("engine-classic", True)
    with store.edit() as config:
        config["layout"] = "zrm"
    expect_commit((("n", 49), (" ", 57)), "你")
    store.change_plugin("sp-single-letter", False)
    expect_commit((("n", 49), (" ", 57)), "n")

    # Use a single-key test hook so the timer result is visible through IBus.
    code = """return {
  on_filter = function(candidates, ctx)
    if nova.layout(ctx).raw ~= "n" then return candidates end
    if nova.is_idle(ctx) then return {{ text = "呢", start = 0, _end = 1 }} end
    nova.request_idle(ctx, 1000)
    return candidates
  end,
}""".encode("utf-8")
    with tempfile.TemporaryDirectory(prefix="nova-idle-plugin-") as directory:
        path = Path(directory)
        (path / "hook.lua").write_bytes(code)
        digest = hashlib.sha256(code).hexdigest()
        (path / "manifest.yaml").write_text(
            "id: smoke-idle\ntype: hook\nname: Smoke Idle\nversion: 1.0.0\n"
            "author: Nova\nlicense: GPL-3.0\ncapabilities: override_empty_tree\n"
            f"files:\n  hook.lua: {digest}\n", encoding="utf-8")
        store.import_plugin(path)
    commits.clear()
    preedits.clear()
    send_keys(context, (("n", 49),))
    wait_for(lambda: bool(preedits), "The market hook did not start composing", seconds=0.8)
    if "呢" in preedits:
        raise RuntimeError("The market hook ignored the configured idle delay")
    wait_for(lambda: "呢" in preedits, "The idle timer did not refresh the market hook candidate", seconds=4)
    expect_commit(((" ", 57),), "呢")

    store.change_plugin("smoke-idle", False)
    expect_commit((("n", 49), (" ", 57)), "n")
    print("nova: market symbols, date, emoji, pending punctuation, idle hooks and live disabling passed")


def prepare_voice(store, env, voice_pack, voice_sample):
    # Never expose a real capture program to the test session.
    fixtures = store.data.parent / "voice-fixture"
    fixtures.mkdir()
    env["NOVA_VOICE_FIXTURE"] = str(fixtures)
    for name in ("pw-record", "parec", "arecord"):
        path = fixtures / name
        shutil.copyfile(Path(__file__).with_name("voice-fixture.py"), path)
        path.chmod(0o755)
    env["PATH"] = f"{fixtures}:{env['PATH']}"
    if voice_pack and voice_sample:
        shutil.copyfile(voice_sample, fixtures / "test.pcm")
        store.import_plugin(voice_pack)
    else:
        engine = store.data / "nova-tools/nova-voice-engine"
        engine.unlink()
        engine.symlink_to(fixtures / "pw-record")
        plugin = fixtures / "voice-pack"
        plugin.mkdir()
        manifest = ("id: test-voice\ntype: voice\nname: Test\nversion: 1.0.0\n"
                    "author: Nova\nlicense: Custom\nfiles:\n")
        for name in ("model.int8.onnx", "tokens.txt", "silero_vad.onnx"):
            (plugin / name).write_bytes(b"mock")
            manifest += f"  {name}: {hashlib.sha256(b'mock').hexdigest()}\n"
        (plugin / "manifest.yaml").write_text(manifest)
        store.import_plugin(plugin)
    (store.user / "nova_learned.txt").write_text("a\t词块\t1\t0\nb\t无效\t1\t1\nc\t星语\t2\t0\n")


def verify_voice(store, context, commits, properties):
    root = store.data.parent / "voice-fixture"
    marker = root / "listening"
    inference = root / "inference"
    real = (root / "test.pcm").exists()
    alt = (0xffea, 100)
    ctrl = (0xffe4, 97)

    def press(key, release=False):
        modifier = 8 if key == alt else 4 if key == ctrl else 0
        return context.ProcessKeyEvent(*key, (RELEASE | modifier) if release else 0)

    def hold(key):
        marker.unlink(missing_ok=True)
        if not press(key):
            raise RuntimeError("The application received a voice trigger press")
        wait_for(marker.is_file, "Holding the configured voice key did not start the fixture recorder", seconds=12)
        time.sleep(0.08)  # Let the helper drain the first complete audio frame.

    def no_recording(key, *, quick=False):
        marker.unlink(missing_ok=True)
        press(key)
        if not quick:
            time.sleep(0.45)
        press(key, True)
        time.sleep(0.28)
        if marker.exists():
            raise RuntimeError("Voice recorder started in a protected context or for a modifier tap")

    def purpose(value):
        properties.Set(f"{IBUS}.InputContext", "ContentType",
                       dbus.Struct((dbus.UInt32(value), dbus.UInt32(0)), signature="uu"))

    context.Reset()
    commits.clear()
    no_recording(alt)
    with store.edit() as config:
        config["voice_enabled"] = True
    forwarded = []
    context.connect_to_signal("ForwardKeyEvent", lambda sym, code, flags: forwarded.append((sym, flags)))
    no_recording(alt, quick=True)
    wait_for(lambda: len(forwarded) >= 2, "A short Alt tap was swallowed")
    if [sym for sym, _ in forwarded[:2]] != [alt[0], alt[0]] or not forwarded[1][1] & RELEASE:
        raise RuntimeError("The modifier tap was not forwarded as a press/release pair")
    purpose(8)  # GTK_INPUT_PURPOSE_PASSWORD
    no_recording(alt)
    purpose(0)
    if not real:
        commits.clear()
        hold(alt)
        if not press(alt, True):
            raise RuntimeError("Alt release would steal focus in a client with a menu bar")
        wait_for(lambda: commits == ["星语输入法。"], "Alt voice did not commit")
        commits.clear()
    hold(alt)
    press((0xff1b, 1))  # Esc
    press((0xff1b, 1), True)
    press(alt, True)
    hold(alt)
    context.FocusOut()
    context.FocusIn()
    if not press(alt, True):
        raise RuntimeError("The original modifier release escaped after focus returned")
    hold(alt)
    context.FocusOut()
    # The key went up in a different application. The original context must
    # accept a new press immediately without waiting for the missing release.
    context.FocusIn()
    hold(alt)
    purpose(8)
    purpose(0)
    press(alt, True)
    if not real:
        inference.unlink(missing_ok=True)
        hold(alt)
        press(alt, True)
        wait_for(inference.is_file, "No recording was sent for recognition")
        context.FocusOut()
        context.FocusIn()
    with store.edit() as config:
        config["voice_hotkey"] = "right_ctrl"
    no_recording(alt)
    while GLib.MainContext.default().pending():
        GLib.MainContext.default().iteration(False)
    if commits:
        raise RuntimeError(f"Cancelled or unfocused voice leaked into the client: {commits!r}")
    hold(ctrl)
    if not press(ctrl, True):
        raise RuntimeError("The application received a voice trigger release")
    wait_for(lambda: bool(commits), "Voice did not commit after key release", seconds=30)
    if real:
        if len(commits) != 1 or "输入" not in commits[0]:
            raise RuntimeError(f"Unexpected offline transcription: {commits!r}")
        print("nova: speech sample through the real offline engine:", commits[0])
    elif commits != ["星语输入法。"]:
        raise RuntimeError(f"Unexpected voice output: {commits!r}")
    if not real:
        commits.clear()
        with store.edit() as config:
            config["voice_polish"] = False
        hold(ctrl)
        press(ctrl, True)
        wait_for(lambda: commits == ["星语输入法"], "Warm worker did not reload the polish setting")
    store.change_plugin(store.read()["voice_pack"], False)
    if store.read().get("voice_enabled"):
        raise RuntimeError("Voice remains enabled without a model")
    no_recording(ctrl)
    print("nova: voice activation, release, Esc, privacy, focus, late responses and live options passed")


def verify_input(bus, with_rime, aux=None, store=None, market=None):
    controller = dbus.Interface(bus.get_object("org.fcitx.Fcitx5", "/controller"), CONTROLLER)
    ibus = dbus.Interface(bus.get_object(IBUS, "/org/freedesktop/IBus"), IBUS)
    path = ibus.CreateInputContext("nova-ibus-smoke")
    context = dbus.Interface(bus.get_object(IBUS, path), f"{IBUS}.InputContext")
    commits = []
    preedits = []
    context.connect_to_signal("CommitText", lambda text: commits.append(str(text[2])))
    context.connect_to_signal("UpdatePreeditText", lambda text, *_: preedits.append(str(text[2])))
    context.SetCapabilities(PREEDIT | FOCUS)
    context.FocusIn()

    # Both engines can deploy schemas asynchronously on first use.
    flow = ("nova", "rime", "nova") if with_rime else ("nova",)
    for engine in flow:
        controller.SetCurrentIM(engine)
        if controller.CurrentInputMethod() != engine:
            raise RuntimeError(f"Fcitx could not activate {engine}")
        preedits.clear()
        commits.clear()

        next_attempt = 0

        def committed():
            nonlocal next_attempt
            if commits:
                return True
            if time.monotonic() >= next_attempt:
                context.Reset()
                send_keys(context, NIHAO_KEYS)
                next_attempt = time.monotonic() + 1
            return False

        wait_for(committed, f"{engine} did not commit through IBus", seconds=25)
        if commits != ["你好"] or not any(preedits):
            raise RuntimeError(f"{engine}: commits={commits!r}, preedits={preedits!r}")
        print(f"{engine}: IBus preedit and commit 你好")

    # Right Shift changes Nova's language. Left Shift belongs to Fcitx, so
    # it switches to the system English keyboard and then back to Nova.
    context.ProcessKeyEvent(RIGHT_SHIFT, 54, 0)
    context.ProcessKeyEvent(RIGHT_SHIFT, 54, KEY_SHIFT | RELEASE)
    if controller.CurrentInputMethod() != "nova" or context.ProcessKeyEvent(ord("n"), 49, 0):
        raise RuntimeError("Right Shift did not enter Nova's English mode")
    context.ProcessKeyEvent(ord("n"), 49, RELEASE)
    for expected in ("keyboard-us", "nova"):
        context.ProcessKeyEvent(LEFT_SHIFT, 42, 0)
        context.ProcessKeyEvent(LEFT_SHIFT, 42, KEY_SHIFT | RELEASE)
        if controller.CurrentInputMethod() != expected:
            raise RuntimeError(f"Fcitx's temporary switch did not select {expected}")
    commits.clear()
    send_keys(context, NIHAO_KEYS)
    wait_for(lambda: commits == ["你好"], "Fcitx switched back to Nova but left its mode set to English", seconds=3)
    print("nova: Fcitx's temporary switch back to Nova restored Chinese input")

    if aux:
        commits.clear()
        context.Reset()
        send_keys(context, (("n", 49), ("i", 23), ("W", 17), ("Q", 16), (" ", 57)))
        wait_for(lambda: bool(commits), "Nova did not commit after rebuilt Wubi auxiliary input")
        if commits != ["你"]:
            raise RuntimeError(f"Wubi auxiliary code niWQ: commits={commits!r}")
        print("nova: rebuilt Wubi auxiliary code niWQ committed 你")

    if market is not None:
        if not aux:
            verify_engines(store, market, context, commits, preedits)
        verify_market(store, market, context, commits, preedits)
        properties = dbus.Interface(bus.get_object(IBUS, path), dbus.PROPERTIES_IFACE)
        verify_voice(store, context, commits, properties)
    context.FocusOut()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--with-rime", action="store_true", help="also test the installed fcitx5-rime add-on")
    parser.add_argument("--installer", type=Path, help="install an extracted release bundle using its default mode")
    parser.add_argument("--wubi-aux", action="store_true", help="rebuild the classic Wubi auxiliary dictionary from the market")
    parser.add_argument("--market-dir", type=Path, help="test import and live use of plugins from nova-plugins/plugins")
    parser.add_argument("--voice-pack", type=Path, help="use the real local .novaplugin voice pack")
    parser.add_argument("--voice-sample", type=Path, help="test .f32le PCM (16 kHz mono) with the real engine")
    args = parser.parse_args()
    if args.wubi_aux and not args.market_dir:
        parser.error("--wubi-aux requires --market-dir")
    if bool(args.voice_pack) != bool(args.voice_sample) or (args.voice_pack and not args.market_dir):
        parser.error("--voice-pack and --voice-sample require each other and --market-dir")
    root = Path(__file__).resolve().parents[1]
    DBusGMainLoop(set_as_default=True)

    with tempfile.TemporaryDirectory(prefix="nova-ibus-") as temp:
        directory = Path(temp)
        config = directory / "config"
        config.mkdir()
        (config / "config").write_text(
            "[Hotkey]\nModifierOnlyKeyTimeout=1000\n[Hotkey/AltTriggerKeys]\n0=Shift_L\n",
            encoding="utf-8",
        )
        runtime = directory / "runtime"
        runtime.mkdir(mode=0o700)
        engines = ["keyboard-us", "nova"]
        if args.with_rime:
            engines.append("rime")
        profile = ["[Groups/0]", "Name=Test", "Default Layout=us", "DefaultIM=nova"]
        for index, engine in enumerate(engines):
            profile.extend((f"[Groups/0/Items/{index}]", f"Name={engine}"))
        profile.extend(("[GroupOrder]", "0=Test"))
        (config / "profile").write_text("\n".join(profile) + "\n", encoding="utf-8")

        os.environ.update(HOME=temp, XDG_DATA_HOME=str(directory / "share"), XDG_CACHE_HOME=str(directory / "cache"))
        env = dict(os.environ, FCITX_DATA_HOME=str(directory / "data"),
                   FCITX_CONFIG_HOME=str(config), XDG_DATA_HOME=str(directory / "share"),
                   XDG_CONFIG_HOME=str(directory / "xdg-config"), XDG_RUNTIME_DIR=str(runtime),
                   XDG_SESSION_TYPE="wayland", XDG_CURRENT_DESKTOP="GNOME")
        for name in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "IBUS_ADDRESS"):
            env.pop(name, None)
        installer = [args.installer.resolve()] if args.installer else [root / "scripts/install.sh", "--standard-panel"]
        subprocess.run(installer, env=env, check=True)
        store = None
        if args.wubi_aux or args.market_dir:
            sys.path.insert(0, str(directory / "data/nova-tools"))
            from store import Store
            store = Store(directory / "data")
        if args.market_dir:
            prepare_voice(store, env, args.voice_pack, args.voice_sample)
            (store.user / "nova_phrases.txt").write_text("{{time_compact}}\tzzsj\n", encoding="utf-8")
        if args.wubi_aux:
            store.import_plugin(args.market_dir / "aux-wubi")
            store.change_plugin("engine-classic", True)
            store.select_aux("aux-wubi")

        with start_process("dbus-daemon", "--session", "--nofork", "--print-address=1",
                           env=env, stdout=subprocess.PIPE, text=True) as daemon:
            address = daemon.stdout.readline().strip()
            if not address:
                raise RuntimeError("Could not start the isolated D-Bus daemon")
            env["DBUS_SESSION_BUS_ADDRESS"] = address
            enabled = "keyboard,nova,dbus,ibusfrontend"
            if args.with_rime:
                enabled += ",rime"
            log = directory / "fcitx.log"
            with log.open("w") as output:
                with start_process("fcitx5", "-D", "--disable=all", f"--enable={enabled}",
                                   "--verbose", "default=4,key_trace=5",
                                   env=env, stdout=output, stderr=subprocess.STDOUT):
                    bus = dbus.bus.BusConnection(address)
                    try:
                        wait_for(lambda: bus.name_has_owner(IBUS) and bus.name_has_owner("org.fcitx.Fcitx5"),
                                 "Fcitx did not register its controller and IBus frontend")
                        verify_input(bus, args.with_rime, args.wubi_aux, store, args.market_dir)
                    except Exception:
                        print(log.read_text(encoding="utf-8", errors="replace"))
                        raise
                    finally:
                        bus.close()


if __name__ == "__main__":
    main()
