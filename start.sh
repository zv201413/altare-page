#!/bin/bash
# Altare Sandbox（proot）启动模板；自定义项仅放 /root/.env。
# 后端仅监听本机，Caddy 监听 WEB_PORT，按 X-Forwarded-Host 分流。
set -euo pipefail
export HOME=/root
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
BASE="$(cd "$(dirname "$0")" && pwd)"
STACK=/root/altare-stack
BIN="$STACK/bin"
export XDG_RUNTIME_DIR="$STACK/run/xdg"
mkdir -p "$STACK"/{logs,run,data,home} "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
log() { echo "[start] $*"; }
[ -f "$BASE/.env" ] || { log "ERROR: 缺 $BASE/.env"; exit 1; }
set -a; . "$BASE/.env"; set +a
[[ ${WEB_PORT:-} =~ ^[0-9]{1,5}$ ]] && (( 10#$WEB_PORT > 0 && 10#$WEB_PORT < 65536 )) \
  || { log "ERROR: WEB_PORT 必须填写 Network 分配的 web 端口（1-65535）"; exit 1; }
WEB_PORT=$((10#$WEB_PORT))
PANEL_USER="${PANEL_USER:-admin}"; TTYD_USER="${TTYD_USER:-admin}"
BROWSER_START_URL="${BROWSER_START_URL:-https://example.com}"
SCREEN_SIZE="${SCREEN_SIZE:-1280x720}"
BROWSER_INPUT_MODE="${BROWSER_INPUT_MODE:-cloud}"
[[ "$BROWSER_INPUT_MODE" == cloud || "$BROWSER_INPUT_MODE" == xim || "$BROWSER_INPUT_MODE" == local ]] \
  || { log "ERROR: BROWSER_INPUT_MODE 应为 cloud、xim 或 local"; exit 1; }
KOMARI_PORT=25774; TTYD_PORT=7681; NOVNC_PORT=6080; VNC_PORT=5900; DISPLAY_NUM=99
[[ "$SCREEN_SIZE" =~ ^[1-9][0-9]*x[1-9][0-9]*$ ]] \
  || { log "ERROR: SCREEN_SIZE 格式应为 1280x720"; exit 1; }
for host in "${KOMARI_HOST:-}" "${TTYD_HOST:-}" "${BROWSER_HOST:-}"; do
  [[ -z "$host" || "$host" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ ]] \
    || { log "ERROR: HOST 请填写控制台绑定的完整域名，不带协议或路径"; exit 1; }
done
if [ -n "${BROWSER_HOST:-}" ] && [ -z "${VNC_PASSWORD:-}" ]; then
  log "ERROR: 启用远程浏览器时必须填写 VNC_PASSWORD"; exit 1
fi
if [ "$(cat "$STACK/run/template-version" 2>/dev/null || true)" != 12 ] \
  || [ ! -x "$BIN/komari" ] || [ ! -x "$BIN/caddy" ] || [ ! -x "$BIN/ttyd" ] \
  || ! command -v google-chrome-stable >/dev/null 2>&1; then
  bash "$BASE/install.sh"
fi

# 防止多个登录 shell 同时启动；后台子进程关闭锁 fd。
exec 9>"$STACK/run/start.lock"
flock -n 9 || { log "another start is already running"; exit 0; }
launch() { nohup "$@" 9>&- </dev/null & LAUNCH_PID=$!; }
stop_tree() {
  local pid=$1 child
  [[ "$pid" =~ ^[0-9]+$ ]] && (( pid > 1 )) || return 0
  while read -r child; do
    [ -z "$child" ] || stop_tree "$child"
  done < <(pgrep -P "$pid" || true)
  kill "$pid" 2>/dev/null || true
}
for f in "$STACK"/run/*.pid; do
  [ -f "$f" ] || continue
  stop_tree "$(cat "$f")"
  rm -f "$f"
done
sleep 1
rm -f "/tmp/.X${DISPLAY_NUM}-lock" "/tmp/.X11-unix/X${DISPLAY_NUM}" "$STACK/run/bus"
# Power Restart 会留下 profile 锁；只清理 Singleton 项，保留浏览器数据。
mkdir -p "$STACK/chrome-profile"
rm -f "$STACK/chrome-profile/SingletonLock" "$STACK/chrome-profile/SingletonCookie" \
  "$STACK/chrome-profile/SingletonSocket"

cat > "$STACK/Caddyfile" <<CADDY
{
    auto_https off
    admin off
}
:$WEB_PORT {
CADDY
if [ -n "${KOMARI_HOST:-}" ]; then
cat >> "$STACK/Caddyfile" <<CADDY
    @komari header X-Forwarded-Host $KOMARI_HOST
    handle @komari {
        reverse_proxy 127.0.0.1:$KOMARI_PORT {
            header_up X-Real-IP {http.request.header.X-Forwarded-For}
            header_up Host {http.request.header.X-Forwarded-Host}
        }
    }
CADDY
fi
if [ -n "${TTYD_HOST:-}" ]; then
cat >> "$STACK/Caddyfile" <<CADDY
    @ttyd header X-Forwarded-Host $TTYD_HOST
    handle @ttyd {
        reverse_proxy 127.0.0.1:$TTYD_PORT
    }
CADDY
fi
if [ -n "${BROWSER_HOST:-}" ]; then
cat >> "$STACK/Caddyfile" <<CADDY
    @browser header X-Forwarded-Host $BROWSER_HOST
    handle @browser {
        reverse_proxy 127.0.0.1:$NOVNC_PORT
    }
CADDY
fi
cat >> "$STACK/Caddyfile" <<'CADDY'
    handle {
        respond "not found" 404
    }
}
CADDY
"$BIN/caddy" validate --config "$STACK/Caddyfile" --adapter caddyfile \
  >"$STACK/logs/caddy-validate.log" 2>&1 \
  || { log "ERROR: Caddy 配置错误，见 logs/caddy-validate.log"; exit 1; }

if [ -n "${PANEL_PASSWORD:-}" ]; then
  log "komari panel $KOMARI_PORT"
  # 旧模板的 KOMARI_DB_FILE 不被面板识别，数据库实际落在 /root/data。
  # 旧进程已停止；只在新路径无数据库时复制迁移，保留原文件和主题。
  if [ ! -f "$STACK/data/komari.db" ] && [ -f /root/data/komari.db ]; then
    cp -a /root/data/. "$STACK/data/"
    log "copied legacy /root/data into $STACK/data (original kept)"
  fi
  USER_PWD="$PANEL_USER:$PANEL_PASSWORD" \
  KOMARI_ENABLE_CLOUDFLARED=false \
    launch "$BIN/komari" --database "$STACK/data/komari.db" server -l "127.0.0.1:$KOMARI_PORT" >>"$STACK/logs/komari.log" 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/komari.pid"
fi
if [ -n "${TTYD_PASSWORD:-}" ]; then
  log "ttyd $TTYD_PORT"
  launch "$BIN/ttyd" -c "$TTYD_USER:$TTYD_PASSWORD" -p "$TTYD_PORT" -i 127.0.0.1 -W bash \
    >>"$STACK/logs/ttyd.log" 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/ttyd.pid"
fi

export DISPLAY=":$DISPLAY_NUM" LANG=zh_CN.UTF-8 LC_ALL=zh_CN.UTF-8
# 清掉继承的旧 D-Bus/输入法变量；云端 XIM 与本地拓展可独立使用。
unset GTK_IM_MODULE QT_IM_MODULE SDL_IM_MODULE XMODIFIERS DBUS_SESSION_BUS_ADDRESS
BROWSER_HOME="$STACK/home"
log "Xvfb :$DISPLAY_NUM"
launch Xvfb ":$DISPLAY_NUM" -screen 0 "${SCREEN_SIZE}x24" -nolisten tcp \
  >"$STACK/logs/xvfb.log" 2>&1
echo "$LAUNCH_PID" > "$STACK/run/xvfb.pid"
for attempt in {1..30}; do
  xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && break
  sleep 0.2
done
xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 \
  || { log "ERROR: Xvfb 未启动，见 logs/xvfb.log"; exit 1; }

BROWSER_PRELOAD="${LD_PRELOAD:-}"
if [ "$BROWSER_INPUT_MODE" == cloud ]; then
  log "D-Bus session (proot uid/gid bridge)"
  BROWSER_PRELOAD="$BIN/proot-dbus-credentials.so${LD_PRELOAD:+:$LD_PRELOAD}"
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$STACK/run/bus"
  cat > "$STACK/run/session.conf" <<CONF
<busconfig>
  <type>session</type>
  <listen>unix:path=$STACK/run/bus</listen>
  <auth>EXTERNAL</auth>
  <policy context="default">
    <allow user="*"/><allow own="*"/>
    <allow send_destination="*"/><allow receive_sender="*"/>
  </policy>
</busconfig>
CONF
  HOME="$BROWSER_HOME" LD_PRELOAD="$BROWSER_PRELOAD" \
    launch dbus-daemon --config-file="$STACK/run/session.conf" --nofork --nopidfile \
    >"$STACK/logs/dbus.log" 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/dbus.pid"
  export GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx
  log "fcitx5 GTK (D-Bus enabled)"
  HOME="$BROWSER_HOME" LD_PRELOAD="$BROWSER_PRELOAD" \
    launch fcitx5 --disable=wayland,waylandim >"$STACK/logs/fcitx5.log" 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/fcitx5.pid"
  IM_STATUS=
  for attempt in {1..50}; do
    IM_STATUS=$(HOME="$BROWSER_HOME" LD_PRELOAD="$BROWSER_PRELOAD" fcitx5-remote 2>/dev/null || true)
    [[ "$IM_STATUS" == 1 || "$IM_STATUS" == 2 ]] && break
    sleep 0.2
  done
  [[ "$IM_STATUS" == 1 || "$IM_STATUS" == 2 ]] \
    || { log "ERROR: fcitx5 D-Bus 未连通，见 logs/dbus.log 和 logs/fcitx5.log；可选 xim/local 模式"; exit 1; }
elif [ "$BROWSER_INPUT_MODE" == xim ]; then
  # GTK4 没有 XIM 模块；Chrome 必须强制 GTK3/X11，不能用 fcitx GTK 模块。
  export GTK_IM_MODULE=xim XMODIFIERS=@im=fcitx
  log "fcitx5 XIM (no dbus)"
  HOME="$BROWSER_HOME" launch fcitx5 --disable=dbus,wayland,waylandim \
    >"$STACK/logs/fcitx5.log" 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/fcitx5.pid"
  for attempt in {1..30}; do
    xprop -root XIM_SERVERS 2>/dev/null | grep -q '@server=fcitx' && break
    sleep 0.2
  done
  xprop -root XIM_SERVERS 2>/dev/null | grep -q '@server=fcitx' \
    || log "WARN: fcitx5 未注册 XIM；见 logs/fcitx5.log，可用 noVNC 本地拓展"
fi

log "chrome"
HOME="$BROWSER_HOME" LD_PRELOAD="$BROWSER_PRELOAD" launch google-chrome-stable \
  --user-data-dir="$STACK/chrome-profile" --no-first-run \
  --disable-dev-shm-usage --no-sandbox --disable-gpu --ozone-platform=x11 --gtk-version=3 \
  --window-size="${SCREEN_SIZE%x*},${SCREEN_SIZE#*x}" \
  "$BROWSER_START_URL" >"$STACK/logs/chrome.log" 2>&1
echo "$LAUNCH_PID" > "$STACK/run/chrome.pid"; sleep 3

VNC_AUTH=(-SecurityTypes None)
if [ -n "${VNC_PASSWORD:-}" ]; then
  printf '%s\n' "$VNC_PASSWORD" | vncpasswd -f > "$STACK/run/vncpasswd" 2>/dev/null
  chmod 600 "$STACK/run/vncpasswd"
  VNC_AUTH=(-SecurityTypes VncAuth -rfbauth "$STACK/run/vncpasswd")
fi
ulimit -n 4096
log "TigerVNC $VNC_PORT"
HOME="$BROWSER_HOME" launch X0tigervnc -display ":$DISPLAY_NUM" -rfbport "$VNC_PORT" \
  -localhost "${VNC_AUTH[@]}" -AcceptCutText -SendCutText \
  >"$STACK/logs/vnc.log" 2>&1
echo "$LAUNCH_PID" > "$STACK/run/vnc.pid"; sleep 1

log "noVNC $NOVNC_PORT"
PYTHONPATH="$STACK/websockify" launch python3 -m websockify \
  --web "$STACK/novnc" "127.0.0.1:$NOVNC_PORT" "127.0.0.1:$VNC_PORT" \
  >"$STACK/logs/websockify.log" 2>&1
echo "$LAUNCH_PID" > "$STACK/run/websockify.pid"

log "caddy $WEB_PORT"
HOME="$STACK" XDG_DATA_HOME="$STACK/caddy-data" XDG_CONFIG_HOME="$STACK/caddy-config" \
  launch "$BIN/caddy" run --config "$STACK/Caddyfile" --adapter caddyfile \
  >>"$STACK/logs/caddy.log" 2>&1
echo "$LAUNCH_PID" > "$STACK/run/caddy.pid"

if [ -n "${AGENT_ENDPOINT:-}" ] && [ -n "${AGENT_TOKEN:-}" ] && [ -x "$STACK/komari-agent" ]; then
  log "komari-agent loop"
  launch bash -c 'while true; do /root/altare-stack/komari-agent -e "$1" -t "$2" --cgroup-cpu >>/root/altare-stack/logs/agent.log 2>&1; sleep 10; done' \
    _ "$AGENT_ENDPOINT" "$AGENT_TOKEN" >/dev/null 2>&1
  echo "$LAUNCH_PID" > "$STACK/run/agent.pid"
fi
for attempt in {1..30}; do
  ss -H -ltn "sport = :$WEB_PORT" | grep -q . && break
  sleep 0.2
done
ss -H -ltn "sport = :$WEB_PORT" | grep -q . \
  || { log "ERROR: Caddy 未监听 WEB_PORT，见 logs/caddy.log"; exit 1; }
for name in komari ttyd xvfb chrome vnc websockify caddy; do
  pidfile="$STACK/run/$name.pid"
  [ -f "$pidfile" ] || continue
  kill -0 "$(cat "$pidfile")" 2>/dev/null \
    || { log "ERROR: $name 已退出，见 logs/$name.log"; exit 1; }
done
log "done; /vnc.html?v=12：Ctrl+Space 云端拼音，『中文输入』提供本地拓展"
