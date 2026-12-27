# Altare Sandbox 全家桶：Komari 面板 + ttyd + Chrome 远程浏览器

在 Altare **Sandbox（Debian 13，root + SSH）** 上一次装好：

| 服务 | 地址 |
|---|---|
| Komari 面板 | `https://你的前缀-komari.go.altare.global` |
| ttyd 网页终端 | `https://你的前缀-ttyd.go.altare.global` |
| 远程浏览器（Xvfb+Chrome+noVNC，fcitx5 拼音、一步粘贴） | `https://你的前缀-browser.go.altare.global/vnc.html?v=10` |

Sandbox 有 root，全部 apt 正常安装，不用用户态解包。原理见 [docs/原理.md](docs/原理.md)。

## 设计：环境变量在容器内 .env，启动命令/sh 固定模板

分工只有两部分，不要混：

| 部分 | 放在哪 | 谁改 |
|---|---|---|
| **环境变量**（域名、web 端口、密码、探针 token、分辨率） | 容器内 **`/root/.env`** 文件保存，启动脚本 `source` 它读取 | ✅ **用户自定义，只改这个** |
| **启动命令 + sh 脚本**（`install.sh`/`start.sh`/`patch-novnc.py`、自启一行） | 容器内 `/root/` 与 `.sandbox/start.sh` | ❌ **固定模板，原样用，不要动** |

改配置 = 改 `/root/.env` 后重跑 `bash /root/start.sh`（或重启）；
不要把密码/token 写进启动命令或 sh 脚本，也不要在控制台变量页填这些
（变量页不是本教程的配置入口，`.env` 文件才是）。

## 步骤

### 1. 建 Sandbox、绑端口域名
1. Altare 新建 **Sandbox → Debian 13**，资源建议 4 GiB / 15 GiB 起步。
   SSH 选团队密钥（或设 root 密码），记下 SSH 主机与端口。
2. 控制台 **Network** 页：主端口是 SSH 占用的；从团队池再分配一个端口给本 app，
   把它映射到内部 **8080**（即 `.env` 的 `WEB_PORT`；若控制台是内部端口直映射，
   就把 `WEB_PORT` 改成分配到的那个端口）。
3. **Network → Domains** 添加三个 HTTPS 域名，全部指向这个 web 分配端口：
   `你的前缀-komari`、`你的前缀-ttyd`、`你的前缀-browser`。

### 2. 填 .env、上传
把 `.env.example` 复制为 `.env` 填好（等号两边不加空格、值不加引号、
密码不含特殊字符；探针两项可先留空）。SSH 上传到 `/root/`：
`.env`、`install.sh`、`start.sh`、`patch-novnc.py`，并 `chmod 600 /root/.env`。

### 3. 安装并启动
```bash
ssh root@你的主机 -p SSH端口
bash /root/install.sh   # apt 装 Xvfb/TigerVNC/fcitx5/字体/Chrome 等，几分钟
bash /root/start.sh     # 拉起面板/ttyd/浏览器/Caddy/探针loop
```

### 4. 自启
控制台启动命令固定为 `./.sandbox/start.sh`。把下面一行写进该文件
（位置以你控制台/文件管理器里看到的 `.sandbox/start.sh` 为准）：
```bash
#!/bin/bash
bash /root/start.sh
```
> ⚠️ 自启需重启一次验证：重启后 SSH 进来 `ps aux | grep -E 'komari|chrome|caddy'`
> 确认服务都在。未验证前不要假设重启自动恢复。

### 5. 验证清单
- [ ] 面板域名打开，用 `.env` 管理员账号登录。
- [ ] ttyd 域名 Basic Auth 后看到 shell。
- [ ] 浏览器域名带 **`?v=10`** 打开，输 VNC 密码看到 Chrome，中文/emoji 不乱码。
- [ ] 点远程输入框 `Ctrl+Space` 切拼音，打 `nihao` 上屏「你好」。
- [ ] 本地复制中文+长英文链接，点远程输入框 `Ctrl+V`，约 0.7 秒整段完整出现
      （以你自己浏览器实测为准）。
- [ ] 面板建节点后把 endpoint/token 填回 `.env`，重跑 `bash /root/start.sh`，
      节点上线；探针自更新 exit 42 会被 loop 自动拉起。

## 注意
- 不要关远程 Chrome：裸 X 无启动器，关了黑屏，SSH/ttyd 重跑 `bash /root/start.sh`。
- 日志在 `/root/altare-stack/logs/`。
- 截图/贴日志前打码 token 与密码。

## 文件
| 文件 | 要改吗 |
|---|---|
| `.env.example` | ✅ 复制为 `.env` 只改这个 |
| `install.sh` / `start.sh` / `patch-novnc.py` | ❌ 固定模板 |
| `docs/原理.md` | — |
