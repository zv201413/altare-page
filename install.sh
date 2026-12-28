#!/bin/bash
# ============================================================
# Altare Sandbox 全家桶安装：Komari 面板 + ttyd + Xvfb/Chrome 远程浏览器
# 适用：Altare Sandbox（Debian 13，proot 假 root，SSH）。固定模板，不要改；
# 自定义项都在 /root/.env。重复运行安全（已装部分跳过）。
# ============================================================
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
BASE="$(cd "$(dirname "$0")" && pwd)"
STACK=/root/altare-stack
BIN="$STACK/bin"
mkdir -p "$BIN" "$STACK"/{logs,run,data,home}
log() { echo "[install] $*"; }

[ -f "$BASE/.env" ] || { log "ERROR: 缺 $BASE/.env，先复制 .env.example 填写"; exit 1; }

# ---------- 1. apt 系统包（proot 中可安装，不依赖 systemd/Docker）----------
log "apt update + install"
apt-get update -qq
apt-get install -y -qq \
  procps curl wget git unzip python3 ca-certificates iproute2 psmisc util-linux gcc libc6-dev libglib2.0-bin dbus \
  xvfb tigervnc-scraping-server tigervnc-common x11-utils xkb-data locales fontconfig \
  fcitx5 fcitx5-chinese-addons fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 libgtk-3-0 \
  fonts-noto-cjk fonts-noto-color-emoji shared-mime-info adwaita-icon-theme \
  >/dev/null
log "apt done"

# Sandbox 默认没有 zh_CN locale。只增加所需 locale，保留其他已启用项。
if ! locale -a | grep -qi '^zh_CN\.utf8$'; then
  sed -i 's/^# *\(zh_CN.UTF-8 UTF-8\)/\1/' /etc/locale.gen
  grep -q '^zh_CN.UTF-8 UTF-8' /etc/locale.gen \
    || printf '\nzh_CN.UTF-8 UTF-8\n' >> /etc/locale.gen
  locale-gen >/dev/null
fi

# proot 的 getuid/getgid 是假 root，内核 SCM_CREDENTIALS 仍要求真实值。
# 仅修正 D-Bus/GIO/fcitx 库的身份查询，其他应用代码保留原身份。
# 在本机编译，避免依赖外部预编译库；原子替换，支持重复安装。
log "building proot D-Bus credentials bridge"
cat > "$BIN/proot-dbus-credentials.c" <<'C'
#define _GNU_SOURCE
#include <unistd.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
static uid_t actual_uid(void) {
    FILE *f = fopen("/proc/self/status", "r");
    char line[256]; unsigned int uid = 0;
    if (f) { while (fgets(line, sizeof line, f)) if (sscanf(line, "Uid:\t%u", &uid) == 1) break; fclose(f); }
    return (uid_t)uid;
}
static int for_auth(void *caller) {
    Dl_info info;
    if (!dladdr(caller, &info) || !info.dli_fname) return 0;
    return strstr(info.dli_fname, "libdbus-1") || strstr(info.dli_fname, "libsystemd") || strstr(info.dli_fname, "libgio-2.0") || strstr(info.dli_fname, "libFcitx5") || strstr(info.dli_fname, "im-fcitx5") || strstr(info.dli_fname, "libdbus.so") || strstr(info.dli_fname, "libdbusfrontend.so");
}
uid_t getuid(void) {
    uid_t (*original)(void) = dlsym(RTLD_NEXT, "getuid");
    return for_auth(__builtin_return_address(0)) ? actual_uid() : original();
}
uid_t geteuid(void) {
    uid_t (*original)(void) = dlsym(RTLD_NEXT, "geteuid");
    return for_auth(__builtin_return_address(0)) ? actual_uid() : original();
}
static gid_t actual_gid(void) {
    FILE *f = fopen("/proc/self/status", "r");
    char line[256]; unsigned int gid = 0;
    if (f) { while (fgets(line, sizeof line, f)) if (sscanf(line, "Gid:\t%u", &gid) == 1) break; fclose(f); }
    return (gid_t)gid;
}
gid_t getgid(void) {
    gid_t (*original)(void) = dlsym(RTLD_NEXT, "getgid");
    return for_auth(__builtin_return_address(0)) ? actual_gid() : original();
}
gid_t getegid(void) {
    gid_t (*original)(void) = dlsym(RTLD_NEXT, "getegid");
    return for_auth(__builtin_return_address(0)) ? actual_gid() : original();
}
C
gcc -shared -fPIC -O2 -Wall -Wextra "$BIN/proot-dbus-credentials.c" \
  -o "$BIN/proot-dbus-credentials.so.tmp" -ldl
mv "$BIN/proot-dbus-credentials.so.tmp" "$BIN/proot-dbus-credentials.so"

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
  if [ "$(basename "$2")" != "$3" ]; then
    mv "$BIN/$(basename "$2")" "$BIN/$3"
  fi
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
# 固定版本，补丁不跟随 master 的内部接口漂移。只更新程序，不动运行数据。
NOVNC_VERSION=1.6.0
if [ ! -f "$STACK/novnc/vnc.html" ] \
  || [ "$(cat "$STACK/novnc/.altare-version" 2>/dev/null || true)" != "$NOVNC_VERSION" ]; then
  log "downloading noVNC v$NOVNC_VERSION"
  mkdir -p "$STACK/novnc"
  curl -fsL --retry 3 "https://github.com/novnc/noVNC/archive/refs/tags/v$NOVNC_VERSION.tar.gz" \
    | tar -xzf - -C "$STACK/novnc" --strip-components=1
  printf '%s\n' "$NOVNC_VERSION" > "$STACK/novnc/.altare-version"
fi
if [ ! -f "$STACK/websockify/websockify/__init__.py" ]; then
  log "downloading websockify"
  mkdir -p "$STACK/websockify"
  curl -fsL --retry 3 https://github.com/novnc/websockify/archive/refs/heads/master.tar.gz \
    | tar -xzf - -C "$STACK/websockify" --strip-components=1
fi

# ---------- 7. noVNC 本地中文输入 + 粘贴补丁 ?v=12 ----------
log "patching noVNC local IME and clipboard (?v=12)"
python3 "$BASE/patch-novnc.py" "$STACK/novnc"

# 云端默认使用修复凭据后的 D-Bus + GTK；XIM 是可选备用路径。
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
[Hotkey/TriggerKeys]
0=Control+space

[Behavior]
ActiveByDefault=False
ShareInputState=All
EOF
# 本地输入法作为 noVNC 拓展，不要求访客安装远程 fcitx 客户端。
fc-cache -f >/dev/null 2>&1 || true

# ---------- 8. 登录自启：每次登录读取 .env，重复安装替换自身钩子 ----------
python3 - <<'PY'
from pathlib import Path
import re

profile = Path('/root/.bash_profile')
text = profile.read_text() if profile.exists() else '[ -f /root/.bashrc ] && . /root/.bashrc\n'
text = re.sub(r'\n?# BEGIN altare-stack autostart\n.*?# END altare-stack autostart\n?', '', text, flags=re.S)
# 升级旧模板中写死端口的四行钩子，保留用户其他内容。
text = re.sub(r'\n?# altare-stack autostart\nif ! ss [^\n]*\n[ \t]*nohup bash /root/start\.sh[^\n]*\nfi\n?', '', text)
hook = '''
# BEGIN altare-stack autostart
(
  [ -f /root/.env ] && [ -f /root/start.sh ] || exit 0
  . /root/.env
  [[ ${WEB_PORT:-} =~ ^[0-9]+$ ]] || exit 0
  if ! ss -H -ltn "sport = :$WEB_PORT" 2>/dev/null | grep -q .; then
    mkdir -p /root/altare-stack/logs
    nohup bash /root/start.sh >>/root/altare-stack/logs/autostart.log 2>&1 </dev/null &
  fi
)
# END altare-stack autostart
'''
profile.write_text(text.rstrip() + '\n' + hook)
PY
log "login hook updated in /root/.bash_profile (reads WEB_PORT from .env)"
printf '12\n' > "$STACK/run/template-version"
log "install done"
