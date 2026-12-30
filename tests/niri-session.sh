#!/usr/bin/env bash
# Private helper for scripts/test-niri.sh.
set -euo pipefail
[[ "$PWD" == /work && "$HOME" == /work/home && "$XDG_RUNTIME_DIR" == /work/run ]]
if [[ -z ${DBUS_SESSION_BUS_ADDRESS:-} ]]; then
    mkdir -m700 "$HOME" "$XDG_RUNTIME_DIR"
    cat >bus.conf <<'XML'
<busconfig>
 <type>session</type><listen>unix:tmpdir=/tmp</listen><auth>EXTERNAL</auth>
 <policy context="default"><allow send_destination="*"/><allow receive_sender="*"/><allow own="*"/></policy>
</busconfig>
XML
    exec dbus-run-session --config-file=/work/bus.conf -- bash /tests/niri-session.sh
fi
trap 'echo "Niri test stopped at line $LINENO" >&2; tail -n 12 ./*.log >&2 || :' ERR
export DISPLAY=:199 XAUTHORITY=/work/run/auth
touch "$XAUTHORITY"
xauth add "$DISPLAY" . "$(mcookie)"
Xvfb "$DISPLAY" -screen 0 1600x1000x24 -nolisten tcp -noreset -auth "$XAUTHORITY" >x.log 2>&1 &
export TEST_XPID=$!
for i in {1..100}; do
    kill -0 "$TEST_XPID"
    if xdpyinfo >/dev/null 2>&1; then break; fi
    sleep .05
done
read -r pid </tmp/.X199-lock
[[ $pid == "$TEST_XPID" ]]
cat >niri.kdl <<'KDL'
input {
    keyboard { xkb { layout "us"; }; }
}
layout {
    gaps 10
    default-column-width { proportion 0.5; }
    border { off; }
}
hotkey-overlay { skip-at-startup; }
animations { off; }
KDL
export NIRI_CONFIG=/work/niri.kdl
niri validate
niri >niri.log 2>&1 &
niri_pid=$!
for i in {1..160}; do
    kill -0 "$niri_pid"
    if grep -q 'listening on X11 socket' niri.log; then break; fi
    sleep .05
done
export NIRI_SOCKET WAYLAND_DISPLAY DISPLAY
NIRI_SOCKET=$(find "$XDG_RUNTIME_DIR" -type s -name 'niri*.sock' -print -quit)
WAYLAND_DISPLAY=$(sed -n 's/.*listening on Wayland socket: \(wayland-[0-9]*\)$/\1/p' niri.log | head -1)
DISPLAY=$(sed -n 's/.*listening on X11 socket: \(:[0-9]*\)$/\1/p' niri.log | head -1)
echo "Niri test display $WAYLAND_DISPLAY"
[[ -S "$NIRI_SOCKET" && -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" && "$DISPLAY" == :[0-9]* && "$DISPLAY" != :199 ]]

base="$HOME/.local/share/nova-niri"
launcher="$base/nova-niri"
data="$base/share/fcitx5"
config="$HOME/.config/nova-niri/fcitx5"
auto="$HOME/.config/autostart/org.novaime.Niri.desktop"
ordinary="$HOME/.local/share/fcitx5"
mkdir -p "$ordinary/addon" "$HOME/.config/fcitx5"
echo original >"$ordinary/addon/waylandim.conf"
echo preserved >"$HOME/.config/fcitx5/marker"
FCITX_DATA_HOME="$ordinary" /package/install.sh --no-autostart >install.log 2>&1
test ! -e "$auto"
test ! -e "$ordinary/addon/nova.conf"
test ! -e "$ordinary/addon/classicui.conf"
grep -Fxq original "$ordinary/addon/waylandim.conf"
grep -Fxq preserved "$HOME/.config/fcitx5/marker"
grep -Fxq Name=keyboard-us "$config/profile"
grep -Fxq Name=nova "$config/profile"
echo '# custom' >> "$config/profile"
mkdir -p "$data/nova"
echo keep >"$data/nova/marker"
before=$(readlink "$data/nova-data")
/package/install.sh >>install.log 2>&1
[[ "$before" == "$(readlink "$data/nova-data")" ]]
grep -Fxq '# custom' "$config/profile"
grep -Fxq keep "$data/nova/marker"
grep -Fxq 'OnlyShowIn=niri;' "$auto"
mkdir early normal late
/usr/lib/systemd/user-generators/systemd-xdg-autostart-generator /work/normal /work/early /work/late
grep -Fq 'systemd-xdg-autostart-condition "niri" ""' ./*/app-org.novaime.Niri@autostart.service
for desktop in niri KDE GNOME; do
    if XDG_CURRENT_DESKTOP="$desktop" /usr/lib/systemd/systemd-xdg-autostart-condition niri ""; then
        [[ "$desktop" == niri ]]
    else
        [[ "$desktop" != niri ]]
    fi
    XDG_CURRENT_DESKTOP="$desktop" python3 -IB - <<'PY'
import os
import gi
gi.require_version("GioUnix", "2.0")
from gi.repository import GioUnix
app = GioUnix.DesktopAppInfo.new("org.novaime.Niri.Settings.desktop")
assert app.should_show() == (os.environ["XDG_CURRENT_DESKTOP"] == "niri")
PY
done
cp "$data/addon/waylandim.conf" managed.conf
echo original >"$data/addon/waylandim.conf"
if /package/install.sh >>install.log 2>&1; then exit 1; fi
grep -Fxq original "$data/addon/waylandim.conf"
mv managed.conf "$data/addon/waylandim.conf"
/package/install.sh --no-autostart >>install.log 2>&1
test ! -e "$auto"
grep -Fxq keep "$data/nova/marker"
echo 'Niri install, repeat install, desktop visibility and autostart conditions passed.'
# Leave the regular test Fcitx free to use its stock Wayland module.
mv "$ordinary/addon/waylandim.conf" "$ordinary/original.conf"
pid_of_fcitx() {
    busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus \
        GetConnectionUnixProcessID s org.fcitx.Fcitx5 2>/dev/null | cut -d' ' -f2
}
fcitx5 -D >original.log 2>&1 &
old=$!
for i in {1..100}; do
    [[ "$(pid_of_fcitx || :)" != "$old" ]] || break
    sleep .05
done
[[ "$(pid_of_fcitx)" == "$old" ]]
ln -s "$NIRI_SOCKET" /work/other.sock
if XDG_CURRENT_DESKTOP=KDE "$launcher" --restart 2>/dev/null ||
   HIKARI_NIRI_PREVIEW=1 "$launcher" --restart 2>/dev/null ||
   WAYLAND_DISPLAY="$WAYLAND_DISPLAY-restricted" "$launcher" --restart 2>/dev/null ||
   NIRI_SOCKET=/work/other.sock "$launcher" --restart 2>/dev/null; then
    echo 'Unexpected cross-session launch' >&2
    exit 1
fi
[[ "$(pid_of_fcitx)" == "$old" ]]
"$launcher" --autostart >nova.log 2>&1 &
nova=$!
for i in {1..160}; do
    if "$launcher" --status 2>/dev/null; then break; fi
    kill -0 "$nova"
    sleep .05
done
[[ "$(pid_of_fcitx)" == "$nova" ]]
"$launcher" --start
[[ "$(pid_of_fcitx)" == "$nova" ]]
for module in classicui waylandim; do
    grep -Fq "$data/nova-runtime/" /proc/"$nova"/maps
    grep -Fq "libnova-$module.so" /proc/"$nova"/maps
done
echo 'Niri same-session handoff, duplicate start and cross-session refusal passed.'
export QT_QPA_PLATFORM=wayland GDK_BACKEND=wayland
python3 -IB /tests/niri-input.py
"$launcher" --restart >restart.log 2>&1
"$launcher" --status
[[ "$(pid_of_fcitx)" != "$nova" ]]
python3 -IB /tests/niri-input.py restarted
