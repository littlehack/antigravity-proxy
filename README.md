# Antigravity 免 TUN 启动脚本

用本地 HTTP 代理（默认 `http://127.0.0.1:10809`）接管 Antigravity 的全部出站流量，
不再需要开 TUN / 全局路由，**启动时也不会出现任何控制台窗口**。

## 为什么只用系统代理不行

`Antigravity.exe` 不是一个进程在拉流量，实测（v2.37.0，Electron + VS Code fork）有三条独立出口：

| 出口 | 进程 | 走什么 | 谁决定代理 |
|---|---|---|---|
| 渲染进程 / webview / 扩展市场 / 更新界面 | `Antigravity.exe` (Chromium) | HTTPS | 命令行 `--proxy-server` |
| Agent 后端（`daily-cloudcode-pa.googleapis.com`、`generativelanguage.googleapis.com`） | `resources\bin\language_server.exe`（Go） | gRPC / HTTPS | `HTTPS_PROXY` + `AGY_LLM_GATEWAY_PROXY_URL` |
| Electron 主进程（自动更新、遥测、Node net/tls） | `Antigravity.exe` | HTTPS | `HTTP_PROXY` / `HTTPS_PROXY` |

Windows「系统代理」只写 WinINET/注册表，Go 写的 `language_server.exe` 完全不读它 —— 这就是只设系统代理时
Agent 面板一直转圈、必须开 TUN 的真正原因。TUN 在 IP 层拦截，所以三条出口被动全部覆盖。

本脚本改在**进程环境 + 命令行参数**层覆盖同样三条出口，效果等价，但不动网卡、不影响其它程序。

从二进制里提取到的实证（`language_server.exe` 字符串）：

```
HTTPS_PROXY  https_proxy  HTTP_PROXY  ALL_PROXY  NO_PROXY
AGY_LLM_GATEWAY_PROXY_URL   AGY_PROXY_STRICT_SSL   AGY_CA_CERT
net/http.ProxyFromEnvironment   websocket.httpProxyDialer
https://daily-cloudcode-pa.googleapis.com   https://cloudcode-pa.googleapis.com
```

此外，`--disable-quic` 是必需的：Chromium 默认用 UDP/QUIC 打 443，HTTP CONNECT 代理搬不动 UDP，
不关 QUIC 会出现「网页能开、某些请求卡死」的假连通。

## 为什么没有 cmd 窗口

启动链是 **快捷方式 → `wscript.exe` → `Start-Antigravity.vbs` → 隐藏的 `powershell.exe -Quiet` → `Antigravity.exe`**：

| 环节 | 为什么无窗口 |
|---|---|
| `wscript.exe` | GUI 子系统宿主，本身不分配控制台（`cmd /c start` 或 `.bat` 才会） |
| `.vbs` 里 `sh.Run cmd, 0, False` | 窗口样式 `0` = 隐藏，`False` = 不等待，脚本立即退出不留驻 |
| `powershell -WindowStyle Hidden` | 控制台被创建但不可见，不会闪一下 |
| `-Quiet` | 不写 `Write-Host`，只写日志文件；提示改用托盘气泡（`NotifyIcon`），几秒后自动消失，不阻塞 |
| 启动完即 `exit` | 启动器进程存活约 1 秒（看图标的场景最多 4 秒），不常驻、不占任务栏 |

`Start-Antigravity.bat` 仍然保留，作为**要看输出时**的诊断入口（`-Verify` 的表格只走控制台）。

重复点击图标不会重复拉起：脚本在 `logs\.running.json` 里记录「谁、用的哪个代理」启动的实例，
再次点击时按 PID 命中就直接静默退出；若发现是别的途径启动的（没代理），弹一个警告气泡提示先退出。

## 文件

| 文件 | 用途 |
|---|---|
| `Start-Antigravity.vbs` | **默认入口**，双击无窗口，转调 ps1 `-Quiet` |
| `Start-Antigravity.ps1` | 主体：探活代理 → 注入环境变量 → 拉起应用 → 可选验证 |
| `Start-Antigravity.bat` | 控制台诊断入口（`-Verify`、排错用） |
| `Install-Shortcut.ps1` | 建桌面 / 开始菜单快捷方式（指向 wscript + vbs，原图标） |

快捷方式已生成：`D:\Desktop\Antigravity (Proxy).lnk`、
`%APPDATA%\Microsoft\Windows\Start Menu\Programs\Antigravity (Proxy).lnk`

## 用法

```powershell
# 平时：直接双击 "Antigravity (Proxy)" 图标（无窗口）

# 命令行等价方式
wscript.exe .\Start-Antigravity.vbs
wscript.exe .\Start-Antigravity.vbs -Restart

# 需要看诊断输出时（有控制台）
.\Start-Antigravity.bat -Verify

# 换端口
.\Start-Antigravity.bat -ProxyUrl http://127.0.0.1:7890

# 代理做了 TLS 中间人（自签 CA）
.\Start-Antigravity.bat -InsecureTLS

# 重建快捷方式（-Console 改为指向 bat）
powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-Shortcut.ps1
```

## 参数

| 参数 | 说明 |
|---|---|
| `-ProxyUrl` | 代理地址，默认 `http://127.0.0.1:10809`，支持 `http/https/socks5` |
| `-AppDir` | 安装目录，默认 `%LOCALAPPDATA%\Programs\antigravity` |
| `-Quiet` | 无控制台输出，提示走托盘气泡（vbs 自动加） |
| `-Restart` | 先关掉现有实例（含残留 `language_server.exe`）再启动 |
| `-InsecureTLS` | `AGY_PROXY_STRICT_SSL=false` + `--ignore-certificate-errors` |
| `-PatchSettings` | 把 `http.proxy` 写进 `%APPDATA%\Antigravity\User\settings.json`（自动备份） |
| `-UnpatchSettings` | 移除上面写的那几项 |
| `-Verify` | 启动后统计连接，输出「走代理 / 疑似直连」两张表 |

## 注入的进程环境

```
HTTP_PROXY / HTTPS_PROXY / ALL_PROXY  = http://127.0.0.1:10809
http_proxy / https_proxy / all_proxy  = 同上（Go、curl、node 混用大小写）
NO_PROXY / no_proxy                   = 127.0.0.1,localhost,::1,*.local,内网段
AGY_LLM_GATEWAY_PROXY_URL             = http://127.0.0.1:10809
```

`NO_PROXY` 必须保留 loopback：`Antigravity.exe` 会起 `host_bridge_url=http://127.0.0.1:<随机端口>`，
`language_server.exe` 连它做 IPC，把它塞进代理会直接白屏。

## 验证（本机实测）

代理探活，四条后端全部可通；直连全部 000（所以确实必须代理）：

```
$ curl -x http://127.0.0.1:10809 https://daily-cloudcode-pa.googleapis.com/   -> 404（通）
$ curl -x http://127.0.0.1:10809 https://cloudcode-pa.googleapis.com/        -> 404（通）
$ curl -x http://127.0.0.1:10809 https://generativelanguage.googleapis.com/  -> 404（通）
$ curl -x http://127.0.0.1:10809 https://oauth2.googleapis.com/              -> 404（通）
$ curl --noproxy '*' https://www.google.com/                                 -> 000（直连不通）
```

裸路径返回 404 是正常的：主机和路由都活着，只是 `/` 没有 handler。

无窗口启动器实测（`Start-Antigravity.vbs -Restart`）：

```
[INFO] 关闭现有实例：13780
[INFO] 旧实例已退出
[INFO] 启动：Antigravity.exe --proxy-server=http://127.0.0.1:10809 --disable-quic
[INFO] Antigravity PID=19624
```

启动器进程窗口探测（`-Quiet` 的 powershell）：

```
pid=24772 MainWindowHandle=0  MainWindowTitle=''   <- 无可见窗口
conhost 子进程存在但窗口隐藏
```

采样 12 秒后：`wscript 残留 0`，`powershell 残留 0`（除会话里既有的无关进程），
应用连接 `via-proxy=13, external-direct=0`。重复点击图标走「已在运行且已走代理」分支，
日志一行 `不重复启动`，不产生新实例。

## 注意

- **别让它开机自启**。自启走的是系统路径，没有本脚本注入的环境变量，等于没代理。
  在 Antigravity 设置里关掉「登录时启动」，改用快捷方式启动。
- 脚本不修改系统代理、不动 Clash/代理软件配置、不改 hosts。
- `--version` 参数并不会只打印版本，会真的把应用拉起来（实测 v2.37.0），别拿它当探针。
- `-Restart` 的关闭流程：先 `CloseMainWindow` 等 8 秒，不走再强杀（实测该应用不响应关闭消息，
  所以每次重启约 9 秒），同时会清掉残留的 `language_server.exe`。
- 回滚：直接开 `Antigravity.exe` 即可，脚本没有留下常驻改动
  （除 `-PatchSettings` 显式写入的 settings.json，可用 `-UnpatchSettings` 撤销）。
