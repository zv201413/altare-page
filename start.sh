#!/bin/bash
# ============================================================
# Altare Sandbox 全家桶启动脚本（固定模板，不要改；自定义在 /root/.env）
# 面板 25774 / ttyd 7681 / noVNC 6080 / VNC 5900 只监听 127.0.0.1；
# Caddy 监听 .env 的 WEB_PORT，按 X-Forwarded-Host 分流三域名。
# 重复运行先停旧进程。探针带 relaunch loop（自更新 exit 42 自动拉起）。
# ============================================================
set -uo pipefail
export HOME=/root
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/root/altare-stack/run/xdg}"
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
BASE="$(cd "$(dirname "$0")" && pwd)"
STACK=/root/altare-stack
BIN="$STACK/bin"
mkdir -p "$STACK"/{logs,run,data,home} "$XDG_RUNTIME_DIR"
chmod 700 "$XDG_RUNTIME_DIR"
log() { echo "[start] $*"; }

[ -f "$BASE/.env" ] || { log "ERROR: 缺 $BASE/.env"; exit 1; }
set -a; . "$BASE/.env"; set +a
WEB_PORT="${WEB_PORT:-8080}"
PANEL_USER="${PANEL_USER:-admin}"; TTYD_USER="${TTYD_USER:-admin}"
BROWSER_START_URL="${BROWSER_START_URL:-https://example.com}"
SCREEN_SIZE="${SCREEN_SIZE:-1280x720}"
KOMARI_PORT=25774; TTYD_PORT=7681; NOVNC_PORT=6080; VNC_PORT=5900; DISPLAY_NUM=99

[ -x "$BIN/komari" ] && command -v google-chrome-stable >/dev/null 2>&1 \
  || bash "$BASE/install.sh"

for f in "$STACK"/run/*.pid; do
  [ -f "$f" ] && kill "$(cat "$f")" 2>/dev/null; rm -f "$f"
done
sleep 1
rm -f "/tmp/.X${DISPLAY_NUM}-lock" "/tmp/.X11-unix/X${DISPLAY_NUM}"

cat > "$STACK/Caddyfile" <<EOF
{
	auto_https off
	admin off
}
:$WEB_PORT {
	@komari header X-Forwarded-Host ${KOMARI_HOST:-}
	handle @komari {
		reverse_proxy 127.0.0.1:$KOMARI_PORT {
			header_up X-Real-IP {http.request.header.X-Forwarded-For}
			header_up Host {http.request.header.X-Forwarded-Host}
		}
	}
	@ttyd header X-Forwarded-Host ${TTYD_HOST:-}
	handle @ttyd {
		reverse_proxy 127.0.0.1:$TTYD_PORT
	}
	@browser header X-Forwarded-Host ${BROWSER_HOST:-}
	handle @browser {
		reverse_proxy 127.0.0.1:$NOVNC_PORT
	}
	handle {
		respond "not found" 404
	}
}
EOF

if [ -n "${PANEL_PASSWORD:-}" ]; then
  log "komari panel $KOMARI_PORT"
  USER_PWD="$PANEL_USER:$PANEL_PASSWORD" KOMARI_DB_FILE="$STACK/data/komari.db" \
  KOMARI_ENABLE_CLOUDFLARED=false \
    nohup "$BIN/komari" server -l "127.0.0.1:$KOMARI_PORT" >>"$STACK/logs/komari.log" 2>&1 &
  echo $! > "$STACK/run/komari.pid"
fi
if [ -n "${TTYD_PASSWORD:-}" ]; then
  log "ttyd $TTYD_PORT"
  nohup "$BIN/ttyd" -c "$TTYD_USER:$TTYD_PASSWORD" -p "$TTYD_PORT" -i 127.0.0.1 -W bash \
    >>"$STACK/logs/ttyd.log" 2>&1 &
  echo $! > "$STACK/run/ttyd.pid"
fi

export DISPLAY=":$DISPLAY_NUM" LANG="${LANG:-C.UTF-8}"
export GTK_IM_MODULE=xim QT_IM_MODULE=fcitx SDL_IM_MODULE=fcitx XMODIFIERS=@im=fcitx
BROWSER_HOME="$STACK/home"; mkdir -p "$BROWSER_HOME" "$STACK/chrome-profile"

log "Xvfb :$DISPLAY_NUM"
nohup Xvfb ":$DISPLAY_NUM" -screen 0 "${SCREEN_SIZE}x24" -nolisten tcp \
  >"$STACK/logs/xvfb.log" 2>&1 &
echo $! > "$STACK/run/xvfb.pid"; sleep 2

# Sandbox 是 proot 假 root：dbus EXTERNAL 认证 uid 对不上会拒绝连接，
# fcitx5 因此起不来。用匿名认证的会话总线配置绕过（仅本机 socket）。
cat > "$STACK/run/session.conf" <<EOF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
 <type>session</type>
 <listen>unix:path=$STACK/run/bus</listen>
 <auth>ANONYMOUS</auth>
 <allow_anonymous/>
 <policy context="default"><allow user="*"/><allow eavesdrop="true"/><allow own="*"/><allow send_requested_reply="true" send_type="method_return"/><allow send_requested_reply="true" send_type="error"/><allow send_destination="*"/><allow receive_type="method_call"/><allow receive_type="method_return"/><allow receive_type="error"/><allow receive_type="signal"/></policy>
 <includedir>/usr/share/dbus-1/session.d</includedir>
 <servicedir>/usr/share/dbus-1/services</servicedir>
</busconfig>
EOF
rm -f "$STACK/run/bus"
HOME="$BROWSER_HOME" dbus-daemon --config-file="$STACK/run/session.conf" --fork \
  --print-pid=1 > "$STACK/run/dbus.pid" 2>/dev/null || true
export DBUS_SESSION_BUS_ADDRESS="unix:path=$STACK/run/bus"
# 不要用 fcitx5 -d：proot 假 root 下 dbus addon 连接失败时守护进程会退出；
# 前台 nohup 能正常加载 pinyin/xim（dbus addon 失败不影响 XIM 输入）。
HOME="$BROWSER_HOME" nohup fcitx5 --disable=dbus,wayland,waylandim \
  >"$STACK/logs/fcitx5.log" 2>&1 &
echo $! > "$STACK/run/fcitx5.pid"
sleep 1

log "chrome"
HOME="$BROWSER_HOME" nohup google-chrome-stable \
  --user-data-dir="$STACK/chrome-profile" --no-first-run \
  --disable-dev-shm-usage --no-sandbox --disable-gpu \
  --window-size="${SCREEN_SIZE%x*},${SCREEN_SIZE#*x}" \
  "$BROWSER_START_URL" >"$STACK/logs/chrome.log" 2>&1 &
echo $! > "$STACK/run/chrome.pid"; sleep 3

if [ -n "${VNC_PASSWORD:-}" ]; then
  printf '%s\n' "$VNC_PASSWORD" | vncpasswd -f > "$STACK/run/vncpasswd" 2>/dev/null
  chmod 600 "$STACK/run/vncpasswd"
fi
ulimit -n 4096
log "TigerVNC $VNC_PORT"
HOME="$BROWSER_HOME" nohup X0tigervnc -display ":$DISPLAY_NUM" -rfbport "$VNC_PORT" \
  -localhost -rfbauth "$STACK/run/vncpasswd" -AcceptCutText -SendCutText \
  >"$STACK/logs/vnc.log" 2>&1 &
echo $! > "$STACK/run/vnc.pid"; sleep 1

log "noVNC $NOVNC_PORT"
PYTHONPATH="$STACK/websockify" nohup python3 -m websockify \
  --web "$STACK/novnc" "127.0.0.1:$NOVNC_PORT" "localhost:$VNC_PORT" \
  >"$STACK/logs/websockify.log" 2>&1 &
echo $! > "$STACK/run/websockify.pid"

log "caddy $WEB_PORT"
HOME="$STACK" XDG_DATA_HOME="$STACK/caddy-data" XDG_CONFIG_HOME="$STACK/caddy-config" \
  nohup "$BIN/caddy" run --config "$STACK/Caddyfile" --adapter caddyfile \
  >>"$STACK/logs/caddy.log" 2>&1 &
echo $! > "$STACK/run/caddy.pid"

if [ -n "${AGENT_ENDPOINT:-}" ] && [ -n "${AGENT_TOKEN:-}" ]; then
  log "komari-agent loop"
  nohup bash -c 'while true; do /root/altare-stack/komari-agent -e "$1" -t "$2" --cgroup-cpu >>/root/altare-stack/logs/agent.log 2>&1; sleep 10; done' \
    _ "$AGENT_ENDPOINT" "$AGENT_TOKEN" >/dev/null 2>&1 &
  echo $! > "$STACK/run/agent.pid"
fi
log "done"
