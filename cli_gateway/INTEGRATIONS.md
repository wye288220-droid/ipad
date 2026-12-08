# ExamPad Hub 跨个人助手接入指南 (`INTEGRATIONS.md`)

`ExamPad Hub`（端口默认 `8788`）把 iPad 端同步来的结构化学习数据（今日打卡、连续天数、28 天热力日历、模块错题分布、变化趋势、错因台账与跨 AI 记忆 `learner_memory.md`）同时暴露为 **双模式 MCP（Streamable HTTP + stdio）** 与 **OpenAPI 3.1 REST API**，配合 iPad 端 **`exampad://` 深度链接** 与 **原生 App Intents**，实现“在任意助手问进度 → 一键直达 iPad 做题 → 做完语音/文字对照复盘 → 自动回流同步”完整闭环。

> **安全提醒**：仅在受信任局域网（Wi-Fi Private）或 Tailscale 私有内网运行，避免将端口裸露公网；务必保留 Bearer 口令鉴权，切勿把真实 Token 写进公开仓库。

---

## 一、OpenBot / 本地 MCP 客户端（`stdio` 与 `Streamable HTTP` 双模式）

### 方式 1：本地 `stdio` MCP（零网络配置、直接读写本机快照）
适合本机运行的 OpenBot、Claude Desktop、Cursor 等客户端（将路径与 `--data-dir` 替换为你的实际目录）：

```json
{
  "mcpServers": {
    "exampad-hub": {
      "command": "python",
      "args": [
        "-B",
        "C:/Users/WL/OpenBot/Shared/skill-lab/exam-pad/cli_gateway/mcp_stdio.py",
        "--data-dir",
        "C:/Users/WL/OpenBot/Shared/skill-lab/exam-pad/cli_gateway/hub_data"
      ]
    }
  }
}
```

### 方式 2：`Streamable HTTP` MCP（局域网 / Tailscale 跨设备调用）
启动 `server.py`（或 `start_windows.ps1`）后，客户端连接 `http://<HOST>:8788/mcp`：

```json
{
  "mcpServers": {
    "exampad-hub-http": {
      "type": "streamable-http",
      "url": "http://192.168.0.2:8788/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_EXAMPAD_GATEWAY_TOKEN"
      }
    }
  }
}
```

可用 MCP 工具与资源：
- 工具（共 6 个）：`get_today_task`、`get_study_dashboard`、`get_mistakes_and_memory`、`get_session_detail`、`build_launch_link`、`find_similar_questions`（按细粒度题型从本地 `ERRRC/xingcezhenti` 检索相似真题，资料分析附完整材料文字与 Base64 图表）
- 资源：`exampad://memory/learner.md`、`exampad://dashboard/latest.json`

> **本地真题库挂载提示（个人学习使用）**：将 `https://github.com/ERRRC/xingcezhenti` 下载至本地如 `D:\xingcezhenti` 后，启动 `start_windows.ps1`（自动识别 `D:\xingcezhenti`）或通过 `--question-bank-dir` / `EXAMPAD_QUESTION_BANK_DIR` 传入，`find_similar_questions` 即可直接工作。请遵守原库协议，仅限个人学习使用。

---

## 二、Grok Bot（Remote MCP Connector）与 OpenClaw

### 1. Grok Bot / 自定义 Remote MCP 连接器
在助手设置中添加 Remote MCP Server：
- **Endpoint URL**：`http://<你的 Tailscale 或反代 HTTPS 域名>:8788/mcp`（公网接入建议前面挂 Cloudflare Tunnel / Tailscale Serve 提供 HTTPS）
- **Authentication**：`Bearer Token` → 填入 `EXAMPAD_GATEWAY_TOKEN`
- **推荐系统提示词片段**：
  > 当用户询问学习进度、错题薄弱点或说「我要继续做题 / 完成今天的任务」时，优先调用 `exampad-hub` 的 `get_today_task` / `get_study_dashboard` / `get_mistakes_and_memory` 查询真实记录，并调用 `build_launch_link` 在回复中附上可点击的 `exampad://` 跳转链接。

### 2. OpenClaw (`streamable-http` MCP 配置)
在 OpenClaw MCP 配置中加入：

```json
{
  "mcp": {
    "servers": {
      "exampad": {
        "transport": "streamable-http",
        "url": "http://192.168.0.2:8788/mcp",
        "headers": {
          "Authorization": "Bearer YOUR_EXAMPAD_GATEWAY_TOKEN"
        }
      }
    }
  }
}
```

---

## 三、支持自定义 HTTP / OpenAPI 插件的个人助手（Muse / 小豆 / GPT Actions / Bot 平台）

如果所用个人助手暂不支持 MCP，可直接导入 **OpenAPI 3.1 Schema**：

1. **Schema URL**：`http://<HOST>:8788/openapi.json`（也可先在浏览器打开或 `curl` 复制 JSON 粘贴进插件定义框，Schema 内**不包含任何真实口令**）
2. **鉴权方式**：选择 `API Key / Bearer`（Header `Authorization: Bearer YOUR_EXAMPAD_GATEWAY_TOKEN`）
3. **核心接口一览**：
   - `GET /api/v1/today`：查今日打卡与待刷任务，返回 `launchUrls`
   - `GET /api/v1/dashboard?days=28`：查连击天数、热力日历、模块分布与趋势曲线
   - `GET /api/v1/memory?module=资料分析`：按模块过滤错因台账并读取 `learnerMemoryMarkdown`、`typeMastery` 题型掌握进度与 `voiceDiscussions`
   - `GET /api/v1/sessions` 与 `GET /api/v1/sessions/{session_id}`：查练习场次明细与单题讨论
   - `GET /api/v1/launch-link?action=today`（或 `action=open&paper=...&question=q001&chat=1`）：返回 `exampad://...` 链接与 Markdown 点击文案
   - `GET /api/v1/question-bank/stats`：查询本地真题库挂载状态、题量与高频题型分布
   - `POST /api/v1/question-bank/similar`：按 `module`、`question_type`、`keywords`、`exclude_qids` 检索同题型真题（含完整材料图文与答案解析）

**即用效果示例**：
- 在助手里说 **“我今天资料分析哪里最慢？我要继续做题”** → 助手调用 `/api/v1/memory?module=资料分析` + `/api/v1/launch-link?action=continue` → 返回耗时分析与 `[点击打开 ExamPad：继续上次做题进度](exampad://continue)`，iPad 上轻点即拉起做题画布。

---

## 四、iPadOS Siri / 苹果「快捷指令」（免点击直接唤起）

ExamPad `v1.5` 已内置原生 `App Intents` 与 `exampad://` URL Scheme：

1. **Siri 语音直接唤起**：
   - 对 iPad 说：**“嘿 Siri，用 ExamPad 继续做题”** 或 **“用 ExamPad 打开继续刷题”**（触发 `ContinueExamIntent`）
   - 对 iPad 说：**“嘿 Siri，用 ExamPad 完成今天的任务”** 或 **“用 ExamPad 开始今日刷题”**（触发 `StartTodayTaskIntent`）
2. **苹果「快捷指令」App / 桌面组件 / 自动化**：
   - 新建快捷指令 → 添加动作 **「打开 URL」** → 填入：
     - 继续上次做题：`exampad://continue`
     - 直达今日刷题任务：`exampad://today`
     - 直达指定题目并自动展开 AI 语音对话抽屉：`exampad://open?paper=<hash>&question=q001&chat=1`
     - 直达学情统计页：`exampad://dashboard`
     - 直达模型与互联设置：`exampad://models`
