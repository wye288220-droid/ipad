# ExamPad Hub：跨平台 CLI 订阅网关 + MCP 数据中心 (`cli_gateway`)

由于 iPadOS 沙盒禁止任何 App 在 iPad 本机拉起终端子进程，ExamPad 通过 `cli_gateway` 将局域网 / Tailscale 组网内的 iPad 请求安全转发给你已登录的官方 CLI（`codex`、`gemini`、`claude`），同时作为 **`ExamPad Hub` 个人助手数据互联中心**，持久化 iPad 同步来的脱敏学习快照并对外提供 **REST / OpenAPI 3.1** 与 **双模式 MCP（Streamable HTTP `/mcp` + 本地 `stdio`）**。

- **零第三方依赖**：纯 Python 3 标准库（`http.server.ThreadingHTTPServer`、`subprocess.run(..., shell=False)`、`secrets`、`hmac`、`tempfile`、`os.replace`）。
- **跨平台通用**：支持 **Windows**（兼容 `.ps1` / `.cmd` / `.exe`）、**Linux**（常驻云主机 / 树莓派）与 **macOS**。
- **安全基线**：强制 `Authorization: Bearer <token>` 常量时间校验（未指定口令时随机生成高强度口令）、同步快照与错误响应自动脱敏（严禁落盘/回传 API Key 或 Bearer Token）、临时图片即时清理。
- **个人助手多协议适配**：即开即用对接 OpenBot、Grok Bot、OpenClaw、Muse / 小豆 / GPT Actions 与 iPadOS Siri / 快捷指令，详见 [INTEGRATIONS.md](./INTEGRATIONS.md)。

---

## 一、Windows 本机 3 步快速启动（局域网直连 iPad）

确保 iPad 与 Windows 电脑在同一 Wi-Fi 下，且电脑已登录至少一个 CLI（例如 `D:\codex\codex.ps1`）。

1. **一键启动网关**（在 `exam-pad` 仓库目录执行）：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\cli_gateway\start_windows.ps1
   ```
   若需固定口令（方便下次重启不改 iPad 配置）并显式指定本地真题库目录（`start_windows.ps1` 若检测到 `D:\xingcezhenti` 存在会自动挂载）：
   ```powershell
   $env:EXAMPAD_GATEWAY_TOKEN = "your-strong-random-token"
   powershell -NoProfile -ExecutionPolicy Bypass -File .\cli_gateway\start_windows.ps1 -QuestionBankDir D:\xingcezhenti
   ```
   启动后会打印本机局域网地址（例如 `http://192.168.0.2:8788`）、探测到的 CLI、真题库加载题数以及一次性的随机访问口令。

### 可选：接入本地 `ERRRC/xingcezhenti` 行测真题库（支持同题型复测与完整材料图文）
> **版权合规提示**：本仓库绝不内置或分发任何第三方真题库内容。`ERRRC/xingcezhenti` 仅供用户**自行在本地下载用于个人学习刷题**，请遵守原仓库开源协议，切勿用于商业或公开二次分发。

1. 将真题库克隆或解压至 **D 盘个人目录**（请勿放 C 盘）：
   ```powershell
   git clone https://github.com/ERRRC/xingcezhenti D:\xingcezhenti
   ```
2. Windows 下运行 `start_windows.ps1` 时，若 `D:\xingcezhenti` 存在将自动挂载并打印加载题数；也可传入 `-QuestionBankDir <路径>` 或设置环境变量 `EXAMPAD_QUESTION_BANK_DIR`。
3. 首次启动会自动解析 `01-政治理论` ~ `06-资料分析` 并生成本地索引缓存 `cli_gateway/hub_data/question_bank_index.json`（带目录 mtime 校验，后续秒开）。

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

## 三、接口契约、MCP 工具与环境变量

| 端点 | 方法 | 鉴权 | 说明 |
| --- | --- | --- | --- |
| `/health` | `GET` | Bearer Token | 探测可用 CLI 与网关状态 |
| `/v1/chat/completions` | `POST` | Bearer Token | OpenAI 多轮 + 多模态直调转发给 `codex`/`gemini`/`claude` |
| `/api/v1/sync` | `POST` | Bearer Token | 接收 iPad `StudySyncSnapshot`（含 `typeMastery` 题型掌握与 `voiceDiscussions` 语音交流记录）并原子持久化至 `hub_data/snapshot.json`（上限 10MB，自动脱敏） |
| `/api/v1/today` | `GET` | Bearer Token | 今日打卡状态、待完成任务与 `exampad://` 跳转链接 |
| `/api/v1/dashboard?days=28` | `GET` | Bearer Token | 连击天数、热力日历、模块分布与趋势曲线 |
| `/api/v1/memory?module=...` | `GET` | Bearer Token | 跨 AI 长期记忆 `learnerMemoryMarkdown`、错因台账、`typeMastery` 题型掌握列表与语音讨论摘要 |
| `/api/v1/sessions` 与 `/api/v1/sessions/<id>` | `GET` | Bearer Token | 最近练习场次列表、单场明细及关联单题讨论 |
| `/api/v1/launch-link` | `GET` | Bearer Token | 构造规范 `exampad://continue\|today\|open\|dashboard\|models` 链接 |
| `/api/v1/question-bank/stats` | `GET` | Bearer Token | 本地 `xingcezhenti` 真题库挂载状态、总题数及模块/高频题型分布 |
| `/api/v1/question-bank/similar` | `POST` | Bearer Token | 按 `module` / `question_type` / `keywords` 召回相似真题（资料分析附完整材料文字与 Base64 配图） |
| `/openapi.json` | `GET` | 公开可读（零密钥） | 标准 OpenAPI 3.1.0 Schema（自动填充当前请求 `Host`） |
| `/mcp` | `POST` | Bearer Token | Streamable HTTP MCP 端点（含 6 个工具含 `find_similar_questions` 与 2 个资源） |

本地 `stdio` MCP 入口（与 `/mcp` 复用同一套工具/资源实现）：

```bash
python -B cli_gateway/mcp_stdio.py --data-dir cli_gateway/hub_data --question-bank-dir D:\xingcezhenti
```

可用环境变量：
- `EXAMPAD_GATEWAY_PORT`：默认端口（`8788`）
- `EXAMPAD_GATEWAY_TOKEN`：固定 Bearer 访问口令
- `EXAMPAD_HUB_DATA_DIR`：学习快照持久化目录（默认 `cli_gateway/hub_data`）
- `EXAMPAD_QUESTION_BANK_DIR`：本地 `ERRRC/xingcezhenti` 真题库目录（例如 `D:\xingcezhenti`）
- `EXAMPAD_CODEX_BIN` / `EXAMPAD_GEMINI_BIN` / `EXAMPAD_CLAUDE_BIN`：覆盖对应 CLI 路径

---

## 四、运行本地单元测试（不消耗真额度）

```bash
python -B -m unittest discover -s cli_gateway/tests -v
```