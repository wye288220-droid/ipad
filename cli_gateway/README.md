# ExamPad 跨平台 CLI 订阅直调网关 (`cli_gateway`)

由于 iPadOS 沙盒禁止任何 App 在 iPad 本机拉起终端子进程，ExamPad `v1.3` 通过本网关把局域网 / Tailscale 组网内的 iPad 请求安全转发给你已登录的官方 CLI（`codex`、`gemini`、`claude`），直接消耗账号现有订阅额度，无需另外购买按量 API Key。

- **零第三方依赖**：纯 Python 3 标准库（`http.server.ThreadingHTTPServer`、`subprocess.run(..., shell=False)`、`secrets`、`hmac`、`tempfile`）。
- **跨平台通用**：支持 **Windows**（兼容 `.ps1` / `.cmd` / `.exe`）、**Linux**（常驻云主机 / 树莓派）与 **macOS**。
- **安全基线**：强制 `Authorization: Bearer <token>` 常量时间校验（未指定口令时每次随机生成高强度口令，绝不写死默认密码）、严格禁用 `shell=True`、临时图片写入系统隔离目录并 `finally` 即时清理。

---

## 一、Windows 本机 3 步快速启动（局域网直连 iPad）

确保 iPad 与 Windows 电脑在同一 Wi-Fi 下，且电脑已登录至少一个 CLI（例如 `D:\codex\codex.ps1`）。

1. **一键启动网关**（在 `exam-pad` 仓库目录执行）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\cli_gateway\start_windows.ps1
   ```
   若需固定口令（方便下次重启不改 iPad 配置）：
   ```powershell
   $env:EXAMPAD_GATEWAY_TOKEN = "your-strong-random-token"
   powershell -NoProfile -ExecutionPolicy Bypass -File .\cli_gateway\start_windows.ps1
   ```
   启动后会打印本机局域网地址（例如 `http://192.168.0.2:8788`）、探测到的 CLI 以及一次性的随机访问口令。

2. **放行 Windows 防火墙（若 iPad 提示超时）**：
   以管理员 PowerShell 运行一次即可（限专有/局域网）：
   ```powershell
   New-NetFirewallRule -DisplayName "ExamPad CLI Gateway 8788" -Direction Inbound -Protocol TCP -LocalPort 8788 -Action Allow -Profile Private
   ```

3. **填进 iPad App**：
   打开 iPad 端 **ExamPad → 右上角 `AI` 复盘 → 接口设置 → 选择「CLI 网关」**：
   - **网关地址**：填入电脑局域网地址，例如 `http://192.168.0.2:8788`
   - **访问口令**：粘贴终端打印的 Bearer Token（存入 iPad 系统 Keychain）
   - **默认后端**：选择 `codex`（或 `auto` / `gemini` / `claude`）
   - 点击 **「测试 /health」**，看到 `网关在线 · 可用 CLI: codex` 即联调成功！

---

## 二、常驻 Linux 云主机 + Tailscale 部署（外出脱离局域网也能用）

> **注意**：网页端临时沙盒或易休眠环境（如 Cloud Shell）无法常驻运行网关，请使用带持久化磁盘的 Linux 云主机（如 GCP Compute Engine `e2-micro` / 轻量 VPS）并通过 Tailscale 私有内网互联，避免将网关端口直接裸露到公网。

### 1. 拉取代码并登录 CLI + Tailscale
```bash
git clone https://github.com/wye288220-droid/ipad.git ~/exam-pad
cd ~/exam-pad
# 安装 Tailscale 并加入与 iPad 相同的 Tailnet，拿到云主机 100.x.y.z 内网 IP
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up

# 生成 32 位高强度网关口令（妥善保管，填进 iPad Keychain）
openssl rand -urlsafe 24
```
确保云主机上已完成 `codex` / `gemini` / `claude` 任一官方 CLI 的登录认证（例如 `codex login`）。

### 2. 配置 `systemd` 常驻守护进程
创建 `/etc/systemd/system/exampad-cli-gateway.service`（按需替换用户、路径与口令）：

```ini
[Unit]
Description=ExamPad CLI Subscription Gateway
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
Type=simple
User=ubuntu
WorkingDirectory=/home/ubuntu/exam-pad
Environment="EXAMPAD_GATEWAY_PORT=8788"
Environment="EXAMPAD_GATEWAY_TOKEN=REPLACE_WITH_YOUR_RANDOM_TOKEN"
# 如 CLI 不在默认 PATH，可显式指定绝对路径：
# Environment="EXAMPAD_CODEX_BIN=/usr/local/bin/codex"
# 建议仅监听 Tailscale 网卡 IP（100.x.y.z）或 0.0.0.0（配合防火墙仅允许 tailscale0 入站）
ExecStart=/usr/bin/python3 -B /home/ubuntu/exam-pad/cli_gateway/server.py --host 0.0.0.0 --port 8788
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
```

启动并设为开机自启：
```bash
sudo systemctl daemon-reload
sudo systemctl enable --now exampad-cli-gateway
sudo systemctl status exampad-cli-gateway
```

### 3. iPad 连接
iPad 安装官方 **Tailscale App** 并开启 VPN，在 **ExamPad → 接口设置 → CLI 网关** 填入 `http://<云主机 Tailscale IP>:8788` 与口令即可随时随地复盘。

---

## 三、接口契约与环境变量

| 端点 | 方法 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `/health` | `GET` | `Authorization: Bearer <token>` | 探测可用 CLI，返回 `status`、`available_backends`、`default_backend`、`auth_required`、`platform` |
| `/v1/chat/completions` | `POST` | `Authorization: Bearer <token>` | 接收 OpenAI 多轮 + `image_url`（`data:image/*;base64,...`，单图 <=15MB，最多 8 张）与 `cli_backend`（`codex`/`gemini`/`claude`/`auto`），返回标准 `chat.completion` JSON |

可用环境变量：
- `EXAMPAD_GATEWAY_PORT`：默认端口（`8788`）
- `EXAMPAD_GATEWAY_TOKEN`：固定 Bearer 访问口令
- `EXAMPAD_CODEX_BIN` / `EXAMPAD_GEMINI_BIN` / `EXAMPAD_CLAUDE_BIN`：覆盖对应 CLI 路径

---

## 四、运行本地单元测试（不消耗真额度）

```bash
python -B -m unittest discover -s cli_gateway/tests -v
```
