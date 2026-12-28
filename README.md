# Altare Sandbox 全家桶：Komari 面板 + ttyd + Chrome 远程浏览器

在 Altare **Sandbox（Debian 13，proot 假 root + SSH）** 上一次装好：

| 服务 | 地址 |
|---|---|
| Komari 面板 | `https://你的前缀-komari.go.altare.global` |
| ttyd 网页终端 | `https://你的前缀-ttyd.go.altare.global` |
| 远程浏览器（Xvfb+Chrome+noVNC，云端 fcitx5 拼音 + 本地输入法拓展、一步粘贴） | `https://你的前缀-browser.go.altare.global/vnc.html?v=12` |

Sandbox 使用 proot：SSH 显示 root，真实进程属于主机 container 用户；apt 可以安装，但没有真 root 权限、systemd、Docker 或内核模块。重启保留 `/root` 和 `/home`。
配置生成器：<https://zv201413.github.io/altare-page/>（Sandbox 版；Generic 版在 /generic.html）。填表生成 .env 和启动命令，复制粘贴即可。

## 设计：环境变量在容器内 .env，启动命令/sh 固定模板

| 部分 | 放在哪 | 谁改 |
|---|---|---|
| **环境变量**（域名、web 端口、密码、探针 token、分辨率） | 容器内 **`/root/.env`** 文件保存，启动脚本 `source` 它读取 | ✅ **用户自定义，只改这个** |
| **启动命令 + sh 脚本**（`install.sh`/`start.sh`/`patch-novnc.py`、自启一行） | 容器内 `/root/` | ❌ **固定模板，原样用，不要动** |

改配置 = 改 `/root/.env` 后重跑 `bash /root/start.sh`（或重启）。
不要把密码/token 写进启动命令或 sh 脚本，也不要在控制台变量页填这些。

## 文件上传到哪里（先看这张表）

全部传到容器 **`/root/` 目录**，不要建子文件夹：

| 文件 | 上传到 | 说明 |
|---|---|---|
| `.env` | `/root/.env` | 仓库 `.env` 为空白，先用生成器填好复制，或从 `.env.example` 复制配置 |
| `install.sh` | `/root/install.sh` | 固定模板 |
| `start.sh` | `/root/start.sh` | 固定模板 |
| `patch-novnc.py` | `/root/patch-novnc.py` | 固定模板 |

两种上传方式任选：

**方式 A：控制台文件管理器**
1. 打开 Altare 控制台 → 你的 Sandbox → 左侧 **Files / 文件管理器**。
2. 文件管理器顶层显示的就是容器根文件系统（能看到 boot、etc、home、root、usr、var 等文件夹）。
   点开其中的 **`root`** 文件夹——这就是容器内的 `/root`（主机路径 `/home/container/rootfs/root`，容器路径 `/root`）。
3. 点 **Upload / 上传**，把上面 4 个文件拖进这个 `root` 文件夹。
   传完应能看到 `.env`、`install.sh`、`start.sh`、`patch-novnc.py`。

**方式 B：SSH 命令行（scp）**
```bash
scp -P SSH端口 .env install.sh start.sh patch-novnc.py root@你的主机:/root/
```

## 步骤

### 1. 建 Sandbox
1. Altare 控制台新建应用 → **Sandbox → Debian 13**，资源建议 4 GiB 内存 / 15 GiB 磁盘起步。
2. SSH 选团队密钥（没有就先添加你的公钥）或设 root 密码。记下 SSH 主机和端口，例如 `ssh root@nl-ams05.altare.global -p 30287`。
3. 创建后启动它，SSH 能连上再继续。

### SSH 密钥与连接
1. 本机生成密钥（已有可跳过）：`ssh-keygen -t ed25519`
2. 控制台团队设置 → SSH Keys → 添加，粘贴公钥内容（`cat ~/.ssh/id_ed25519.pub`）
3. 创建 Sandbox 时勾选这把团队密钥（或设 root 密码，二选一）
4. 连接：`ssh root@<主机> -p <主端口>`，主机和主端口在控制台概览/Network 页看
   例如 `ssh root@nl-ams05.altare.global -p 30287`
5. ⚠ 密钥改动重启后生效；密码登录输错 10 次会封 IP，优先用密钥
6. 不用 SSH 也行：控制台 Console 就是 root shell，效果一样

### 2. 开 web 端口（SSH 端口不能共用）
主端口已被 SSH 占用，web 服务要再开一个端口：
1. 控制台 → Sandbox → **Network / Réseau** 页。
2. 点 **Nouvelle allocation / 新增分配**：先从团队池分配一个端口名额给本 app（团队池有名额时免费；没有名额要花 bolts 买，页面会标价）。
3. 分配成功会得到一个新端口号（例如 29367）。**记下它**，后面填进 `.env` 的 `WEB_PORT`。
   注意：分配是直映射同号，容器内 Caddy 就监听这个号，不要填 8080。
4. **新增 web 端口后 Power Restart 一次**，边缘映射才生效；运行中直接添加可能一直 502。端口示例不是固定值，SSH 主端口也会随地区变化。

### 3. 绑三个域名
域名额共 **5 个**：SSH 子域名占 1 个，下面用 3 个，**预留 1 个不要填满**。
1. Network 页 → **Ajouter un domaine / 添加域名**。
2. 依次添加三个，类型选 **HTTPS 反向代理**，全部指向第 2 步的新 web 端口：
   - `你的前缀-komari`（面板）
   - `你的前缀-ttyd`（终端）
   - `你的前缀-browser`（浏览器）
3. 添加后状态应为 Actif。记下三个完整域名，后面填进 `.env`，两边必须一致：
   控制台绑定让外部能进来，`.env` 里的域名让 Caddy 知道转给哪个服务。

### 4. 填 .env 并上传文件
1. 打开配置生成器 <https://zv201413.github.io/altare-page/>，填：web 端口（第 2 步的号）、三个域名、密码（可点随机生成）、探针（可先留空）。
2. 复制生成的 `.env` 内容，保存为本地 `.env` 文件。
   （不用生成器也可以：把仓库 `.env.example` 复制为 `.env` 手填。等号两边不加空格、值不加引号、密码不含特殊字符。）
3. 按上面「文件上传到哪里」把 `.env`、`install.sh`、`start.sh`、`patch-novnc.py` 传到 `/root/`。
4. SSH 进去确认文件都在并锁权限：
```bash
ssh root@你的主机 -p SSH端口
ls -la /root/
chmod 600 /root/.env
```
`ls` 应看到 `.env install.sh start.sh patch-novnc.py` 四个文件。

### 5. 安装并启动
```bash
bash /root/install.sh   # apt 装 Xvfb/TigerVNC/fcitx5/字体/Chrome 等，几分钟
bash /root/start.sh     # 拉起面板/ttyd/浏览器/Caddy/探针loop
```
看到 `[start] done` 表示 Caddy 已监听且主要服务进程仍在运行；随后按验证清单检查实际功能。日志在 `/root/altare-stack/logs/`。

### install.sh 到底装了什么
全部由 install.sh 自动完成，用户不用手动装：
1. **apt 系统包**：Xvfb、TigerVNC、fcitx5+拼音、Noto CJK/emoji 字体、python3 等（proot 中可安装，重启保留）
2. **Komari 面板 + ttyd**：从 GHCR 镜像 zv201413/komari_ttyd 的层里提取静态二进制（Sandbox 没 Docker，所以拆镜像取文件）
3. **Caddy**：官方 release 二进制，单 web 端口按域名分流三服务
4. **Komari 探针**：komari-agent_new 正式版 v1.5.0
5. **Google Chrome**：官方 .deb 用 apt 安装
6. **noVNC + websockify**：GitHub 源码包，noVNC 固定 1.6.0，再用 patch-novnc.py 打 UTF-8 粘贴和本地输入法补丁
7. **locale + proot 凭据修复 + fcitx5 配置 + 自启钩子**：生成 zh_CN.UTF-8；Ctrl+Space 云端拼音；.bash_profile 登录自启

start.sh 则按 .env 拉起：面板 25774、ttyd 7681、Xvfb:99、Chrome、TigerVNC 5900、noVNC 6080、Caddy 监听 WEB_PORT、探针 loop。

### 6. 自启（install.sh 自动挂好）
实测：控制台 Startup 的 `./.sandbox/start.sh` 重启后**不会**拉起服务。
install.sh 已自动把自启钩子写进 `/root/.bash_profile`（login shell 时若 WEB 端口未监听，
后台执行 `bash /root/start.sh`），用户不用手动改。钩子端口自动取 .env 的 WEB_PORT。
这属于**登录触发恢复**：Power Restart 后需要出现一次 login shell（SSH 登录或平台启动登录 shell）才会运行钩子；不能承诺无人登录时自动启动。重启后 SSH 登录，再检查域名。修改 `.env` 的 WEB_PORT 无需重装钩子；多次安装会替换旧钩子，保留其他登录配置。

### 7. 验证清单
- [ ] 面板域名打开；首次按面板安装引导初始化管理员，已有账号直接登录（`.env` 不会重置已有账号）。
- [ ] ttyd 域名 Basic Auth 后看到 shell。
- [ ] 浏览器域名带 **`?v=12`** 打开，输 VNC 密码看到 Chrome，中文/emoji 不乱码。
- [ ] 默认 `BROWSER_INPUT_MODE=cloud`：点远程 Chrome 输入框，`Ctrl+Space` 或右下「云端拼音切换」切拼音，打 `nihao`、空格选词，上屏「你好」。
- [ ] 本地拓展：点远程输入框后，打开 noVNC 右下「中文输入（本地拓展）」，用本机输入法输入中文，选词完成后 Enter 或点发送；Shift+Enter 换行。
- [ ] 本地复制中文+长英文链接，点远程输入框 `Ctrl+V`，完整上屏；连续粘贴按顺序发送（以你自己浏览器实测为准）。
- [ ] 面板建节点后把 endpoint/token 填回 `/root/.env`，重跑 `bash /root/start.sh`，节点上线；探针自更新 exit 42 会被 loop 自动拉起。

## 注意
- 不要关远程 Chrome：裸 X 无启动器，关了黑屏，SSH/ttyd 重跑 `bash /root/start.sh`。
- 域名打开 502：新加的 web 端口分配在运行中添加时边缘映射不生效，**Power Restart 一次**后域名才通（实测）。重启前先按第 6 步挂好自启，重启后 SSH 登录触发服务恢复。
- 截图/贴日志前打码 token 与密码。


## 中文输入的配置与排查

默认使用云端 fcitx5，访客只需 noVNC，无需在本机安装输入法插件。Sandbox 的 D-Bus EXTERNAL 认证可能遇到真实 uid 与 proot uid 不一致，fcitx5 因而退出；禁用 dbus 后 fcitx GTK 模块也不能工作。安装器生成 `zh_CN.UTF-8` 并编译一个仅用于 D-Bus/GIO/fcitx 身份查询的小型修复库，认证发送 `/proc/self/status` 中的真实 uid/gid，应用其他代码仍使用 proot 原身份；启动器建立本地会话总线，默认启用完整 fcitx5 和 GTK 输入模块。只修 uid 不够：GDBus 还会因假 gid 在发送 SCM_CREDENTIALS 时返回 EPERM。Chrome 使用 GTK3/X11。

若某地区仍无法上屏，先检查 locale、输入法分组和会话日志，不能只看 fcitx5 进程在：

```bash
locale -a | grep -i zh_CN
DISPLAY=:99 xprop -root XIM_SERVERS
cat /root/altare-stack/home/.config/fcitx5/profile
tail -80 /root/altare-stack/logs/fcitx5.log
```

profile 应有 `pinyin`，云端默认模式使用修复后的 D-Bus + GTK。确认日志中 dbus 和 dbusfrontend 已加载，重跑 `bash /root/start.sh` 再试 Ctrl+Space。首次加载词库/字体可能较慢，等候选框出现后再选词。最后必须验证候选框和中文上屏，进程在不等于输入可用。

需要尝试无 D-Bus 云端备用路径时，设置 `BROWSER_INPUT_MODE=xim` 后重启脚本；此时使用 `fcitx5 --disable=dbus,wayland,waylandim`、`GTK_IM_MODULE=xim`、`XMODIFIERS=@im=fcitx` 和 Chrome GTK3/X11，`XIM_SERVERS` 应有 `@server=fcitx`。GTK4 不提供 XIM；这个模式的适配性需要单独实测。

本地输入法面板是独立拓展；本机没有中文输入法时，也可把已复制的中文贴入面板再发送。仅需本地模式时在 `.env` 设置 `BROWSER_INPUT_MODE=local`，然后重跑 start.sh。noVNC 原有剪贴板面板和远程右键粘贴保留。`?v=12` 修复了旧 V10 的 `window.UI` 模块引用错误，通知远程剪贴板后发送 Ctrl+V，并等待远程 Request/Provide 完成；旧版本右键粘贴可用不代表本地 Ctrl+V 可用。

## 升级与运行数据

上传新的 `install.sh`、`start.sh`、`patch-novnc.py` 覆盖 `/root/` 的固定模板，保留原 `/root/.env`，然后执行安装和启动命令。旧 `.env` 没有 `BROWSER_INPUT_MODE` 时默认 cloud。旧模板误用 `KOMARI_DB_FILE` 时数据库可能落在 `/root/data`；新启动器仅在新路径无数据库时复制迁移，并使用面板的 `--database` 参数明确指定位置，保留原文件。

**不要删除 `/root/altare-stack`。** 面板数据库和节点在 `data/`，Chrome profile、运行日志也在其中。脚本重启只清理进程、X socket 和 Chrome 的三个 Singleton 锁；升级不会清空面板或浏览器数据。

## 文件
| 文件 | 要改吗 |
|---|---|
| `.env.example` | ✅ 复制为 `.env` 只改这个（或用生成器） |
| `index.html` | 配置生成器页面，GitHub Pages 部署 |
| `install.sh` / `start.sh` / `patch-novnc.py` | ❌ 固定模板 |
