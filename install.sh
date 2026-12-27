#!/bin/bash
# ============================================================
# Altare Sandbox 全家桶安装：Komari 面板 + ttyd + Xvfb/Chrome 远程浏览器
# 适用：Altare Sandbox（Debian 13，root，SSH）。固定模板，不要改；
# 自定义项都在 /root/.env。重复运行安全（已装部分跳过）。
# ============================================================
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive
BASE="$(cd "$(dirname "$0")" && pwd)"
STACK=/root/altare-stack
BIN="$STACK/bin"
mkdir -p "$BIN" "$STACK"/{logs,run,data,home}
log() { echo "[install] $*"; }

[ -f "$BASE/.env" ] || { log "ERROR: 缺 $BASE/.env，先复制 .env.example 填写"; exit 1; }

# ---------- 1. apt 系统包（root 正常安装，重启保留）----------
log "apt update + install"
apt-get update -qq
apt-get install -y -qq \
  procps curl wget git unzip python3 ca-certificates iproute2 psmisc \
  xvfb tigervnc-scraping-server tigervnc-common x11-utils xkb-data dbus \
  fcitx5 fcitx5-chinese-addons fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 \
  fonts-noto-cjk fonts-noto-color-emoji shared-mime-info adwaita-icon-theme \
  >/dev/null
log "apt done"

# ---------- 2. Komari 面板 + ttyd（GHCR 镜像层提取静态二进制）----------
fetch_layer_bin() {
  [ -x "$BIN/$3" ] && return 0
  log "downloading $3"
  local token
  token=$(curl -s "https://ghcr.io/token?service=ghcr.io&scope=repository:zv201413/komari_ttyd:pull" \
    | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
  curl -fsL -H "Authorization: Bearer $token" \
    "https://ghcr.io/v2/zv201413/komari_ttyd/blobs/sha256:$1" \
    | tar -xzf - -C "$BIN" --strip-components=3 "$2" 2>/dev/null
  mv "$BIN/$(basename "$2")" "$BIN/$3" 2>/dev/null
  chmod +x "$BIN/$3"
}
fetch_layer_bin e8138d4ebbde33013f22e207ce4499f2499e9fe541f9c1d12818655d0971f771 usr/local/bin/komari komari
fetch_layer_bin 9fe108a94aafe12b34adb0ca7979e7e941182c2f018622fa2596fbe357113b6f usr/local/bin/ttyd ttyd

# ---------- 3. Caddy（单 web 端口按域名分流）----------
if [ ! -x "$BIN/caddy" ]; then
  log "downloading caddy"
  curl -fsL https://github.com/caddyserver/caddy/releases/download/v2.11.9/caddy_2.11.9_linux_amd64.tar.gz \
    | tar -xzf - -C "$BIN" caddy
  chmod +x "$BIN/caddy"
fi

# ---------- 4. Komari 探针（钉正式版 v1.5.0，勿钉 Snapshot）----------
if [ ! -x "$STACK/komari-agent" ]; then
  log "downloading komari-agent v1.5.0"
  curl -fsL --retry 3 -o "$STACK/komari-agent" \
    "https://github.com/zv201413/komari-agent_new/releases/download/v1.5.0/komari-agent-linux-amd64" \
    && chmod +x "$STACK/komari-agent" \
    || { rm -f "$STACK/komari-agent"; log "WARN: 探针下载失败"; }
fi

# ---------- 5. Google Chrome（官方 .deb，apt 正常安装）----------
if ! command -v google-chrome-stable >/dev/null 2>&1; then
  log "installing google-chrome"
  curl -fsL --retry 3 -o /tmp/google-chrome.deb \
    "https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb"
  apt-get install -y -qq /tmp/google-chrome.deb >/dev/null
fi

# ---------- 6. noVNC + websockify ----------
if [ ! -f "$STACK/novnc/vnc.html" ]; then
  log "downloading noVNC"
  mkdir -p "$STACK/novnc"
  curl -fsL --retry 3 https://github.com/novnc/noVNC/archive/refs/heads/master.tar.gz \
    | tar -xzf - -C "$STACK/novnc" --strip-components=1
fi
if [ ! -f "$STACK/websockify/websockify/__init__.py" ]; then
  log "downloading websockify"
  mkdir -p "$STACK/websockify"
  curl -fsL --retry 3 https://github.com/novnc/websockify/archive/refs/heads/master.tar.gz \
    | tar -xzf - -C "$STACK/websockify" --strip-components=1
fi

# ---------- 7. noVNC 一步粘贴补丁 ?v=10 ----------
if [ -f "$BASE/patch-novnc.py" ]; then
  log "patching noVNC one-step paste (?v=10)"
  python3 "$BASE/patch-novnc.py" "$STACK/novnc" \
    || log "WARN: noVNC 补丁未应用"
fi

# ---------- 8. fcitx5 拼音配置（Ctrl+Space）----------
mkdir -p "$STACK/home/.config/fcitx5"
cat > "$STACK/home/.config/fcitx5/profile" <<'EOF'
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=pinyin
Layout=

[GroupOrder]
0=Default
EOF
cat > "$STACK/home/.config/fcitx5/config" <<'EOF'
[Hotkey]
TriggerKeys=Control+space

[Behavior]
ShareInputState=All
EOF
fc-cache -f >/dev/null 2>&1 || true
# 自启钩子：平台 ./.sandbox/start.sh 不会拉起服务，挂 login shell
WP=$(grep -E "^WEB_PORT=" /root/.env 2>/dev/null | cut -d= -f2); WP=${WP:-30508}
if ! grep -q "altare-stack autostart" /root/.bash_profile 2>/dev/null; then
  cat >> /root/.bash_profile <<EOF2

# altare-stack autostart
if ! ss -tln 2>/dev/null | grep -q ":$WP "; then
  nohup bash /root/start.sh >>/root/altare-stack/logs/autostart.log 2>&1 &
fi
EOF2
  log "autostart hook written to /root/.bash_profile (port $WP)"
fi
log "install done"
