#!/bin/sh
# Linxr Virtual Desktop manager (runs inside the Alpine guest as root).
#
# A headless X display (Xvfb :1) with Openbox + tint2 or XFCE4, exported with
# x11vnc on port 5900 and with noVNC (websockify) on port 6080.
#
# Commands (each prints a one-line JSON object as its last line of output):
#   status                          current state
#   start [WxH] [openbox|xfce4]     start the desktop, or keep it if it already
#                                   runs with these settings. Returns only when
#                                   Xvfb, the window manager, x11vnc (:5900) and
#                                   websockify (:6080) are up, or fails naming
#                                   the component that is not.
#   stop                            stop everything (safe to repeat)
#   restart                         stop, then start with the saved settings
#   install [openbox|xfce4]         install the packages (log: install.log)
#   app <terminal|files|editor|calculator>
#                                   open an app from the allow-list
#   log [name] [lines]              print a log (desktop, install, xvfb, wm,
#                                   panel, x11vnc, websockify, apps)
#
# Exit codes: 0 ok, 1 failed, 2 bad argument, 3 not installed,
#             4 desktop not running, 75 busy (another start or install).
#
# Files (api_server.py reads the same files; keep both in sync):
#   /etc/linxr/desktop.conf          RES= and WM= of the last start (persistent)
#   /run/linxr-desktop/<name>.pid    one pid per component; monitor.pid is the
#                                    supervisor that owns and restarts them
#   /run/linxr-desktop/phase         starting | running | degraded | failed | stopped
#   /run/linxr-desktop/error         last error, one line
#   /run/linxr-desktop/install.*     state (running|ok|failed), pid, error, mode
#   /var/log/linxr-desktop/*.log     logs
# /run, /tmp and /var/log are tmpfs in the Linxr VM, so after a VM reboot the
# desktop is "stopped" with no stale locks, and "start" brings it back with the
# saved settings.

PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")

DISPLAY_NUM=":1"
X_SOCKET="/tmp/.X11-unix/X1"
X_LOCK="/tmp/.X1-lock"
VNC_PORT=5900
WEB_PORT=6080
STATE_DIR="/run/linxr-desktop"
LOG_DIR="/var/log/linxr-desktop"
CONF_FILE="/etc/linxr/desktop.conf"
NOVNC_DIR="/usr/share/novnc"
DEFAULT_RES="1280x720"
DEFAULT_WM="openbox"
# Seconds "start" waits for every component. XFCE under QEMU TCG can take a
# minute or more on a slow phone.
START_TIMEOUT="${LINXR_DESKTOP_START_TIMEOUT:-540}"
# A crashed component is restarted at most this many times within 10 minutes.
MAX_RESTARTS=5
MANAGED_MARK="linxr-desktop:managed"
PRELOAD_SO="/usr/local/lib/liblinxr-pixbuf-preload.so"

# Apps come from linxr-desktop app <id>. Keep api_server.py DESKTOP_APPS in sync.
COMMON_PKGS="xvfb x11vnc novnc websockify dbus dbus-x11 font-dejavu font-misc-misc adwaita-icon-theme hicolor-icon-theme galculator xsetroot"
OPENBOX_PKGS="openbox tint2 xterm pcmanfm mousepad"
XFCE_PKGS="xfce4 xfce4-terminal thunar mousepad xfce4-appfinder xfce4-screenshooter xfce4-taskmanager xfce4-whiskermenu-plugin adw-gtk3 ristretto xarchiver htop bash-completion epiphany font-noto gsettings-desktop-schemas xrdb"
DEBIAN_ROOT="/var/lib/linxr/debian"
DEBIAN_HOST_PKGS="debootstrap debian-archive-keyring xz tar curl bash zstd"
DEBIAN_APT_PKGS="xfce4 xfce4-whiskermenu-plugin xfce4-terminal thunar mousepad ristretto xarchiver xfce4-appfinder xfce4-taskmanager galculator gnome-themes-extra arc-theme adwaita-icon-theme dbus-x11 sudo curl wget htop ca-certificates epiphany-browser fonts-dejavu"

mkdir -p "$STATE_DIR" "$LOG_DIR" 2>/dev/null

# ── Helpers ──────────────────────────────────────────────────────────────────

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG_DIR/desktop.log"
}

say() {
    echo "$*"
    log "$*"
}

have() {
    command -v "$1" >/dev/null 2>&1
}

json_escape() {
    [ -n "$1" ] || return 0
    printf '%s' "$1" | tr '\n\r\t' '   ' | tr -d '\000-\037' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Print {"ok": false, "error": ...} and exit with the given code.
die() {
    _code=$1
    shift
    echo "Error: $*" >&2
    printf '{"ok": false, "code": %s, "error": "%s"}\n' "$_code" "$(json_escape "$*")"
    exit "$_code"
}

# kill -0 also succeeds for zombies, so read the state from /proc instead.
pid_alive() {
    [ -n "${1:-}" ] && [ -r "/proc/$1/stat" ] || return 1
    IFS= read -r _stat_line 2>/dev/null <"/proc/$1/stat" || return 1
    # Process names may contain spaces and closing parentheses.
    case "${_stat_line##*) }" in
        ""|Z\ *) return 1 ;;
        *) return 0 ;;
    esac
}

read_pid() {
    cat "$STATE_DIR/$1.pid" 2>/dev/null
}

comp_alive() {
    IFS= read -r _component_pid 2>/dev/null <"$STATE_DIR/$1.pid" || return 1
    pid_alive "$_component_pid"
}

# True when something listens on the TCP port (any address).
port_listening() {
    case "$1" in
        5900) _hex=:170C ;;
        6080) _hex=:17C0 ;;
        *) _hex=$(printf ':%04X' "$1") ;;
    esac
    for _table in /proc/net/tcp /proc/net/tcp6; do
        [ -r "$_table" ] || continue
        while read -r _slot _addr _peer _state _rest; do
            case "$_addr/$_state" in *"$_hex/0A") return 0 ;; esac
        done <"$_table"
    done
    return 1
}

log_tail() {
    tail -n "${2:-5}" "$LOG_DIR/$1.log" 2>/dev/null
}

normalize_wm() {
    case "${1:-}" in
        ""|openbox|lightweight) echo openbox ;;
        xfce4|xfce|full) echo xfce4 ;;
        debian|ubuntu|glibc) echo debian ;;
        *) return 1 ;;
    esac
}

valid_res() {
    case "${1:-}" in
        *x*x*|x*|*x|*[!0-9x]*|"") return 1 ;;
        *x*) ;;
        *) return 1 ;;
    esac
    _w=${1%x*}
    _h=${1#*x}
    [ ${#_w} -le 4 ] && [ ${#_h} -le 4 ] || return 1
    [ "$_w" -ge 320 ] && [ "$_w" -le 4096 ] && [ "$_h" -ge 240 ] && [ "$_h" -le 4096 ]
}

conf_get() {
    _v=
    if [ -r "$CONF_FILE" ]; then
        while IFS= read -r _line || [ -n "$_line" ]; do
            case "$_line" in "$1="*) _v=${_line#*=} ;; esac
        done <"$CONF_FILE"
    fi
    echo "${_v:-$2}"
}

get_res() {
    _r=$(conf_get RES "$DEFAULT_RES")
    if valid_res "$_r"; then echo "$_r"; else echo "$DEFAULT_RES"; fi
}

get_wm() {
    normalize_wm "$(conf_get WM "$DEFAULT_WM")" 2>/dev/null || echo "$DEFAULT_WM"
}

save_conf() {
    mkdir -p "${CONF_FILE%/*}"
    printf 'RES=%s\nWM=%s\n' "$1" "$2" >"$CONF_FILE.tmp" && mv "$CONF_FILE.tmp" "$CONF_FILE"
}

base_installed() {
    have Xvfb && have x11vnc && have websockify && [ -f "$NOVNC_DIR/vnc.html" ]
}

wm_installed() {
    case "$1" in
        xfce4) have xfwm4 && have xfce4-panel ;;
        debian) [ -x "$DEBIAN_ROOT/usr/bin/xfwm4" ] && [ -x "$DEBIAN_ROOT/usr/bin/xfce4-panel" ] ;;
        *) have openbox ;;
    esac
}

is_installed() {
    base_installed && wm_installed "$1"
}

set_phase() {
    echo "$1" >"$STATE_DIR/phase"
}

get_phase() {
    IFS= read -r _current_phase 2>/dev/null <"$STATE_DIR/phase" || _current_phase=stopped
    echo "$_current_phase"
}

set_error() {
    printf '%s\n' "$*" >"$STATE_DIR/error"
    log "ERROR: $*"
}

clear_error() {
    rm -f "$STATE_DIR/error"
}

# One lock for start/restart so two callers cannot interleave.
take_lock() {
    if ! mkdir "$STATE_DIR/lock" 2>/dev/null; then
        pid_alive "$(cat "$STATE_DIR/lock/pid" 2>/dev/null)" && return 1
        rm -rf "$STATE_DIR/lock"
        mkdir "$STATE_DIR/lock" 2>/dev/null || return 1
    fi
    echo $$ >"$STATE_DIR/lock/pid"
    trap 'rm -rf "$STATE_DIR/lock"' EXIT
}

install_running() {
    [ "$(cat "$STATE_DIR/install.state" 2>/dev/null)" = "running" ] && pid_alive "$(read_pid install)"
}

desktop_healthy() {
    comp_alive xvfb && [ -S "$X_SOCKET" ] && comp_alive wm &&
        comp_alive x11vnc && port_listening "$VNC_PORT" &&
        comp_alive websockify && port_listening "$WEB_PORT"
}

# ── Configuration files ──────────────────────────────────────────────────────
# Files carrying the managed marker are rewritten on every start so fixes
# reach existing users. A file without the marker (edited by the user, or
# rewritten by xfconfd after a settings change) is left alone.

write_managed() {
    if [ -f "$1" ] && ! grep -q "$MANAGED_MARK" "$1" 2>/dev/null; then
        cat >/dev/null
        return 0
    fi
    mkdir -p "${1%/*}"
    cat >"$1.tmp" && mv "$1.tmp" "$1"
}

setup_openbox_config() {
    write_managed /root/.config/openbox/menu.xml <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- $MANAGED_MARK: delete this line to keep your own changes -->
<openbox_menu xmlns="http://openbox.org/3.4/menu">
<menu id="root-menu" label="Linxr">
  <item label="Terminal">
    <action name="Execute"><command>xterm -geometry 90x28 -title "Linxr Terminal"</command></action>
  </item>
  <item label="File Manager">
    <action name="Execute"><command>pcmanfm /root</command></action>
  </item>
  <item label="Text Editor">
    <action name="Execute"><command>mousepad</command></action>
  </item>
  <item label="Calculator">
    <action name="Execute"><command>galculator</command></action>
  </item>
  <separator />
  <item label="Reload Openbox settings">
    <action name="Reconfigure" />
  </item>
  <item label="Restart Openbox">
    <action name="Restart" />
  </item>
</menu>
</openbox_menu>
EOF

    write_managed /root/.config/tint2/tint2rc <<EOF
# $MANAGED_MARK: delete this line to keep your own changes
panel_items = LTSC
panel_position = top center horizontal
panel_size = 100% 40
panel_margin = 0 0
panel_padding = 4 2 4
panel_background_id = 1
wm_menu = 1
panel_dock = 0
panel_layer = top

rounded = 0
border_width = 0
background_color = #1a1a24 95
border_color = #2d2d3d 100

launcher_padding = 4 2
launcher_background_id = 0
launcher_icon_size = 28
launcher_item_app = /usr/share/applications/xterm.desktop
launcher_item_app = /usr/share/applications/pcmanfm.desktop
launcher_item_app = /usr/share/applications/org.xfce.mousepad.desktop
# tint2 17.1.3 segfaults when the xterm and galculator launchers share a
# panel (seen on Alpine 3.24), so the calculator is in the Openbox menu only.

taskbar_mode = single_desktop
taskbar_padding = 2 2 2
taskbar_background_id = 0
taskbar_active_background_id = 0

time1_format = %H:%M
time1_font = Sans 11
clock_font_color = #ffffff 100
clock_padding = 6 2
clock_background_id = 0

systray_padding = 4 2
systray_background_id = 0
systray_sort = ascending
systray_icon_size = 22
EOF
}

write_browser_wrapper() {
    _r=${1:-}
    mkdir -p "$_r/usr/local/bin" "$_r/usr/share/applications"
    cat >"$_r/usr/local/bin/linxr-browser.tmp" <<'BEOF'
#!/bin/sh
export GTK_USE_PORTAL=0
export GIO_USE_VFS=local
export GDK_GL=disable
export LIBGL_DRIVERS_PATH=/nonexistent
export WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1
export WEBKIT_DISABLE_DMABUF_RENDERER=1
if command -v chromium >/dev/null 2>&1; then
    exec chromium --no-sandbox --disable-dev-shm-usage --disable-gpu "$@"
elif command -v chromium-browser >/dev/null 2>&1; then
    exec chromium-browser --no-sandbox --disable-dev-shm-usage --disable-gpu "$@"
elif command -v firefox >/dev/null 2>&1; then
    exec firefox "$@"
elif command -v firefox-esr >/dev/null 2>&1; then
    exec firefox-esr "$@"
elif command -v epiphany >/dev/null 2>&1; then
    exec epiphany "$@"
elif command -v epiphany-browser >/dev/null 2>&1; then
    exec epiphany-browser "$@"
elif command -v netsurf >/dev/null 2>&1; then
    exec netsurf "$@"
fi
echo "No web browser installed." >&2
exit 1
BEOF
    chmod +x "$_r/usr/local/bin/linxr-browser.tmp" && mv "$_r/usr/local/bin/linxr-browser.tmp" "$_r/usr/local/bin/linxr-browser"

    write_managed "$_r/usr/share/applications/linxr-browser.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Web Browser
GenericName=Web Browser
Comment=Browse the web (Chromium / Firefox / GNOME Web)
Exec=/usr/local/bin/linxr-browser %U
Icon=web-browser
Categories=Network;WebBrowser;
MimeType=text/html;text/xml;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;
Terminal=false
StartupNotify=true
EOF
}

write_wallpaper() {
    _wp=/etc/linxr/wallpaper.png
    _wp_flag=/etc/linxr/.wallpaper_v1
    if [ -f "$_wp_flag" ] && [ -s "$_wp" ]; then
        return 0
    fi
    have python3 || return 0
    mkdir -p /etc/linxr
    python3 - "$_wp" <<'WPEOF'
import struct, sys, zlib

out = sys.argv[1]
w, h = 1280, 720
rows = bytearray()
for y in range(h):
    t = y / (h - 1)
    rows.append(0)
    # Deep midnight-slate to indigo vertical gradient with a subtle teal horizon glow
    r_base = int(14 + 14 * t)
    g_base = int(20 + 18 * (1.0 - abs(t - 0.55) * 1.4))
    b_base = int(38 + 38 * t)
    g_base = max(16, min(52, g_base))
    row = bytes((r_base, g_base, b_base)) * w
    rows.extend(row)

def chunk(tag, data):
    return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", zlib.crc32(tag + data) & 0xffffffff)

ihdr = struct.pack("!IIBBBBB", w, h, 8, 2, 0, 0, 0)
idat = zlib.compress(bytes(rows), 6)
with open(out + ".tmp", "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b""))
WPEOF
    if [ -s "$_wp.tmp" ]; then
        mv "$_wp.tmp" "$_wp"
        touch "$_wp_flag"
    else
        rm -f "$_wp.tmp"
    fi
}

setup_xfce_config() {
    _r=${1:-}
    mkdir -p "$_r/root/Desktop" "$_r/root/Downloads" "$_r/root/Documents" "$_r/etc/linxr"
    write_browser_wrapper "$_r"
    write_wallpaper
    [ -n "$_r" ] && [ -s /etc/linxr/wallpaper.png ] && cp /etc/linxr/wallpaper.png "$_r/etc/linxr/wallpaper.png" 2>/dev/null || true
    _xc="$_r/root/.config/xfce4/xfconf/xfce-perchannel-xml"
    _xfce_v5_flag="$_r/etc/linxr/.xfce_defaults_v5"
    if [ ! -f "$_xfce_v5_flag" ]; then
        rm -f "$_r/root/Desktop/Terminal.desktop" "$_r/root/Desktop/Files.desktop" "$_r/root/Desktop/SharedFolder.desktop" \
              "$_r/root/Desktop/Editor.desktop" "$_r/root/Desktop/Calculator.desktop" \
              "$_r/root/Desktop/Browser.desktop" "$_r/root/Desktop/Images.desktop" "$_r/root/Desktop/AppFinder.desktop" \
              "$_r/root/.config/gtk-3.0/settings.ini" "$_r/root/.config/gtk-3.0/gtk.css" \
              "$_r/root/.config/xfce4/panel/whiskermenu-1.rc" \
              "$_xc/xfce4-desktop.xml" "$_xc/xfce4-panel.xml" "$_xc/xfwm4.xml" "$_xc/xsettings.xml"
        touch "$_xfce_v5_flag"
    fi

    write_managed "$_r/root/Desktop/Browser.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Web Browser
Comment=Browse the web
Exec=/usr/local/bin/linxr-browser
Icon=web-browser
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/Terminal.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Terminal
Comment=Open Linxr Terminal
Exec=xfce4-terminal
Icon=utilities-terminal
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/Files.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=File Manager
Comment=Browse files and storage
Exec=thunar /root
Icon=system-file-manager
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/SharedFolder.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Phone Storage (LinxrShare)
Comment=Access Android shared storage
Exec=thunar /mnt/sdcard
Icon=folder-remote
Path=/mnt/sdcard
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/Editor.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Text Editor
Comment=Edit text and code files
Exec=mousepad
Icon=org.xfce.mousepad
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/Images.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Image Viewer
Comment=View photos and screenshots
Exec=ristretto
Icon=org.xfce.ristretto
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/AppFinder.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=All Applications
Comment=Browse installed desktop apps
Exec=xfce4-appfinder
Icon=org.xfce.appfinder
Path=/root
Terminal=false
StartupNotify=true
EOF

    write_managed "$_r/root/Desktop/Calculator.desktop" <<EOF
# $MANAGED_MARK
[Desktop Entry]
Version=1.0
Type=Application
Name=Calculator
Comment=Graphical calculator
Exec=galculator
Icon=galculator
Path=/root
Terminal=false
StartupNotify=true
EOF
    chmod +x "$_r/root/Desktop"/*.desktop 2>/dev/null

    _gtk_theme="Adwaita-dark"
    if [ -d "$_r/usr/share/themes/adw-gtk3-dark" ]; then
        _gtk_theme="adw-gtk3-dark"
    elif [ -d "$_r/usr/share/themes/Arc-Dark" ]; then
        _gtk_theme="Arc-Dark"
    fi

    write_managed "$_r/root/.config/gtk-3.0/settings.ini" <<EOF
# $MANAGED_MARK
[Settings]
gtk-theme-name = $_gtk_theme
gtk-icon-theme-name = Adwaita
gtk-font-name = DejaVu Sans 10
gtk-application-prefer-dark-theme = true
gtk-enable-animations = false
gtk-cursor-blink = false
EOF

    write_managed "$_r/root/.config/gtk-3.0/gtk.css" <<EOF
/* $MANAGED_MARK */
.xfce4-panel {
    background-color: #161b28;
    color: #e2e8f0;
    border-color: #283044;
}
.xfce4-panel button {
    color: #e2e8f0;
}
.xfce4-panel button:hover {
    background-color: #26314a;
}
#whiskermenu-window {
    background-color: #181e2c;
    color: #f1f5f9;
}
EOF

    _wp_style=0
    _wp_prop=""
    if [ -s "$_r/etc/linxr/wallpaper.png" ]; then
        _wp_style=5
        _wp_prop='          <property name="last-image" type="string" value="/etc/linxr/wallpaper.png"/>'
    fi

    write_managed "$_xc/xfce4-desktop.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- $MANAGED_MARK -->
<channel name="xfce4-desktop" version="1.0">
  <property name="desktop-icons" type="empty">
    <property name="style" type="int" value="2"/>
    <property name="file-icons" type="empty">
      <property name="show-home" type="bool" value="true"/>
      <property name="show-filesystem" type="bool" value="true"/>
      <property name="show-trash" type="bool" value="false"/>
      <property name="show-removable" type="bool" value="true"/>
    </property>
  </property>
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
      <property name="monitor0" type="empty">
        <property name="workspace0" type="empty">
          <property name="color-style" type="int" value="2"/>
          <property name="rgba1" type="array">
            <value type="double" value="0.06"/>
            <value type="double" value="0.09"/>
            <value type="double" value="0.16"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="rgba2" type="array">
            <value type="double" value="0.11"/>
            <value type="double" value="0.10"/>
            <value type="double" value="0.28"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="image-style" type="int" value="$_wp_style"/>
$_wp_prop
        </property>
      </property>
      <property name="monitorscreen" type="empty">
        <property name="workspace0" type="empty">
          <property name="color-style" type="int" value="2"/>
          <property name="rgba1" type="array">
            <value type="double" value="0.06"/>
            <value type="double" value="0.09"/>
            <value type="double" value="0.16"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="rgba2" type="array">
            <value type="double" value="0.11"/>
            <value type="double" value="0.10"/>
            <value type="double" value="0.28"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="image-style" type="int" value="$_wp_style"/>
$_wp_prop
        </property>
      </property>
      <property name="monitordefault" type="empty">
        <property name="workspace0" type="empty">
          <property name="color-style" type="int" value="2"/>
          <property name="rgba1" type="array">
            <value type="double" value="0.06"/>
            <value type="double" value="0.09"/>
            <value type="double" value="0.16"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="rgba2" type="array">
            <value type="double" value="0.11"/>
            <value type="double" value="0.10"/>
            <value type="double" value="0.28"/>
            <value type="double" value="1.0"/>
          </property>
          <property name="image-style" type="int" value="$_wp_style"/>
$_wp_prop
        </property>
      </property>
    </property>
  </property>
</channel>
EOF

    mkdir -p "$_r/root/.config/xfce4/panel/launcher-10" \
             "$_r/root/.config/xfce4/panel/launcher-11" \
             "$_r/root/.config/xfce4/panel/launcher-12" \
             "$_r/root/.config/xfce4/panel/launcher-13" \
             "$_r/root/.config/xfce4/panel/launcher-14" \
             "$_r/root/.config/xfce4/panel/launcher-15" \
             "$_r/root/.config/xfce4/panel/launcher-16"
    [ -f "$_r/usr/share/applications/xfce4-appfinder.desktop" ] && cp "$_r/usr/share/applications/xfce4-appfinder.desktop" "$_r/root/.config/xfce4/panel/launcher-10/appfinder.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/xfce4-terminal.desktop" ] && cp "$_r/usr/share/applications/xfce4-terminal.desktop" "$_r/root/.config/xfce4/panel/launcher-11/terminal.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/linxr-browser.desktop" ] && cp "$_r/usr/share/applications/linxr-browser.desktop" "$_r/root/.config/xfce4/panel/launcher-12/browser.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/thunar.desktop" ] && cp "$_r/usr/share/applications/thunar.desktop" "$_r/root/.config/xfce4/panel/launcher-13/thunar.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/org.xfce.mousepad.desktop" ] && cp "$_r/usr/share/applications/org.xfce.mousepad.desktop" "$_r/root/.config/xfce4/panel/launcher-14/mousepad.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/org.xfce.ristretto.desktop" ] && cp "$_r/usr/share/applications/org.xfce.ristretto.desktop" "$_r/root/.config/xfce4/panel/launcher-15/ristretto.desktop" 2>/dev/null || true
    [ -f "$_r/usr/share/applications/galculator.desktop" ] && cp "$_r/usr/share/applications/galculator.desktop" "$_r/root/.config/xfce4/panel/launcher-16/galculator.desktop" 2>/dev/null || true

    _menu_plugin="applicationsmenu"
    if [ -f "$_r/usr/lib/xfce4/panel/plugins/libwhiskermenu.so" ] || \
       [ -f "$_r/usr/lib/aarch64-linux-gnu/xfce4/panel/plugins/libwhiskermenu.so" ]; then
        _menu_plugin="whiskermenu"
        write_managed "$_r/root/.config/xfce4/panel/whiskermenu-1.rc" <<EOF
# $MANAGED_MARK
favorites=linxr-browser.desktop,xfce4-terminal.desktop,thunar.desktop,org.xfce.mousepad.desktop,org.xfce.ristretto.desktop,xarchiver.desktop,xfce4-taskmanager.desktop,galculator.desktop
recent=
button-title=Apps
button-icon=org.xfce.panel
show-button-title=true
show-button-icon=true
launcher-show-name=true
launcher-show-description=true
launcher-show-tooltip=true
menu-width=430
menu-height=480
view-mode=1
sort-categories=true
EOF
    fi

    write_managed "$_xc/xfce4-panel.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- $MANAGED_MARK -->
<channel name="xfce4-panel" version="1.0">
  <property name="configver" type="int" value="2"/>
  <property name="panels" type="array">
    <value type="int" value="1"/>
    <value type="int" value="2"/>
    <property name="panel-1" type="empty">
      <property name="position" type="string" value="p=6;x=0;y=0"/>
      <property name="length" type="uint" value="100"/>
      <property name="position-locked" type="bool" value="true"/>
      <property name="size" type="uint" value="36"/>
      <property name="plugin-ids" type="array">
        <value type="int" value="1"/>
        <value type="int" value="2"/>
        <value type="int" value="3"/>
        <value type="int" value="5"/>
      </property>
      <property name="mode" type="uint" value="0"/>
    </property>
    <property name="panel-2" type="empty">
      <property name="position" type="string" value="p=10;x=0;y=0"/>
      <property name="length" type="uint" value="1"/>
      <property name="position-locked" type="bool" value="true"/>
      <property name="autohide-behavior" type="uint" value="0"/>
      <property name="size" type="uint" value="46"/>
      <property name="plugin-ids" type="array">
        <value type="int" value="10"/>
        <value type="int" value="11"/>
        <value type="int" value="12"/>
        <value type="int" value="13"/>
        <value type="int" value="14"/>
        <value type="int" value="15"/>
        <value type="int" value="16"/>
      </property>
      <property name="mode" type="uint" value="0"/>
    </property>
  </property>
  <property name="plugins" type="empty">
    <property name="plugin-1" type="string" value="$_menu_plugin"/>
    <property name="plugin-2" type="string" value="tasklist">
      <property name="flat-buttons" type="bool" value="true"/>
      <property name="grouping" type="uint" value="1"/>
    </property>
    <property name="plugin-3" type="string" value="separator">
      <property name="expand" type="bool" value="true"/>
      <property name="style" type="uint" value="0"/>
    </property>
    <property name="plugin-5" type="string" value="clock"/>
    <property name="plugin-10" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="appfinder.desktop"/>
      </property>
    </property>
    <property name="plugin-11" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="terminal.desktop"/>
      </property>
    </property>
    <property name="plugin-12" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="browser.desktop"/>
      </property>
    </property>
    <property name="plugin-13" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="thunar.desktop"/>
      </property>
    </property>
    <property name="plugin-14" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="mousepad.desktop"/>
      </property>
    </property>
    <property name="plugin-15" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="ristretto.desktop"/>
      </property>
    </property>
    <property name="plugin-16" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="galculator.desktop"/>
      </property>
    </property>
  </property>
</channel>
EOF

    # Compositing stays off: it costs a lot of CPU under QEMU TCG.
    write_managed "$_xc/xfwm4.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- $MANAGED_MARK -->
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="theme" type="string" value="Default-hdpi"/>
    <property name="title_font" type="string" value="DejaVu Sans Bold 10"/>
    <property name="use_compositing" type="bool" value="false"/>
    <property name="box_move" type="bool" value="true"/>
    <property name="box_resize" type="bool" value="true"/>
  </property>
</channel>
EOF

    write_managed "$_xc/xsettings.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!-- $MANAGED_MARK -->
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="$_gtk_theme"/>
    <property name="IconThemeName" type="string" value="Adwaita"/>
    <property name="DoubleClickTime" type="int" value="400"/>
    <property name="DoubleClickDistance" type="int" value="5"/>
    <property name="EnableEventSounds" type="bool" value="false"/>
  </property>
  <property name="Xft" type="empty">
    <property name="DPI" type="int" value="96"/>
  </property>
  <property name="Gtk" type="empty">
    <property name="FontName" type="string" value="DejaVu Sans 10"/>
    <property name="MonospaceFontName" type="string" value="DejaVu Sans Mono 10"/>
    <property name="CursorThemeName" type="string" value="Adwaita"/>
    <property name="CursorThemeSize" type="int" value="24"/>
  </property>
</channel>
EOF
}

patch_websockify() {
    # 1. websockify imports numpy for frame unmasking. Importing numpy runs a
    #    SIMD capability scan that takes 60-90 s under QEMU TCG; the pure Python
    #    fallback is fine for the small client-to-server frames.
    for wspath in /usr/lib/python*/site-packages/websockify/websocket.py; do
        if [ -f "$wspath" ] && grep -q "^[[:space:]]*import numpy" "$wspath" 2>/dev/null; then
            sed -i 's/^[[:space:]]*import numpy.*/    raise ImportError("tcg")  # patched: avoid TCG SIMD scan/' "$wspath" 2>/dev/null || true
        fi
    done

    # 2. Python 3.14: LibProxyServer has no 'unix_listen' attribute.
    for wspath in /usr/lib/python*/site-packages/websockify/websocketproxy.py; do
        if [ -f "$wspath" ] && ! grep -q "getattr(self.server, 'unix_listen'" "$wspath" 2>/dev/null; then
            sed -i "s/if not self.server.unix_listen:/if not getattr(self.server, 'unix_listen', False):/g" "$wspath" 2>/dev/null || true
            sed -i "s/if not self.server.wrap_cmd and not self.server.unix_target:/if not getattr(self.server, 'wrap_cmd', False) and not getattr(self.server, 'unix_target', False):/g" "$wspath" 2>/dev/null || true
        fi
    done
}

# Install fast native PNG/SVG gdk-pixbuf loaders (built from scripts/linxr_pixbuf_loader.c)
# so GTK3/XFCE4 apps decode icons in-process via libcairo/librsvg (~0.1s) instead of
# spawning glycin+bwrap Rust sandboxes over D-Bus (~20-60s per icon under QEMU TCG).
write_native_pixbuf_loaders() {
    have gdk-pixbuf-query-loaders || return 0
    _ldir=""
    for _d in /usr/lib/gdk-pixbuf-2.0/*/loaders; do
        [ -d "$_d" ] && { _ldir="$_d"; break; }
    done
    [ -n "$_ldir" ] || return 0
    _vmark=/etc/linxr/.pixbuf_loaders_v1
    if [ -f "$_vmark" ] && [ -f "$_ldir/libpixbufloader-linxr-png.so" ] && [ -f "$_ldir/libpixbufloader-linxr-svg.so" ]; then
        return 0
    fi
    mkdir -p /etc/linxr
    base64 -d <<'PNGEOF' | gzip -d >"$_ldir/libpixbufloader-linxr-png.so.tmp" && mv "$_ldir/libpixbufloader-linxr-png.so.tmp" "$_ldir/libpixbufloader-linxr-png.so"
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
b16/4wvM9jnkzeu/hINLwhgcAAA=
PNGEOF
    base64 -d <<'SVGEOF' | gzip -d >"$_ldir/libpixbufloader-linxr-svg.so.tmp" && mv "$_ldir/libpixbufloader-linxr-svg.so.tmp" "$_ldir/libpixbufloader-linxr-svg.so"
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
imDaePAeAAA=
SVGEOF
    chmod 755 "$_ldir/libpixbufloader-linxr-png.so" "$_ldir/libpixbufloader-linxr-svg.so" 2>/dev/null || true
    gdk-pixbuf-query-loaders --update-cache >/dev/null 2>&1 && touch "$_vmark"
}

# Install fast in-process LD_PRELOAD interceptor (built from scripts/linxr_pixbuf_preload.c).
# Alpine 3.24+ gdk-pixbuf 2.44+ routes gdk_pixbuf_new_from_{file,stream,resource}*
# directly to built-in libglycin, bypassing loaders.cache completely.
write_pixbuf_preload() {
    _pmark=/etc/linxr/.pixbuf_preload_v1
    if [ -f "$_pmark" ] && [ -s "$PRELOAD_SO" ]; then
        return 0
    fi
    mkdir -p /etc/linxr /usr/local/lib
    base64 -d <<'PRELOADEOF' | gzip -d >"$PRELOAD_SO.tmp" && chmod 755 "$PRELOAD_SO.tmp" && mv "$PRELOAD_SO.tmp" "$PRELOAD_SO" && touch "$_pmark"
H4sIAAAAAAAEAO1bfXRTx5Wf955syzaEL3/hhEhOgNoCjDGQmLQpQiYtFDYE4nz19ETIlvwRbMmS
ZQKlCSYkJy5utqhJmwSyxdBu11Y/FhInZbtNMWnTA03Tg5s2Tfd0t5gke0zZbOJiwII42t99MyM9
PSSn7dn9b9858tz5zdede+/cmXnveudt6z+jKgqTj8Z+yJI5xpwinV5txGqYFX9nsRksG3mLoZ45
HVRSU6vAFdEu03N9fmrKBFf0Nws/u8Dt+UpK2l7CUlJjO+J1740c3XujmpJaBX/tU9K3e2YuR5+Z
q6Wk7aJ2r5LaTv2Y8RJCNsll07thr+Wv4FN2sxHtstn/3lOK3/Q0uC0DPj8DvjADXp0BX5EBX5kB
/2wG/PYM+F0Z8DIlPU7ynQntSPt6RuBfEHhJKccPC/whgZ8Q+FGBHxB417UcHxP4jwR+7xyOXycU
+h8CD1+fWv+KwJttqfUpIZMgKyHdrXdiCXaxPGZRXWRcetnSnvxTZ+/Y8c32B979QXjVLb+4843G
Py3e7308dPL9WSin31TD3GfgR8ssT+Rz9LEZm4ZfrsCMMiMbzhK0lkaW8lEnKbMY5iLt+Rr60+Td
4m5v2Vbf2ej2+x50N4YCbe7GllYfawz5fMzbGmj3+ZF0bG9jjTrd5mltDTRQscfL8IfnGloDHWjj
C4UCIdbma+vwhTN27faE3R0tX/RNXqHB05q+RkcYo7ZNUjR585CvI9AZapi8MNkF5tLQvp0tbm2p
v2VxZ0eICIZfa4t/W2gRb7+oPeRrDXi8lR0BKe+9c7k2FAtL8fuHhX9TTfhRA27U46ABN+r+hAE3
+vtTBjzLgL9lwI3+7LQBzzHgIwbcasA/MOC5BnzcgOcZcDYviecbYIPwm3xh94Mt3nAza3K3+Ns7
w1KNuoU1JXTS4W4NBLZ0tru9nrCHhTq2NrmbPX4vzCXk83t9Ibc30NDZ5vOnN7yk2t1QaSC0PXWs
RL2rOueWDY03tQQWVVdWQcmVVazB0xIKuFvaPE0+d0dnqNEDm6GJoLsW799q2R+7OMz2TVwlqk3O
XANahlN61bvAWG3t6CnTfJp9LU3N6SU6yTq8ehkZauk+wh3s9IS2iGG9PvQV2G42ilDgQSFOzJNU
ghliftWTzI8P3+5vSs+daClkEarPOG1hj6n8SFm4A/UP+BrC7k5/yNdorgTS19qRYkEEe1tgmR0t
AX+HrjT8kupqgo35PCEumMwOOROvusXyQglLgWIYvcAoNlmnsbWzo9mEdYQ94c4OMFS/PYz1lujd
OJvUlQJBoxJXaWtL2BfytCaac/nQdLnAkjNmLK4pQxM7lP6JWha5eI/aP7ZB6z+vKdExjUVxFnoK
zm7Z8I0scloriMZzWGynwp7qUtjAcI4zprKumRp+c1nXpguofxRlF5Ge1gqj/5bFnjqtFUVvUtiL
ONOdsj7mivUxNkD9DGuzokxZ+Sb8a8FpzRYd21Dbf/EeV//EjlX94CcyqLnfnNjxo/4PA+BLY5HL
TWr/bPSx4qeFkXG3hroW8JnVXx7/Y3c3Y8twVAie/t2BUpxxCmx27bddb1+6oww8vQwezoOfrnh8
L2stjxB2FNgliZUv1LEXgI1LzGnTsR9k8bnoWIlDx/qBXZBYzTwd+zYwkhWOQ6fuzGIDu1BWZp8P
ec2KHkSZ85ga07G+T+jYc8BIHjr2m7kRdlyNEf4NI951XYS9yvG9RrzgExF2kuN7jPjmGyLsdY4/
asSd6H+I4w8LnP1WjeGIduotJnhtJb5KoltRvnm/GrtZE3jvAuDF0XZjf4fLI+z31F9x9AEjPuaI
sO9z3GvEP1gQYf/I8fvl+P1qbKsqxvjNdRGykXuMbZqvj7B/pzZF0Y1GfO6cCPs6x9fJvg6qsSKk
d1lFf3c4ImR7tcZ26ysibJjaFUZvBT74n0Ifz83X69YY6w5Cjmd53eoUfdgi7D2OLzTivZj3KMfn
p/SDMS9w3J4ip7IIi3G81IiH50XYBMcLjPgX5keYoun4NUb8Oeg1i+NWKYtcLXZRK40uk/qrWaCv
WWZsx6C/qdSuIHrZYsAfhWxncHzMiI9DF4Uc/2+Bs9kal98I+mJdXxsBXproxx5xPq7GCD8D/FqJ
f2iLbO7h+B+AXyfxT90Y6foqx98EXiJxK+T0JMdPAS9OyG9O5PQ3Of4L4IUS77sx0vs8x38GvAB4
10tq7Dz81JrHXbE1FjbQ3OOKgdeB7q+6Yt1Yp9YnXbHybDYw8k1X7ATSvuddseYclL/killhTyd/
4sK8bQ7caGauRT+5Cjtc8a4rdhbrBnI4bH3WFYPfGS2HDzidc6DUWtj9+fL4ge6xDbfBP63uH3fX
9l9ucsGHrYJf+3kf+TRPPP4ByY3W4z7wSbIivpqvxF/UyyA/KnsSZSQv4vXEZVEGGVLZV1BGMtP5
l2WQI5U9hjKSG82pOybKIEt9/aOMZEfzHBkXZSRPlD2IMpIfzX2NLOvjfbbTeJDlj+Px4okdP8a8
uE+We0UXZHcR+4XeZu/8SDONA/mST2TskU2U130w7LIGsroEf18IvMTZG8K5tYDKDqnFr21Wi3vI
n74NW3OTzllxjxN+Iq4WnlPi8bq4WnLuFcbqLlze+QbxNQzbv4/m+1H8Rcp/msZF23uRTtP3lYLo
XaCnCvpui+67HURvAP009NjJ2PLfqSxm0evMii7SebVFiZZ70rib9PczXX9xTR26eE92/wXUmdhh
gRwU7EdZkENOf+88NrByOhttmMfqcplzxXlNc4xpqmOlnY3+NIvVrZynBnchtVqcK2yrlODxfNBW
0CuUoIfoKaDnKEGF6Omgl7PgwTzQBaArWHAV0SWgW1hwOBf0dRzfRTTZo1Ibay7D/prD+hld16er
kWHo6ZJmccTzWYz22812bru0r1kvuHSsaxFbRvPR+zheHLEqTt3HerCXrnwI/WcLnhepwbJsPpZe
f2ptzHo9G8DaPHx2Zm2sfw4bwPo9nFtcG1sL+tCNbOgixj622zZO49C+aS8Sa2d2baxbPwsUQo82
/SxwejcDvzaHqnVtel9jT42gz+HdTPfRVD7yidUVedldm2xZLLjmSHfpSqRrj3y59EA2C64rYHU7
keYjfamQLXM8NLA//6EX9ruV/HMngZU/pNzZrFh7DkLPK5kymmft2jRl8NFfj2BsR9WefQtgdwvZ
4J+nNjfX+Mte33dsFwu+rkzZ8+1nnZd7YXPwsRG3YtXtcETLi3bD5m1K3rlXFFaXj34q0H4B2k9B
+0Vlv9x3AO2/p+TveTRDewezvuaewUbfnkW2Yu1ZoDhX7BxlQQ/yC7JAv64Eh9FuYa5zxYHfK8Fd
RE8F/Q9KkI3F66gtm4k5TzBdJ3q9YdhUlqj3ImyK6Bmgj8CmQLuV6aO5XZi3wnrWLvnyvq+ApwVT
2dB0ksnLWtCjCT2/pwY9VmGbE2qwGXOzKgf20Xy/NR6vG4If2JLFRql9F3h4YtRdc4x4x9yewDyO
gXea5xOYxzHwfvAj0ODvGHhfBbod7UnuuvwuxesOI+9ezkbJpnbD9nc+BltHWo42thmYE+y+HHOy
3Yo5EY052aZiDKILQW/EGFgD5bNB+zAG0XP4GhvGPMrLQBdChkTPAw3dlBFdARq8Hs8BvQg0ePUQ
vQQ0eB0cidfdDNlIXn/6Qbzua+C1b7d7fE22sOPvw5fC1/XC1hegLtliD3SVB3urqBjYT/5Nt0vI
yQHMWvHC/oLck/vI3+Qiv1bJ7Vmae2IftcuDT8xHn90/P1BKbWjvaQFty3IGC5bsgb07g80TrthN
oIe1AscZrchB68KpcF7OG9a0XWXLCCM/Zo1xjOdxXniW5y/ofq4Qfu6z8HOfgZ+7DX5uNc7fqn7+
TrTPquV+Qq2//jh+dHa2Yo2fgW/5FubN13BxNL6T9Z/OUdrkWGO6ry2OWnNr044/kMOWUf8bVX6m
dkEm7iVstPZKvG4l0j1KF8mjx7Frz741i9jQA7NZJBt1dN+TxYYq8PscbHAkFh9YCfuphc2tO+iu
oXU0DDtbdwQ0bGkX0cdBw5bKiB4CDVs6PgF6GDRsyUM07HgnbEkhmtYjbOngh6BpPcKWVhENm9wJ
WxoGj+tgkzthS7uInsHXbBnRsMmdsKXjl0HDJnfCljygn/+I2w7xP8KS9kN+kOxH6sSst6dhc2Oa
1XFey3VsBU2+2aLqZ7HDF/S7VlGi7tdH4wMHVBZsZcIfjsbrEnI/mbSDi7pugL3OsT+ibi58a/mR
b5TaLCxYcaRL96s9Cu9nHdIHtVS/WqEm/SrZ9Cxh/9812D/Z9lSxBhYoqWsgx7QGNOTlPOV6kGtB
rgNFrIMbKGVFWzwYy83YlsGzfJ7WIZylzsb1faUWfkvfV0biXNbHCyIXgZPMPgtdxGuT995xt4o1
oGFfVxy0N45tsOAOrEVp/77/w/jTzsQduEi/A/9kIv60vAOf0QodOLM45upnGxa9hLJxXS/F0dkq
nUlKotv4Hfiw9cvwF/q+V0TnF6zhArQ134VXg5darEdxH66V9+F/7Y9hH6ezF/FLY3GeVfCsODjP
FvCsOZaA583g+WAD0+9wx6axWETwfHAa8VyEcQsd72B84vUXKIvpPJdE/0shnmdHn5U8P4HzsEI8
F4PnIoec7ztp+I7lO2NJ3l/t43z/uP+S4JvOjBd0+dI7BhW8KtFs8DqYxZYdauB7PXxblGRCPFfS
+wf415emXf2uAbxEnwPfg5DnefHO4WWd91nRa8ETnUtGvuaK9alirX0dZ1vQjzC+Hqi9aw23f6pH
455BW+pbrhPZr/RZ1Dc/KxZGD+lj8XcXl/R5uxLnRHp3Qe8n6CxJ876C+dM7DPnuAnfCgdnov/yP
ON/jTnJJnJUvcJuL0nl6n8LPzYM4N38Sc76MvkpQ51qcm91aybkyrCe3du25eqzDe6/IM3FJ9Cm0
G1S4TKh/VSt9zaOW9pD+3sac3xHnqV42/sNSVtrTOxF/cZ/hDNyqGM/A/C5zBfOT9xl5l4nvTq4f
ObdLsMNx3S4t0LMGu1QdXA5ZmJcl2nMl/rQ9my07o6+lkoSuaU29EIfNQi4xfU0Vw8aKYGOFen/D
sMeyFF2XRF1C19eDb9w/D685ADvVkrruS+i6RG8vdU31sF85DGsg+i76Gb9K7yVp9F4SnZvQe+o9
T1+ru/laneyd2ucgA9yP9P3ZehB8Qv+4xx7u/44rthZ0EeiTUdwzMZcz4r0bnYtJRvp+j3n1fYfm
wCJxjcWkvQ5rqWvkt1hXJ9CPfB9Hde5WuO+hM98I5HzCsA81k1/CeFIG1iN/3fs6oz3EZrEYtwdp
C9JHZSV8lBVycGanykG/P/wTlwOtj4rvcjkcEn6M5EB+QcrBirrkl0k2Un/cJyf925OQQzn6kf6N
6tyny2F2lPasvmkJOeyVcuhtSMhhr/XFv9T/3dYfm0V+gNuE0R4mdvyk3/ptp35vHtugkO9zOJRZ
PXQnaMEethlnnSnoJ485YyPCTk5rVt0frcL++M/wg915Tv4+Au2681hsbAPdS1/pk3sD8Sr3B+uw
Kyb3NNoXxpK2vZf0aT2bOAvsPS/uxNb3kpi8J1tHk9hFib3LMepTnFOj+TiLHwP9Gs7eA7lclsQr
3eetL8MHKXSvn6WvZ/0saeV19LPk8eQYct+0vkr6KtZ5Pvmw88m8LzmfpHP4ObSfksMi79m6NmVB
XnSv+oqS12PDeQR7SN01G3P3v49xPtCmROnsrfzZVsNUtmJmNlsxNY+teB93xl/NYJHpM1nEjrPg
EM5wv8ZZbxBnvOM42638SAtuBh5kbLntz7ajYzhv3fCwcucMtK1lyjqPXcmvZWydi81ch7t0/ib7
zPyyT7GZZdahUoZ006fp0/VQ6coPtWBZ1ROlNP6mvKFSG/IMeeLFjTE2VT9RSjz9QT/Pzc64d+rf
+XYc658O2cy42xWbfmhmxK7a3qR33PKnl30eZa/wMj1/P/JnDPl65NVZyXwj8jcY8g8g7zLk/cjX
G/Ih5B8x5LcSL4b8F2l8Q/5hGt+Qf4TGL9Dzc8R3x3Lx0fUakb9J5BPfPsXHUfnNU4a75JryxTIv
6stvtjKORH6rlfEsBSx1nMQ3WNFQfhuV/ctvt33i4678prpR9H/ho7j+rfmEGEh+A7ZOFvwzyTN4
g/J/krJVfm8o0OK1ly+prq5ZXr1k2UJ7vafD57UH/PbQcmBLbq6vsDe0evxN9q2+EH0isy+pqayq
rLaXN4fD7R23LF7s4X1UNgUCTa3i02JlQ6BtcTgQaG1o9rT4F7e2bm1b1B4K0Hcmu7emqmqpZ9ny
m7xLlnmWen31NVXLlzV4PZ7l1SsaG+sbq6q9K+qrb6quYOtb/Ft8oVvs69evFqN+jJx4fNVo3Ixz
vSXjWeRDdqcCPyrwp4RiKwS+foYh0ATPLRKfyYFfCoNZq1e5hlnF93Rpn3cJvF3gUv33C3ybqX5A
4F0m/HGBd5vwQwLfa8L/ReDPmPAhgfea8HMC7zPhFoXjVSa8UOCHTfgCgd9rwj8p8DUm/HaB32HC
7xf4URMeFni5Cd8ncKcJHxD4CRP+hsAHTfhZgZ8y4bkqx98y4Q6Bnzbh6wQ+YsLrBf6BCf+iwMdN
+NMCZ/NT8Z8J3GrC3xD4dBP+tsBLTHhc4HYTfp0m5GzCbxF4lQm/XeDTzfMVeIkJf1DgdhP+mMBr
TPhzAt9swr8n8GYT/qrG1+mjdr5ONwt8SODvCPwtsa7/JPCwCCx7R9Sf0LtNrmv5qPpCzmGN1hSY
5ej4NGZ+lpJfUfOScZDimWJJH2c3z5I+Ls+RAV+SAb85A35rBnx1BvxzGfBNGfD7MuCbM+BNlvRx
hd2W9HGFUUv6uMJXLenjCs9a0scVZmeljytcmJWeT1bp3e6nYLvKJn9nZbOno5mJv4SHQ6wy5Gv1
UEZQ7a1hUAE9GKMy7NuGnA6hhqetpQH9BMJ61VDA3e7xelv8TTrGa9V3dDDaSfWwqUqMG/bUI23G
SJziKdOj3WRYiox2a2Bzt1VWMZ+/ozPkc6NxB8UDet3oqwWAHrQSDm13e30NAa+Pwq6Y3xDPQtFe
LWGfl7W7TVE6KYAhqOYqPBkhdFURj+C5ChYxPCl4SiBUSokxVAkFqYE/BFwd/EKoMZyH8qZomiSU
7OjqwDdCPz5SjWqlD5Brd08aMCSLU8OBMjeS8vyYQLHMFRKKShtyZIZlBFP6/kQA12SFV0WCycqm
tsmBMgc5pZaZwrlSC82hiKmlPJbQnybaz4zpQXP+lEA7f/oYQL8pvtE/SSSrblnuRj8T9q3X5HLw
hJrql1anLGAx7lxv5RL6U01/lv5/wPBfFjDsXn3f7av+bm1tOh//Nzy0bdAdMbG7q6npCbGvyDjv
dPfXi/F4QDaT90aZOg3jMEN7+VAMe5ZhWHnPlGmvqb3FlM5m/E4s28t7rUzlvVY+piwrE30l5p+d
msp5mvmX+ALR3iXx7NRU3tspmZqm/XJRJu+H9pzU9CNTYL7p31DYrSz5Py96u8T/1/D8c8Us5TFf
42tN7ZP3bJ4/ZapvPlusEW0lm8n/f0llNPEewdTPRlEl0V7Et++dm1pfPub83QJLvhdRRcrzzfmp
9c3695nGT/6/EM+3m+qbx/ebxk/co+fxfJVpQHP7DjF+lXkc0f55E27W/5dY+v/PGBTttwnF0v+B
LGVX29+jLP3/ftQs5Ok3Mowvn7/P0P5Xov2nslJxc/v/ATF4lCXQNgAA
PRELOADEOF
    rm -f "$PRELOAD_SO.tmp" 2>/dev/null || true
}

# Lightweight pure-stdlib single-process non-blocking HTTP (with gzip cache) +
# RFC-6455 WebSocket-to-TCP proxy for noVNC.
# Avoids ssl / http.server / urllib (~107s import under TCG) and avoids
# spawning per-connection threads under 1-vCPU QEMU TCG.
write_novnc_proxy() {
    cat <<'PROXYEOF' >/usr/local/bin/linxr-novnc-proxy
#!/usr/bin/env python3
import base64
import gzip
import hashlib
import os
import selectors
import socket
import struct
import sys
import time

GUID = b"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
MIME = {
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".mjs": "application/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".ico": "image/x-icon",
    ".json": "application/json",
    ".woff": "font/woff",
    ".woff2": "font/woff2",
    ".ttf": "font/ttf",
    ".wasm": "application/wasm",
    ".wav": "audio/wav",
    ".mp3": "audio/mpeg",
}
COMPRESS_EXTS = {".html", ".htm", ".js", ".mjs", ".css", ".svg", ".json"}
_STATIC_CACHE = {}


def _read_static(full):
    cached = _STATIC_CACHE.get(full)
    if cached is not None:
        return cached
    ext = os.path.splitext(full)[1].lower()
    ctype = MIME.get(ext, "application/octet-stream")
    with open(full, "rb") as f:
        body = f.read()
    gz = None
    if ext in COMPRESS_EXTS and len(body) > 512:
        compressed = gzip.compress(body, compresslevel=5)
        if len(compressed) < len(body):
            gz = compressed
    entry = (ctype, body, gz)
    if len(_STATIC_CACHE) < 256 and len(body) <= 524288:
        _STATIC_CACHE[full] = entry
    return entry


def _ws_encode_frame(opcode, payload=b""):
    n = len(payload)
    if n < 126:
        hdr = struct.pack("!BB", 0x80 | opcode, n)
    elif n < 65536:
        hdr = struct.pack("!BBH", 0x80 | opcode, 126, n)
    else:
        hdr = struct.pack("!BBQ", 0x80 | opcode, 127, n)
    return hdr + payload


def _ws_pop_frame(buf):
    if len(buf) < 2:
        return None
    b1, b2 = buf[0], buf[1]
    opcode = b1 & 0x0F
    masked = (b2 & 0x80) != 0
    plen = b2 & 0x7F
    pos = 2
    if plen == 126:
        if len(buf) < 4:
            return None
        plen = struct.unpack("!H", buf[2:4])[0]
        pos = 4
    elif plen == 127:
        if len(buf) < 10:
            return None
        plen = struct.unpack("!Q", buf[2:10])[0]
        pos = 10
    mask_len = 4 if masked else 0
    if len(buf) < pos + mask_len + plen:
        return None
    mask = bytes(buf[pos:pos + 4]) if masked else b""
    start = pos + mask_len
    payload = bytes(buf[start:start + plen])
    del buf[:start + plen]
    if masked and plen:
        m = mask * (plen // 4 + 1)
        payload = (int.from_bytes(payload, "big") ^ int.from_bytes(m[:plen], "big")).to_bytes(plen, "big")
    return opcode, payload


class _Conn:
    __slots__ = ("sock", "role", "peer", "in_buf", "out_buf", "want_close", "last_active", "closed")

    def __init__(self, sock, role):
        self.sock = sock
        self.role = role
        self.peer = None
        self.in_buf = bytearray()
        self.out_buf = bytearray()
        self.want_close = False
        self.last_active = time.monotonic()
        self.closed = False


def _sync_interest(sel, c):
    if c.closed:
        return
    events = selectors.EVENT_READ | (selectors.EVENT_WRITE if c.out_buf else 0)
    try:
        key = sel.get_key(c.sock)
        if key.events != events:
            sel.modify(c.sock, events, c)
    except (KeyError, ValueError, OSError):
        pass


def _close_conn(sel, c, close_peer=True):
    if c.closed:
        return
    c.closed = True
    peer = c.peer
    c.peer = None
    try:
        sel.unregister(c.sock)
    except (KeyError, ValueError, OSError):
        pass
    try:
        c.sock.close()
    except OSError:
        pass
    if close_peer and peer is not None and not peer.closed:
        peer.peer = None
        if peer.out_buf:
            peer.want_close = True
            _sync_interest(sel, peer)
        else:
            _close_conn(sel, peer, close_peer=False)


def _drain_ws(sel, c):
    while c.role == "ws" and not c.closed:
        frame = _ws_pop_frame(c.in_buf)
        if frame is None:
            break
        op, data = frame
        if op == 8:
            c.out_buf.extend(_ws_encode_frame(8))
            c.want_close = True
            _sync_interest(sel, c)
            if c.peer is not None:
                _close_conn(sel, c.peer, close_peer=False)
                c.peer = None
            return
        if op == 9:
            c.out_buf.extend(_ws_encode_frame(10, data))
            _sync_interest(sel, c)
        elif op in (0, 1, 2) and data and c.peer is not None and not c.peer.closed:
            c.peer.out_buf.extend(data)
            _sync_interest(sel, c.peer)


def _handle_http(sel, c, root_real, target_host, target_port):
    while c.role == "http" and not c.closed:
        sep = c.in_buf.find(b"\r\n\r\n")
        if sep == -1:
            if len(c.in_buf) > 32768:
                c.want_close = True
            return
        head = bytes(c.in_buf[:sep])
        del c.in_buf[:sep + 4]

        lines = head.decode("iso-8859-1", errors="replace").split("\r\n")
        if not lines or " " not in lines[0]:
            c.want_close = True
            return
        parts = lines[0].split()
        if len(parts) < 2:
            c.want_close = True
            return
        method, req_path = parts[0].upper(), parts[1]
        http_ver = parts[2].upper() if len(parts) > 2 else "HTTP/1.1"
        headers = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()

        if headers.get("upgrade", "").lower() == "websocket":
            key = headers.get("sec-websocket-key", "")
            if not key:
                c.out_buf.extend(b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                c.want_close = True
                return
            try:
                vnc = socket.create_connection((target_host, target_port), timeout=3.0)
                vnc.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                vnc.setblocking(False)
            except OSError:
                c.out_buf.extend(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                c.want_close = True
                return
            accept = base64.b64encode(hashlib.sha1(key.encode("ascii") + GUID).digest()).decode("ascii")
            resp = [
                "HTTP/1.1 101 Switching Protocols",
                "Upgrade: websocket",
                "Connection: Upgrade",
                f"Sec-WebSocket-Accept: {accept}",
            ]
            protos = [p.strip() for p in headers.get("sec-websocket-protocol", "").split(",") if p.strip()]
            if "binary" in protos:
                resp.append("Sec-WebSocket-Protocol: binary")
            elif protos:
                resp.append(f"Sec-WebSocket-Protocol: {protos[0]}")
            c.out_buf.extend(("\r\n".join(resp) + "\r\n\r\n").encode("ascii"))
            c.role = "ws"
            vc = _Conn(vnc, "vnc")
            c.peer = vc
            vc.peer = c
            sel.register(vnc, selectors.EVENT_READ, vc)
            if c.in_buf:
                _drain_ws(sel, c)
            return

        if method not in ("GET", "HEAD"):
            c.out_buf.extend(b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            c.want_close = True
            return

        conn_hdr = headers.get("connection", "").lower()
        keep_alive = ("close" not in conn_hdr) and (http_ver != "HTTP/1.0" or "keep-alive" in conn_hdr)
        conn_resp = "keep-alive" if keep_alive else "close"

        clean = req_path.split("?", 1)[0].split("#", 1)[0]
        if clean == "/":
            clean = "/vnc.html"
        rel = clean.lstrip("/")
        full = os.path.realpath(os.path.join(root_real, rel))
        if not (full == root_real or full.startswith(root_real + os.sep)) or not os.path.isfile(full):
            c.out_buf.extend(
                f"HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: {conn_resp}\r\n\r\nNot Found".encode("ascii")
            )
            if not keep_alive:
                c.want_close = True
                return
            continue

        ctype, raw_body, gz_body = _read_static(full)
        use_gz = gz_body is not None and "gzip" in headers.get("accept-encoding", "").lower()
        payload = gz_body if use_gz else raw_body
        cache_ctrl = "no-cache" if clean.endswith((".html", ".htm")) else "public, max-age=86400"
        enc_hdr = "Content-Encoding: gzip\r\nVary: Accept-Encoding\r\n" if use_gz else ""
        hdr = (
            f"HTTP/1.1 200 OK\r\n"
            f"Content-Type: {ctype}\r\n"
            f"Content-Length: {len(payload)}\r\n"
            f"{enc_hdr}"
            f"Cache-Control: {cache_ctrl}\r\n"
            f"Connection: {conn_resp}\r\n\r\n"
        ).encode("ascii")
        c.out_buf.extend(hdr)
        if method != "HEAD":
            c.out_buf.extend(payload)
        if not keep_alive:
            c.want_close = True
            return


def main():
    web_root = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/novnc"
    listen_port = int(sys.argv[2]) if len(sys.argv) > 2 else 6080
    target_host = sys.argv[3] if len(sys.argv) > 3 else "127.0.0.1"
    target_port = int(sys.argv[4]) if len(sys.argv) > 4 else 5900
    root_real = os.path.realpath(web_root)

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("0.0.0.0", listen_port))
    srv.listen(128)
    srv.setblocking(False)

    sel = selectors.DefaultSelector()
    sel.register(srv, selectors.EVENT_READ, None)
    print(f"linxr-novnc-proxy listening on 0.0.0.0:{listen_port} -> {target_host}:{target_port}", flush=True)

    last_sweep = time.monotonic()
    while True:
        events = sel.select(timeout=2.0)
        now = time.monotonic()
        for key, mask in events:
            c = key.data
            if c is None:
                while True:
                    try:
                        conn, _ = srv.accept()
                    except (BlockingIOError, OSError):
                        break
                    conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    conn.setblocking(False)
                    nc = _Conn(conn, "http")
                    sel.register(conn, selectors.EVENT_READ, nc)
                continue

            if c.closed:
                continue

            if mask & selectors.EVENT_READ:
                try:
                    chunk = c.sock.recv(65536)
                except BlockingIOError:
                    chunk = None
                except OSError:
                    _close_conn(sel, c)
                    continue
                if chunk == b"":
                    _close_conn(sel, c)
                    continue
                if chunk:
                    c.last_active = now
                    if c.role == "vnc":
                        if c.peer is not None and not c.peer.closed:
                            c.peer.out_buf.extend(_ws_encode_frame(2, chunk))
                            _sync_interest(sel, c.peer)
                    elif c.role == "ws":
                        c.in_buf.extend(chunk)
                        _drain_ws(sel, c)
                    else:
                        c.in_buf.extend(chunk)
                        _handle_http(sel, c, root_real, target_host, target_port)

            if not c.closed and (mask & selectors.EVENT_WRITE) and c.out_buf:
                try:
                    sent = c.sock.send(c.out_buf)
                    if sent > 0:
                        del c.out_buf[:sent]
                        c.last_active = now
                except BlockingIOError:
                    pass
                except OSError:
                    _close_conn(sel, c)
                    continue

            if not c.closed:
                if c.want_close and not c.out_buf:
                    _close_conn(sel, c)
                else:
                    _sync_interest(sel, c)

        if now - last_sweep >= 5.0:
            last_sweep = now
            for key in list(sel.get_map().values()):
                c = key.data
                if c is not None and not c.closed and c.role == "http" and (now - c.last_active) > 20.0:
                    _close_conn(sel, c)


if __name__ == "__main__":
    main()
PROXYEOF
    chmod +x /usr/local/bin/linxr-novnc-proxy
}

# ── Components (run inside the supervisor) ───────────────────────────────────

stopping() {
    [ "${STOP_REQUESTED:-0}" = 1 ] || [ -e "$STATE_DIR/stop" ]
}

# spawn NAME CMD [ARGS...]: start CMD in the background, log to NAME.log and
# record its pid in NAME.pid.
spawn() {
    _name=$1
    shift
    "$@" </dev/null >>"$LOG_DIR/$_name.log" 2>&1 &
    echo $! >"$STATE_DIR/$_name.pid"
    log "started $_name (pid $!): $*"
}

spawn_gtk() {
    _name=$1
    shift
    (
        export GDK_GL=disable LIBGL_DRIVERS_PATH=/nonexistent
        [ -r "$PRELOAD_SO" ] && export LD_PRELOAD="$PRELOAD_SO${LD_PRELOAD:+:$LD_PRELOAD}"
        exec "$@"
    ) </dev/null >>"$LOG_DIR/$_name.log" 2>&1 &
    echo $! >"$STATE_DIR/$_name.pid"
    log "started $_name (pid $!): $*"
}

fail_component() {
    echo "$1" >"$STATE_DIR/failed_component"
    _tail=$(log_tail "$1" 3 | tr '\n' ' ')
    if [ -n "$_tail" ]; then
        set_error "$2. Last log lines: $_tail"
    else
        set_error "$2"
    fi
    return 1
}

wait_alive() {
    # wait_alive NAME SECONDS: fail if NAME exits during the grace period.
    _i=0
    while [ "$_i" -lt "$(($2 * 2))" ]; do
        stopping && return 1
        comp_alive "$1" || { fail_component "$1" "$1 exited during start-up"; return 1; }
        sleep 0.5
        _i=$((_i + 1))
    done
}

wait_port() {
    # wait_port NAME PORT SECONDS
    _i=0
    while [ "$_i" -lt "$(($3 * 2))" ]; do
        stopping && return 1
        port_listening "$2" && return 0
        comp_alive "$1" || { fail_component "$1" "$1 exited before listening on port $2"; return 1; }
        sleep 0.5
        _i=$((_i + 1))
    done
    fail_component "$1" "$1 is running but not listening on port $2 after $3 s"
}

start_xvfb() {
    echo "starting Xvfb" >"$STATE_DIR/stage"
    rm -f "$X_LOCK" "$X_SOCKET"
    spawn xvfb Xvfb "$DISPLAY_NUM" -screen 0 "${RES}x24" -nolisten tcp -dpi 96 -nocursor -noreset -extension Composite
    _i=0
    while [ "$_i" -lt 240 ]; do
        stopping && return 1
        [ -S "$X_SOCKET" ] && return 0
        comp_alive xvfb || { fail_component xvfb "Xvfb exited during start-up"; return 1; }
        sleep 1
        _i=$((_i + 1))
    done
    fail_component xvfb "Xvfb did not open display $DISPLAY_NUM within 240 s"
}

start_dbus() {
    have dbus-daemon || return 0
    dbus-uuidgen --ensure 2>/dev/null || true
    killall -KILL xfconfd 2>/dev/null || true
    rm -f "$STATE_DIR/dbus.sock"
    spawn dbus dbus-daemon --session --nofork --nopidfile --address="unix:path=$STATE_DIR/dbus.sock"
    DBUS_SESSION_BUS_ADDRESS="unix:path=$STATE_DIR/dbus.sock"
    export DBUS_SESSION_BUS_ADDRESS
    echo "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" >"$STATE_DIR/dbus.env"
    _i=0
    while [ "$_i" -lt 10 ] && [ ! -S "$STATE_DIR/dbus.sock" ]; do
        sleep 0.3
        _i=$((_i + 1))
    done
    # Pre-start xfconfd and wait until org.xfce.Xfconf is answering on D-Bus so
    # xfwm4/panel/xfdesktop never hit GLib's 25s sync proxy timeout under TCG.
    if [ -S "$STATE_DIR/dbus.sock" ]; then
        for _xfc in /usr/lib/xfce4/xfconf/xfconfd \
                    /usr/lib/aarch64-linux-gnu/xfce4/xfconf/xfconfd \
                    /usr/libexec/xfconfd; do
            if [ -x "$_xfc" ]; then
                "$_xfc" </dev/null >>"$LOG_DIR/dbus.log" 2>&1 &
                _xi=0
                while [ "$_xi" -lt 20 ]; do
                    if have xfconf-query && xfconf-query -c xfce4-panel -l >/dev/null 2>&1; then
                        break
                    fi
                    sleep 1
                    _xi=$((_xi + 1))
                done
                break
            fi
        done
    fi
}

bind_once() {
    _src=$1
    _dst=$2
    [ -e "$_src" ] || return 0
    mkdir -p "$_dst"
    grep -q " $_dst " /proc/mounts 2>/dev/null || mount --bind "$_src" "$_dst"
}

mount_debian() {
    [ -d "$DEBIAN_ROOT" ] || return 1
    mkdir -p "$DEBIAN_ROOT/proc" "$DEBIAN_ROOT/sys" "$DEBIAN_ROOT/dev" "$DEBIAN_ROOT/dev/pts" \
             "$DEBIAN_ROOT/dev/shm" "$DEBIAN_ROOT/tmp/.X11-unix" "$DEBIAN_ROOT/mnt/sdcard" \
             "$DEBIAN_ROOT/run/host" "$DEBIAN_ROOT/etc/profile.d"
    grep -q " $DEBIAN_ROOT/proc " /proc/mounts 2>/dev/null || mount -t proc proc "$DEBIAN_ROOT/proc"
    bind_once /sys "$DEBIAN_ROOT/sys"
    bind_once /dev "$DEBIAN_ROOT/dev"
    bind_once /dev/pts "$DEBIAN_ROOT/dev/pts"
    bind_once /tmp/.X11-unix "$DEBIAN_ROOT/tmp/.X11-unix"
    bind_once /run "$DEBIAN_ROOT/run/host"
    [ -d /mnt/sdcard ] && bind_once /mnt/sdcard "$DEBIAN_ROOT/mnt/sdcard" || true
    cp /etc/resolv.conf "$DEBIAN_ROOT/etc/resolv.conf" 2>/dev/null || true
    cat >"$DEBIAN_ROOT/etc/profile.d/linxr.sh" <<EOF
export DISPLAY="$DISPLAY_NUM"
export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/host/linxr-desktop/dbus.sock"
export XDG_RUNTIME_DIR="/run/host/linxr-desktop/xdg"
export DOCKER_HOST="unix:///run/host/docker.sock"
EOF
}

umount_debian() {
    [ -d "$DEBIAN_ROOT" ] || return 0
    for _mp in $(awk -v root="$DEBIAN_ROOT/" 'index($2, root) == 1 { print $2 }' /proc/mounts 2>/dev/null | sort -r); do
        umount -l "$_mp" 2>/dev/null || true
    done
}

spawn_guest_gtk() {
    if [ "$WM" = "debian" ]; then
        _name=$1
        shift
        (
            exec env -i \
                PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
                HOME=/root \
                DISPLAY="$DISPLAY_NUM" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/host/linxr-desktop/dbus.sock" \
                XDG_RUNTIME_DIR="/run/host/linxr-desktop/xdg" \
                XDG_DATA_DIRS="/usr/local/share:/usr/share" \
                NO_AT_BRIDGE=1 \
                GTK_A11Y=none \
                QT_ACCESSIBILITY=0 \
                GDK_GL=disable \
                LIBGL_DRIVERS_PATH=/nonexistent \
                DOCKER_HOST="unix:///run/host/docker.sock" \
                chroot "$DEBIAN_ROOT" "$@"
        ) </dev/null >>"$LOG_DIR/$_name.log" 2>&1 &
        echo $! >"$STATE_DIR/$_name.pid"
        log "started debian $_name (pid $!): $*"
    else
        spawn_gtk "$@"
    fi
}

start_xfsettingsd() {
    spawn_guest_gtk xfsettingsd xfsettingsd --disable-wm-check
}

start_wm() {
    echo "starting window manager ($WM)" >"$STATE_DIR/stage"
    if [ "$WM" = "xfce4" ] || [ "$WM" = "debian" ]; then
        spawn_guest_gtk wm xfwm4 --compositor=off
    else
        spawn_gtk wm openbox
    fi
}

start_panel() {
    if [ "$WM" = "xfce4" ] || [ "$WM" = "debian" ]; then
        spawn_guest_gtk panel xfce4-panel --disable-wm-check
    elif have tint2; then
        spawn_gtk panel tint2
    fi
}

start_xfdesktop() {
    spawn_guest_gtk xfdesktop xfdesktop --disable-wm-check
}

start_x11vnc() {
    echo "starting x11vnc on port $VNC_PORT" >"$STATE_DIR/stage"
    if port_listening "$VNC_PORT"; then
        fail_component x11vnc "Port $VNC_PORT is already in use by another process"
        return 1
    fi
    # -noncache: noVNC cannot use x11vnc's client-side cache (it would show the
    #            cache area below the screen).
    # -noxrecord -nowf -noscr: skip the scroll/wireframe heuristics, they cost
    #            CPU under TCG.
    # -xkb:      map keysyms through XKB so symbols typed on the phone keyboard
    #            arrive as the right keys.
    spawn x11vnc x11vnc -display "$DISPLAY_NUM" -rfbport "$VNC_PORT" -nopw -forever -shared \
        -noncache -noxdamage -noxrecord -nowf -noscr -xkb -nobell -wait 80 -defer 80
    wait_port x11vnc "$VNC_PORT" 60
}

start_websockify() {
    echo "starting websockify (noVNC) on port $WEB_PORT" >"$STATE_DIR/stage"
    if port_listening "$WEB_PORT"; then
        fail_component websockify "Port $WEB_PORT is already in use by another process"
        return 1
    fi
    [ -f "$NOVNC_DIR/vnc.html" ] && [ ! -e "$NOVNC_DIR/index.html" ] &&
        ln -sf "$NOVNC_DIR/vnc.html" "$NOVNC_DIR/index.html"
    write_novnc_proxy
    spawn websockify python3 -u -B /usr/local/bin/linxr-novnc-proxy "$NOVNC_DIR" "$WEB_PORT" 127.0.0.1 "$VNC_PORT"
    wait_port websockify "$WEB_PORT" 60
}

# Components the supervisor restarts when they exit (Xvfb is not in the list:
# if the display dies, everything on it is gone, so the session ends).
supervised_components() {
    if [ "$WM" = "xfce4" ] || [ "$WM" = "debian" ]; then
        echo "dbus xfsettingsd wm panel xfdesktop x11vnc websockify"
    else
        echo "dbus wm panel x11vnc websockify"
    fi
}

start_component() {
    case "$1" in
        dbus) start_dbus ;;
        xfsettingsd) start_xfsettingsd ;;
        wm) start_wm ;;
        panel) start_panel ;;
        xfdesktop) start_xfdesktop ;;
        x11vnc) start_x11vnc ;;
        websockify) start_websockify ;;
    esac
}

wait_proc_settle() {
    # wait_proc_settle NAME MAX_SEC: wait until NAME finishes heavy startup CPU
    # (three consecutive sleeping snapshots after at least 10s), exits, or times out.
    # Measure real wall-clock seconds so TCG CPU load cannot stretch MAX_SEC by 5x.
    _name=$1
    _max=${2:-60}
    _start_ts=$(date +%s)
    _elapsed=0
    _slept=0
    echo "waiting for $_name to settle" >"$STATE_DIR/stage"
    while [ "$_elapsed" -lt "$_max" ]; do
        stopping && return 1
        IFS= read -r _wpid 2>/dev/null <"$STATE_DIR/$_name.pid" || return 0
        [ -r "/proc/$_wpid/stat" ] || return 0
        IFS= read -r _wstat 2>/dev/null <"/proc/$_wpid/stat" || return 0
        _wstate="${_wstat##*) }"
        case "$_wstate" in
            Z*|"" ) return 0 ;;
            S*)
                if [ "$_elapsed" -ge 10 ]; then
                    _slept=$((_slept + 1))
                    [ "$_slept" -ge 3 ] && return 0
                fi
                ;;
            *) _slept=0 ;;
        esac
        sleep 2
        _elapsed=$(($(date +%s) - _start_ts))
    done
    return 0
}

start_all() {
    start_xvfb || return 1
    export DISPLAY="$DISPLAY_NUM"
    if have xsetroot; then
        xsetroot -solid "#123456" 2>/dev/null || true
    elif have python3; then
        python3 -c '
import ctypes
try:
    x = ctypes.CDLL("libX11.so.6")
    x.XOpenDisplay.restype = ctypes.c_void_p
    x.XOpenDisplay.argtypes = [ctypes.c_char_p]
    x.XDefaultScreen.argtypes = [ctypes.c_void_p]
    x.XRootWindow.restype = ctypes.c_ulong
    x.XRootWindow.argtypes = [ctypes.c_void_p, ctypes.c_int]
    x.XSetWindowBackground.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong]
    x.XClearWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
    x.XFlush.argtypes = [ctypes.c_void_p]
    x.XCloseDisplay.argtypes = [ctypes.c_void_p]
    d = x.XOpenDisplay(None)
    if d:
        r = x.XRootWindow(d, x.XDefaultScreen(d))
        x.XSetWindowBackground(d, r, 0x123456)
        x.XClearWindow(d, r)
        x.XFlush(d)
        x.XCloseDisplay(d)
except Exception:
    pass
' 2>/dev/null || true
    fi
    write_native_pixbuf_loaders
    write_pixbuf_preload
    start_x11vnc || return 1
    start_websockify || return 1
    start_dbus
    if [ "$WM" = "debian" ]; then
        mount_debian || { fail_component wm "Failed to mount Debian rootfs at $DEBIAN_ROOT"; return 1; }
        setup_xfce_config "$DEBIAN_ROOT"
        start_wm
        wait_alive wm 2 || return 1
        wait_proc_settle wm 35 || return 1
        start_panel
        wait_proc_settle panel 45 || return 1
        start_xfdesktop
        wait_proc_settle xfdesktop 35 || return 1
        start_xfsettingsd
    elif [ "$WM" = "xfce4" ]; then
        setup_xfce_config
        start_wm
        wait_alive wm 2 || return 1
        wait_proc_settle wm 35 || return 1
        start_panel
        wait_proc_settle panel 45 || return 1
        start_xfdesktop
        wait_proc_settle xfdesktop 35 || return 1
        start_xfsettingsd
    else
        setup_openbox_config
        start_wm
        wait_alive wm 2 || return 1
        start_panel
        have xsetroot && xsetroot -solid "#24283b" 2>/dev/null
    fi
    echo "running" >"$STATE_DIR/stage"
}

teardown() {
    for _c in websockify x11vnc xfdesktop panel wm xfsettingsd dbus xvfb; do
        _p=$(read_pid "$_c")
        pid_alive "$_p" && kill -TERM "$_p" 2>/dev/null
    done
    _i=0
    while [ "$_i" -lt 10 ]; do
        _left=0
        for _c in websockify x11vnc xfdesktop panel wm xfsettingsd dbus xvfb; do
            comp_alive "$_c" && _left=1
        done
        [ "$_left" = 0 ] && break
        sleep 0.3
        _i=$((_i + 1))
    done
    killall -TERM xfconfd 2>/dev/null || true
    for _c in websockify x11vnc xfdesktop panel wm xfsettingsd dbus xvfb; do
        _p=$(read_pid "$_c")
        pid_alive "$_p" && kill -KILL "$_p" 2>/dev/null
        [ -n "$_p" ] && wait "$_p" 2>/dev/null
        rm -f "$STATE_DIR/$_c.pid" "$STATE_DIR/$_c.restarts"
    done
    killall -KILL xfconfd 2>/dev/null || true
    umount_debian
    comp_alive xvfb || rm -f "$X_LOCK" "$X_SOCKET"
    rm -f "$STATE_DIR/dbus.sock" "$STATE_DIR/dbus.env"
}

# restart_component NAME: called by the supervisor when NAME has exited.
restart_component() {
    _c=$1
    _now=$(date +%s)
    _count=0
    _first=$_now
    if [ -f "$STATE_DIR/$_c.restarts" ]; then
        read -r _count _first <"$STATE_DIR/$_c.restarts"
        # Forget restarts older than 10 minutes.
        [ $((_now - ${_first:-$_now})) -gt 600 ] && { _count=0; _first=$_now; }
    fi
    if [ "${_count:-0}" -ge "$MAX_RESTARTS" ]; then
        return 0
    fi
    _count=$((_count + 1))
    echo "$_count $_first" >"$STATE_DIR/$_c.restarts"
    log "$_c exited; restarting ($_count/$MAX_RESTARTS). Last log lines: $(log_tail "$_c" 3 | tr '\n' ' ')"
    echo "--- restart $_count at $(date '+%H:%M:%S') ---" >>"$LOG_DIR/$_c.log"
    start_component "$_c"
    if [ "$_count" -ge "$MAX_RESTARTS" ] && ! comp_alive "$_c"; then
        set_phase degraded
        set_error "$_c keeps exiting (restarted $MAX_RESTARTS times in 10 minutes); restart the desktop. Last log lines: $(log_tail "$_c" 3 | tr '\n' ' ')"
    fi
}

cmd_supervise() {
    STOP_REQUESTED=0
    trap 'STOP_REQUESTED=1' TERM INT
    trap '' HUP
    echo $$ >"$STATE_DIR/monitor.pid" || exit 1
    RES=$(get_res)
    WM=$(get_wm)
    export HOME=/root NO_AT_BRIDGE=1 GTK_A11Y=none QT_ACCESSIBILITY=0 GTK_USE_PORTAL=0 GIO_USE_VFS=local GDK_GL=disable LIBGL_DRIVERS_PATH=/nonexistent
    [ "$WM" = "xfce4" ] || [ "$WM" = "debian" ] && export XDG_CURRENT_DESKTOP=XFCE
    mkdir -p "$STATE_DIR/no-glycin" "$STATE_DIR/xdg"
    chmod 700 "$STATE_DIR/xdg" 2>/dev/null || true
    export GLYCIN_DATA_DIR="$STATE_DIR/no-glycin"
    export XDG_RUNTIME_DIR="$STATE_DIR/xdg"
    export XDG_DATA_DIRS="/usr/local/share:/usr/share"
    cd /root 2>/dev/null || cd /

    set_phase starting
    log "supervisor $$ starting desktop ($RES, $WM)"
    if ! start_all; then
        stopping && clear_error
        teardown
        if stopping; then set_phase stopped; else set_phase failed; fi
        rm -f "$STATE_DIR/monitor.pid" "$STATE_DIR/stop"
        exit 1
    fi
    rm -f "$STATE_DIR/failed_component"
    set_phase running
    log "desktop running ($RES, $WM)"

    # Open a terminal on the fresh Openbox desktop so it is not empty.
    if [ "$WM" = "openbox" ] && have xterm; then
        setsid xterm -geometry 90x28+40+60 -title "Linxr Terminal" </dev/null >>"$LOG_DIR/apps.log" 2>&1 &
    fi

    while :; do
        sleep 15 &
        _sleep=$!
        wait "$_sleep" 2>/dev/null
        kill "$_sleep" 2>/dev/null
        stopping && break

        if ! comp_alive xvfb || [ ! -S "$X_SOCKET" ]; then
            set_error "Xvfb exited unexpectedly; the desktop session ended. Last log lines: $(log_tail xvfb 3 | tr '\n' ' ')"
            teardown
            set_phase failed
            rm -f "$STATE_DIR/monitor.pid"
            exit 1
        fi
        for _comp in $(supervised_components); do
            [ -f "$STATE_DIR/$_comp.pid" ] || continue
            comp_alive "$_comp" && continue
            wait "$(read_pid "$_comp")" 2>/dev/null
            restart_component "$_comp"
        done
        if [ "$(get_phase)" = "degraded" ] && desktop_healthy; then
            _gave_up=0
            for _comp in $(supervised_components); do
                [ -f "$STATE_DIR/$_comp.pid" ] && ! comp_alive "$_comp" && _gave_up=1
            done
            [ "$_gave_up" = 0 ] && { set_phase running; clear_error; }
        fi
    done

    log "supervisor $$ stopping desktop"
    teardown
    set_phase stopped
    rm -f "$STATE_DIR/monitor.pid" "$STATE_DIR/stop"
}

# ── Commands ─────────────────────────────────────────────────────────────────

json_bool() {
    if "$@"; then echo true; else echo false; fi
}

status_json() {
    _wm=$(get_wm)
    _res=$(get_res)
    _xvfb=$(json_bool comp_alive xvfb)
    _wmup=$(json_bool comp_alive wm)
    _vnc=$(json_bool comp_alive x11vnc)
    _ws=$(json_bool comp_alive websockify)
    _vncl=$(json_bool port_listening "$VNC_PORT")
    _webl=$(json_bool port_listening "$WEB_PORT")
    _running=false
    if [ "$_xvfb:$_wmup:$_vnc:$_ws:$_vncl:$_webl" = true:true:true:true:true:true ] &&
        [ -S "$X_SOCKET" ]; then
        _running=true
    fi
    _supervised=$(json_bool comp_alive monitor)
    # state: running | degraded (supervisor is restarting something, or gave
    # up on a non-essential part) | starting | failed | stopped
    _phase=$(get_phase)
    if [ "$_running" = true ]; then
        [ "$_phase" = "degraded" ] || _phase=running
    elif [ "$_supervised" = true ]; then
        [ "$_phase" = "starting" ] || _phase=degraded
    elif [ "$_phase" != "failed" ]; then
        _phase=stopped
    fi
    _err=""
    if [ "$_phase" != "running" ]; then
        _err=$(cat "$STATE_DIR/error" 2>/dev/null)
    fi

    _istate=$(cat "$STATE_DIR/install.state" 2>/dev/null)
    _ierr=$(cat "$STATE_DIR/install.error" 2>/dev/null)
    if [ "$_istate" = "running" ] && ! install_running; then
        _istate=failed
        [ -n "$_ierr" ] || _ierr="The installer stopped unexpectedly; see the install log"
    fi
    _iprog=$(grep -o '^( *[0-9]*/[0-9]*)' "$LOG_DIR/install.log" 2>/dev/null | tail -n 1 | tr -d '() ')
    _istep=$(grep -v '^[[:space:]]*$' "$LOG_DIR/install.log" 2>/dev/null | tail -n 1 | cut -c1-160)

    printf '{"installed": %s, "running": %s, "state": "%s", "supervised": %s, ' \
        "$(json_bool is_installed "$_wm")" "$_running" "$_phase" "$_supervised"
    printf '"openbox_installed": %s, "xfce_installed": %s, "debian_installed": %s, ' \
        "$(json_bool is_installed openbox)" "$(json_bool is_installed xfce4)" "$(json_bool is_installed debian)"
    printf '"xvfb": %s, "window_manager": %s, "x11vnc": %s, "websockify": %s, "vnc_listening": %s, "web_listening": %s, ' \
        "$_xvfb" "$_wmup" "$_vnc" "$_ws" "$_vncl" "$_webl"
    printf '"display": "%s", "resolution": "%s", "wm": "%s", "web_port": %s, "vnc_port": %s, ' \
        "$DISPLAY_NUM" "$_res" "$_wm" "$WEB_PORT" "$VNC_PORT"
    printf '"error": "%s", "failed_component": "%s", "stage": "%s", ' \
        "$(json_escape "$_err")" "$(json_escape "$(cat "$STATE_DIR/failed_component" 2>/dev/null)")" \
        "$(json_escape "$(cat "$STATE_DIR/stage" 2>/dev/null)")"
    printf '"install_state": "%s", "install_mode": "%s", "install_progress": "%s", "install_step": "%s", "install_error": "%s"}\n' \
        "${_istate:-idle}" "$(json_escape "$(cat "$STATE_DIR/install.mode" 2>/dev/null)")" \
        "$(json_escape "$_iprog")" "$(json_escape "$_istep")" "$(json_escape "$_ierr")"
}

cmd_status() {
    status_json
}

# Stop the supervisor and every desktop process, including ones left by older
# versions of this script that did not record pids.
stop_all() {
    _m=$(read_pid monitor)
    if pid_alive "$_m"; then
        touch "$STATE_DIR/stop"
        kill -TERM "$_m" 2>/dev/null
        _i=0
        while pid_alive "$_m" && [ "$_i" -lt 50 ]; do
            sleep 0.3
            _i=$((_i + 1))
        done
        pid_alive "$_m" && kill -KILL "$_m" 2>/dev/null
    fi
    teardown
    pkill -TERM -f "linxr-novnc-proxy.*$WEB_PORT" 2>/dev/null
    pkill -TERM -f "websockify.*:$WEB_PORT" 2>/dev/null
    pkill -TERM -f "x11vnc -display $DISPLAY_NUM" 2>/dev/null
    killall -TERM xfdesktop xfce4-panel xfwm4 xfsettingsd tint2 openbox 2>/dev/null
    pkill -TERM -f "Xvfb $DISPLAY_NUM" 2>/dev/null
    sleep 0.5
    pkill -KILL -f "linxr-novnc-proxy.*$WEB_PORT" 2>/dev/null
    pkill -KILL -f "websockify.*:$WEB_PORT" 2>/dev/null
    pkill -KILL -f "x11vnc -display $DISPLAY_NUM" 2>/dev/null
    killall -KILL xfdesktop xfce4-panel xfwm4 xfsettingsd tint2 openbox 2>/dev/null
    pkill -KILL -f "Xvfb $DISPLAY_NUM" 2>/dev/null
    pgrep -f "Xvfb $DISPLAY_NUM" >/dev/null 2>&1 || rm -f "$X_LOCK" "$X_SOCKET"
    rm -f "$STATE_DIR/monitor.pid" "$STATE_DIR/stop" "$STATE_DIR/stage" "$STATE_DIR/failed_component"
    set_phase stopped
}

cmd_stop() {
    take_lock || true
    say "Stopping Linxr Virtual Desktop..."
    stop_all
    if [ "${1:-}" != "--keep-error" ]; then
        clear_error
    fi
    say "Virtual Desktop stopped."
    status_json
}

# First component that is not up, for the timeout message.
first_missing_component() {
    if ! comp_alive xvfb || [ ! -S "$X_SOCKET" ]; then echo "Xvfb (display $DISPLAY_NUM)"
    elif ! comp_alive wm; then echo "window manager ($(get_wm))"
    elif ! comp_alive x11vnc || ! port_listening "$VNC_PORT"; then echo "x11vnc (port $VNC_PORT)"
    elif ! comp_alive websockify || ! port_listening "$WEB_PORT"; then echo "websockify/noVNC (port $WEB_PORT)"
    else echo "desktop"
    fi
}

cmd_start() {
    _force=$1
    _res=${2:-$(get_res)}
    _wm_arg=${3:-$(get_wm)}
    valid_res "$_res" || die 2 "Invalid resolution '$_res'. Use WIDTHxHEIGHT, for example 1280x720"
    _wm=$(normalize_wm "$_wm_arg") || die 2 "Unknown desktop environment '$_wm_arg'. Use openbox, xfce4, or debian"
    install_running && die 75 "Desktop packages are still being installed. Start the desktop when the install finishes"
    is_installed "$_wm" || die 3 "The $_wm desktop is not installed. Install it first (linxr-desktop install $_wm)"
    take_lock || die 75 "Another desktop start is already in progress"

    if [ "$_force" != 1 ] && desktop_healthy && comp_alive monitor &&
        [ "$(get_res)" = "$_res" ] && [ "$(get_wm)" = "$_wm" ]; then
        say "Virtual Desktop already running ($_res, $_wm)."
        status_json
        exit 0
    fi

    if comp_alive monitor || comp_alive xvfb || comp_alive wm || comp_alive x11vnc || comp_alive websockify; then
        stop_all
    else
        rm -f "$X_LOCK" "$X_SOCKET" "$STATE_DIR/monitor.pid" "$STATE_DIR/stop" "$STATE_DIR/stage" "$STATE_DIR/failed_component" 2>/dev/null || true
    fi
    clear_error
    save_conf "$_res" "$_wm"
    for _l in xvfb wm panel xfdesktop xfsettingsd dbus x11vnc websockify apps; do
        : >"$LOG_DIR/$_l.log"
    done
    set_phase starting
    say "Starting Linxr Virtual Desktop ($_res, $_wm)..."
    if have setsid; then
        setsid "$SELF" _supervise </dev/null >>"$LOG_DIR/desktop.log" 2>&1 &
    else
        "$SELF" _supervise </dev/null >>"$LOG_DIR/desktop.log" 2>&1 &
    fi

    _start_ts=$(date +%s)
    _i=0
    while [ "$_i" -lt "$START_TIMEOUT" ]; do
        sleep 2
        _i=$(($(date +%s) - _start_ts))
        case "$(get_phase)" in
            running|degraded)
                if desktop_healthy; then
                    say "Linxr Virtual Desktop started on $DISPLAY_NUM ($_res, $_wm)."
                    status_json
                    exit 0
                fi
                ;;
            failed)
                echo "Error: $(cat "$STATE_DIR/error" 2>/dev/null)" >&2
                status_json
                exit 1
                ;;
            stopped)
                set_error "The desktop was stopped while it was starting"
                status_json
                exit 1
                ;;
        esac
        # Scheduling under TCG can delay registration. The overall startup
        # timeout bounds the wait if the supervisor never writes its PID.
        if [ -s "$STATE_DIR/monitor.pid" ] && ! comp_alive monitor; then
            stop_all
            [ -s "$STATE_DIR/error" ] || set_error "The desktop supervisor exited unexpectedly. See the desktop log"
            set_phase failed
            echo "Error: $(cat "$STATE_DIR/error")" >&2
            status_json
            exit 1
        fi
    done

    _missing=$(first_missing_component)
    _timeout_error="Timed out after $START_TIMEOUT s waiting for $_missing ($(cat "$STATE_DIR/stage" 2>/dev/null))"
    stop_all
    set_phase failed
    set_error "$_timeout_error"
    echo "Error: $_timeout_error" >&2
    status_json
    exit 1
}

ilog() {
    printf '%s\n' "$*" >>"$LOG_DIR/install.log"
}

install_failed() {
    printf '%s\n' "$*" >"$STATE_DIR/install.error"
    echo failed >"$STATE_DIR/install.state"
    ilog "ERROR: $*"
    [ -n "${_tailpid:-}" ] && kill "$_tailpid" 2>/dev/null
    echo "Error: $*" >&2
    status_json
    exit 1
}

# Point apk at the Alpine branch this image was built from. A repository file
# for another branch (older bootstraps wrote v3.20 into 3.24 images) makes apk
# mix releases and fail to resolve the desktop's dependencies.
ensure_apk_repos() {
    _rel=$(cut -d. -f1,2 /etc/alpine-release 2>/dev/null)
    case "$_rel" in
        [0-9]*.[0-9]*) ;;
        *) return 0 ;;
    esac
    _f=/etc/apk/repositories
    [ -f "$_f" ] || return 0
    sed -i 's/\r$//' "$_f" 2>/dev/null
    if grep -q '/alpine/v[0-9]' "$_f" && ! grep -q "/alpine/v$_rel/" "$_f"; then
        ilog "Pointing /etc/apk/repositories at v$_rel to match this image (was: $(grep -o '/alpine/v[0-9.]*/' "$_f" | head -n 1))"
        sed -i "s#/alpine/v[0-9][0-9]*\.[0-9][0-9]*/#/alpine/v$_rel/#g" "$_f"
    fi
}

cmd_install() {
    _mode=$(normalize_wm "${1:-openbox}") || die 2 "Unknown desktop environment '${1:-}'. Use openbox, xfce4, or debian"
    if install_running; then
        die 75 "An install is already running (pid $(read_pid install)). Progress: $LOG_DIR/install.log"
    fi
    echo $$ >"$STATE_DIR/install.pid"
    echo running >"$STATE_DIR/install.state"
    echo "$_mode" >"$STATE_DIR/install.mode"
    rm -f "$STATE_DIR/install.error"
    : >"$LOG_DIR/install.log"
    _tailpid=""
    if [ -t 1 ]; then
        tail -f "$LOG_DIR/install.log" &
        _tailpid=$!
    fi

    if [ "$_mode" = "debian" ]; then
        _pkgs="$COMMON_PKGS $DEBIAN_HOST_PKGS"
        _need_mb=1400
    elif [ "$_mode" = "xfce4" ]; then
        _pkgs="$COMMON_PKGS $XFCE_PKGS"
        _need_mb=950
    else
        _pkgs="$COMMON_PKGS $OPENBOX_PKGS"
        _need_mb=250
    fi
    ilog "Installing the $_mode desktop: $_pkgs"

    _free_mb=$(df -Pm / 2>/dev/null | awk 'NR == 2 { print $4 }')
    case "$_free_mb" in
        ''|*[!0-9]*) ;;
        *)
            [ "$_free_mb" -lt "$_need_mb" ] &&
                install_failed "Not enough disk space: $_free_mb MB free, the $_mode desktop needs about $_need_mb MB. Free space or choose a larger disk in Settings"
            ;;
    esac

    ensure_apk_repos
    sed -i '/199.232.114.132/d' /etc/hosts 2>/dev/null

    # --wait: if another apk (for example the boot-time bootstrap) holds the
    # database lock, wait for it instead of killing it mid-transaction.
    # shellcheck disable=SC2086  # the package list is intentionally split
    apk --wait 600 add --no-cache $_pkgs >>"$LOG_DIR/install.log" 2>&1
    _rc=$?
    if [ "$_rc" -ne 0 ]; then
        _why=$(grep -E 'WARNING: (fetching|updating)|ERROR|unable to|temporary error|No space|no such package|breaks:|conflicts:' "$LOG_DIR/install.log" |
            tail -n 6 | sed 's/^[[:space:]]*//' | tr '\n' ' ')
        [ -n "$_why" ] || _why=$(tail -n 2 "$LOG_DIR/install.log" | tr '\n' ' ')
        if grep -qE 'WARNING: (fetching|updating)' "$LOG_DIR/install.log"; then
            _why="Could not reach the Alpine package mirror; check the VM's internet connection. $_why"
        fi
        install_failed "apk add failed (exit $_rc): $_why"
    fi

    if [ "$_mode" = "debian" ]; then
        mkdir -p "$DEBIAN_ROOT"
        if [ ! -x "$DEBIAN_ROOT/usr/bin/apt-get" ]; then
            ilog "Bootstrapping Debian 12 (bookworm arm64) glibc rootfs..."
            debootstrap --arch=arm64 --variant=minbase bookworm "$DEBIAN_ROOT" http://deb.debian.org/debian >>"$LOG_DIR/install.log" 2>&1 ||
                install_failed "debootstrap failed. See desktop install log for details."
        fi
        cat >"$DEBIAN_ROOT/etc/apt/sources.list" <<'DEBSRC'
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
DEBSRC
        mount_debian || install_failed "Failed to mount Debian chroot filesystems"
        ilog "Installing Debian XFCE4 + Whisker Menu + Epiphany Web Browser..."
        # shellcheck disable=SC2086
        chroot "$DEBIAN_ROOT" env DEBIAN_FRONTEND=noninteractive PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
            sh -c "apt-get update && apt-get install -y --no-install-recommends $DEBIAN_APT_PKGS && apt-get clean" >>"$LOG_DIR/install.log" 2>&1
        _drc=$?
        umount_debian
        [ "$_drc" -eq 0 ] || install_failed "Debian apt-get install failed (exit $_drc). See desktop install log."
    fi

    if ! is_installed "$_mode"; then
        install_failed "Packages were installed but the $_mode desktop is still incomplete (missing Xvfb, x11vnc, websockify, noVNC or the window manager)"
    fi

    patch_websockify
    write_pixbuf_preload
    if [ "$_mode" = "debian" ]; then
        setup_xfce_config "$DEBIAN_ROOT"
    elif [ "$_mode" = "xfce4" ]; then
        setup_xfce_config
    else
        setup_openbox_config
    fi

    ilog "Installation finished."
    echo ok >"$STATE_DIR/install.state"
    [ -n "$_tailpid" ] && kill "$_tailpid" 2>/dev/null
    status_json
}

# launch_detached CMD [ARGS...]: run an app on the desktop, detached from us.
launch_detached() {
    _dbus=
    if IFS= read -r _entry 2>/dev/null <"$STATE_DIR/dbus.env"; then
        case "$_entry" in DBUS_SESSION_BUS_ADDRESS=*) _dbus=${_entry#*=} ;; esac
    fi
    _cur_wm=$(get_wm)
    (
        exec </dev/null >>"$LOG_DIR/apps.log" 2>&1
        mkdir -p "$STATE_DIR/xdg"
        chmod 700 "$STATE_DIR/xdg" 2>/dev/null || true
        if [ "$_cur_wm" = "debian" ] && [ -d "$DEBIAN_ROOT" ]; then
            mount_debian 2>/dev/null || true
            if have setsid; then
                exec setsid env -i \
                    PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
                    HOME=/root \
                    DISPLAY="$DISPLAY_NUM" \
                    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/host/linxr-desktop/dbus.sock" \
                    XDG_RUNTIME_DIR="/run/host/linxr-desktop/xdg" \
                    XDG_DATA_DIRS="/usr/local/share:/usr/share" \
                    NO_AT_BRIDGE=1 GTK_A11Y=none QT_ACCESSIBILITY=0 GTK_USE_PORTAL=0 GIO_USE_VFS=local GDK_GL=disable LIBGL_DRIVERS_PATH=/nonexistent XDG_CURRENT_DESKTOP=XFCE \
                    DOCKER_HOST="unix:///run/host/docker.sock" \
                    chroot "$DEBIAN_ROOT" "$@"
            fi
            exec env -i \
                PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
                HOME=/root \
                DISPLAY="$DISPLAY_NUM" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/host/linxr-desktop/dbus.sock" \
                XDG_RUNTIME_DIR="/run/host/linxr-desktop/xdg" \
                XDG_DATA_DIRS="/usr/local/share:/usr/share" \
                NO_AT_BRIDGE=1 GTK_A11Y=none QT_ACCESSIBILITY=0 GTK_USE_PORTAL=0 GIO_USE_VFS=local GDK_GL=disable LIBGL_DRIVERS_PATH=/nonexistent XDG_CURRENT_DESKTOP=XFCE \
                DOCKER_HOST="unix:///run/host/docker.sock" \
                chroot "$DEBIAN_ROOT" "$@"
        fi
        cd /root 2>/dev/null || cd /
        export DISPLAY="$DISPLAY_NUM" HOME=/root NO_AT_BRIDGE=1 GTK_A11Y=none QT_ACCESSIBILITY=0 \
               GTK_USE_PORTAL=0 GIO_USE_VFS=local GDK_GL=disable LIBGL_DRIVERS_PATH=/nonexistent XDG_CURRENT_DESKTOP=XFCE \
               GLYCIN_DATA_DIR="$STATE_DIR/no-glycin" XDG_RUNTIME_DIR="$STATE_DIR/xdg" \
               XDG_DATA_DIRS="/usr/local/share:/usr/share"
        [ -r "$PRELOAD_SO" ] && export LD_PRELOAD="$PRELOAD_SO${LD_PRELOAD:+:$LD_PRELOAD}"
        [ -n "$_dbus" ] && export DBUS_SESSION_BUS_ADDRESS="$_dbus"
        if have setsid; then
            exec setsid "$@"
        fi
        exec "$@"
    ) &
    log "launched app ($_cur_wm): $*"
}

have_in_wm() {
    if [ "$(get_wm)" = "debian" ]; then
        [ -x "$DEBIAN_ROOT/usr/bin/$1" ] || [ -x "$DEBIAN_ROOT/usr/local/bin/$1" ] || [ -x "$DEBIAN_ROOT/bin/$1" ]
    else
        have "$1"
    fi
}

# Apps come from this allow-list only; nothing from the request is executed.
cmd_app() {
    _id=${1:-}
    case "$_id" in
        terminal|browser|files|editor|calculator|calc|images|archiver|monitor|appfinder) ;;
        *) die 2 "Unknown app '$_id'. Allowed: terminal, browser, files, editor, calculator, images, archiver, monitor, appfinder" ;;
    esac
    comp_alive xvfb && [ -S "$X_SOCKET" ] || die 4 "The desktop is not running. Start it first"
    case "$_id" in
        terminal)
            if have_in_wm xfce4-terminal; then launch_detached xfce4-terminal --working-directory=/root
            elif have_in_wm xterm; then launch_detached xterm -geometry 90x28 -title "Linxr Terminal"
            else die 3 "No terminal app is installed. Reinstall the desktop packages"
            fi
            ;;
        browser)
            [ "$(get_wm)" = "debian" ] && write_browser_wrapper "$DEBIAN_ROOT" || write_browser_wrapper
            if have_in_wm chromium || have_in_wm chromium-browser || have_in_wm firefox || have_in_wm firefox-esr || have_in_wm epiphany || have_in_wm epiphany-browser || have_in_wm netsurf; then
                launch_detached /usr/local/bin/linxr-browser
            else die 3 "No web browser is installed. Reinstall the desktop packages"
            fi
            ;;
        files)
            if have_in_wm thunar; then launch_detached thunar /root
            elif have_in_wm pcmanfm; then launch_detached pcmanfm /root
            else die 3 "No file manager is installed. Reinstall the desktop packages"
            fi
            ;;
        editor)
            if have_in_wm mousepad; then launch_detached mousepad
            else die 3 "No text editor is installed. Reinstall the desktop packages"
            fi
            ;;
        calculator|calc)
            if have_in_wm galculator; then launch_detached galculator
            elif have_in_wm xcalc; then launch_detached xcalc
            else die 3 "No calculator is installed. Reinstall the desktop packages to add galculator"
            fi
            ;;
        images)
            if have_in_wm ristretto; then launch_detached ristretto
            else die 3 "Image viewer (ristretto) is not installed"
            fi
            ;;
        archiver)
            if have_in_wm xarchiver; then launch_detached xarchiver
            else die 3 "Archive manager (xarchiver) is not installed"
            fi
            ;;
        monitor)
            if have_in_wm xfce4-taskmanager; then launch_detached xfce4-taskmanager
            elif have_in_wm xfce4-terminal && have_in_wm htop; then launch_detached xfce4-terminal -e htop
            else die 3 "System monitor is not installed"
            fi
            ;;
        appfinder)
            if have_in_wm xfce4-appfinder; then launch_detached xfce4-appfinder
            else die 3 "App Finder is not installed"
            fi
            ;;
    esac
    printf '{"ok": true, "status": "ok", "app": "%s"}\n' "$_id"
}

cmd_log() {
    _name=${1:-desktop}
    _lines=${2:-200}
    case "$_lines" in ''|*[!0-9]*) _lines=200 ;; esac
    case "$_name" in
        desktop|install|xvfb|wm|panel|xfdesktop|xfsettingsd|dbus|x11vnc|websockify|apps)
            tail -n "$_lines" "$LOG_DIR/$_name.log" 2>/dev/null
            ;;
        *) die 2 "Unknown log '$_name'" ;;
    esac
}

case "${1:-}" in
    status) cmd_status ;;
    start) cmd_start 0 "${2:-}" "${3:-}" ;;
    restart) cmd_start 1 "" "" ;;
    stop) cmd_stop "${2:-}" ;;
    install) cmd_install "${2:-}" ;;
    app) cmd_app "${2:-}" ;;
    log) cmd_log "${2:-}" "${3:-}" ;;
    _supervise) cmd_supervise ;;
    *)
        echo "Usage: linxr-desktop {status|start [WxH] [openbox|xfce4|debian]|stop|restart|install [openbox|xfce4|debian]|app <terminal|browser|files|editor|calculator>|log [name] [lines]}" >&2
        exit 2
        ;;
esac
