# Altare Sandbox 全家桶：Komari 面板 + ttyd + Chrome 远程浏览器

在 Altare **Sandbox（Debian 13，root + SSH）** 上一次装好：

| 服务 | 地址 |
|---|---|
| Komari 面板 | `https://你的前缀-komari.go.altare.global` |
| ttyd 网页终端 | `https://你的前缀-ttyd.go.altare.global` |
| 远程浏览器（Xvfb+Chrome+noVNC，fcitx5 拼音、一步粘贴） | `https://你的前缀-browser.go.altare.global/vnc.html?v=10` |

Sandbox 有 root，全部 apt 正常安装，不用用户态解包。原理见 [docs/原理.md](docs/原理.md)。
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
| `.env` | `/root/.env` | 用生成器填好复制，或把 `.env.example` 改名填好 |
| `install.sh` | `/root/install.sh` | 固定模板 |
| `start.sh` | `/root/start.sh` | 固定模板 |
| `patch-novnc.py` | `/root/patch-novnc.py` | 固定模板 |

两种上传方式任选：

**方式 A：控制台文件管理器**
1. 打开 Altare 控制台 → 你的 Sandbox → 左侧 **Files / 文件管理器**。
2. 文件管理器顶层显示的就是容器根文件系统（能看到 boot、etc、home、root、usr、var 等文件夹）。
   点开其中的 **`root`** 文件夹——这就是容器内的 `/root`（完整路径 `/rootfs/root`）。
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

### 2. 开 web 端口（SSH 端口不能共用）
主端口已被 SSH 占用，web 服务要再开一个端口：
1. 控制台 → Sandbox → **Network / Réseau** 页。
2. 点 **Nouvelle allocation / 新增分配**：先从团队池分配一个端口名额给本 app（团队池有名额时免费；没有名额要花 bolts 买，页面会标价）。
3. 分配成功会得到一个新端口号（例如 30508）。**记下它**，后面填进 `.env` 的 `WEB_PORT`。
   注意：分配是直映射同号，容器内 Caddy 就监听这个号，不要填 8080。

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
看到 `[start] done` 且各服务逐行打印，即启动完成。日志在 `/root/altare-stack/logs/`。

### 6. 自启（实测修正）
实测：控制台 Startup 显示 `./.sandbox/start.sh`，但重启后服务**不会**自动起来——
平台入口只在 proot 里开一个 login shell，那个路径相对宿主目录，不是 /root/.sandbox。
可靠办法是把自启挂到 login shell，在 Console/SSH 里执行：
```bash
cat >> /root/.bash_profile <<'EOF'

# altare-stack autostart
if ! ss -tln 2>/dev/null | grep -q ":30508 "; then
  nohup bash /root/start.sh >>/root/altare-stack/logs/autostart.log 2>&1 &
fi
EOF
```
把 30508 换成你的 WEB_PORT。重启后平台拉起 shell 或打开 Console 即自动启动；
端口已监听时不会重复启动。改完 Power Restart 一次验证域名能打开。

### 7. 验证清单
- [ ] 面板域名打开，用 `.env` 管理员账号登录。
- [ ] ttyd 域名 Basic Auth 后看到 shell。
- [ ] 浏览器域名带 **`?v=10`** 打开，输 VNC 密码看到 Chrome，中文/emoji 不乱码。
- [ ] 点远程输入框 `Ctrl+Space` 切拼音，打 `nihao` 上屏「你好」。
- [ ] 本地复制中文+长英文链接，点远程输入框 `Ctrl+V`，约 0.7 秒整段完整出现（以你自己浏览器实测为准）。
- [ ] 面板建节点后把 endpoint/token 填回 `/root/.env`，重跑 `bash /root/start.sh`，节点上线；探针自更新 exit 42 会被 loop 自动拉起。

## 注意
- 不要关远程 Chrome：裸 X 无启动器，关了黑屏，SSH/ttyd 重跑 `bash /root/start.sh`。
- 域名打开 502：新加的 web 端口分配在运行中添加时边缘映射不生效，**Power Restart 一次**后域名才通（实测）。重启前先按第 6 步挂好自启，重启后服务自动恢复。
- 截图/贴日志前打码 token 与密码。

## 文件
| 文件 | 要改吗 |
|---|---|
| `.env.example` | ✅ 复制为 `.env` 只改这个（或用生成器） |
| `index.html` | 配置生成器页面，GitHub Pages 部署 |
| `install.sh` / `start.sh` / `patch-novnc.py` | ❌ 固定模板 |
| `docs/原理.md` | — |
