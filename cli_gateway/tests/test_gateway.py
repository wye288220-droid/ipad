"""ExamPad CLI 订阅网关离线单元测试（纯 Python 标准库 unittest，零真实额度消耗）。"""

from __future__ import annotations

import base64
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

GATEWAY_DIR = Path(__file__).resolve().parents[1]
if str(GATEWAY_DIR) not in sys.path:
    sys.path.insert(0, str(GATEWAY_DIR))

import server as gw  # noqa: E402

SAMPLE_PNG_BYTES = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)
SAMPLE_PNG_DATA_URL = "data:image/png;base64," + base64.b64encode(SAMPLE_PNG_BYTES).decode("ascii")
SAMPLE_JPEG_BYTES = b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9"
SAMPLE_JPEG_DATA_URL = "data:image/jpeg;base64," + base64.b64encode(SAMPLE_JPEG_BYTES).decode("ascii")


def _http_request(
    url: str,
    method: str = "GET",
    headers: dict[str, str] | None = None,
    json_body: Any = None,
) -> tuple[int, Any]:
    data = json.dumps(json_body).encode("utf-8") if json_body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    if json_body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read().decode("utf-8")
            return resp.status, (json.loads(raw) if raw.strip() else None)
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8")
        return err.code, (json.loads(raw) if raw.strip() else None)


class GatewayTestCase(unittest.TestCase):
    def _start_test_server(
        self,
        config: gw.GatewayConfig,
        runner: Any,
    ) -> tuple[gw.GatewayHTTPServer, threading.Thread, str]:
        srv = gw.create_server(config, subprocess_runner=runner)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        host, port = srv.server_address
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        return srv, thread, f"http://{host}:{port}"

    def test_random_token_generated_when_unset(self) -> None:
        c1 = gw.resolve_gateway_config(argv=[], env={})
        c2 = gw.resolve_gateway_config(argv=[], env={})
        self.assertTrue(c1.auth_required)
        self.assertTrue(c1.token_generated)
        self.assertGreaterEqual(len(c1.token), 24)
        self.assertNotEqual(c1.token, c2.token)

    def test_health_auth_and_real_local_codex_detection(self) -> None:
        cfg = gw.GatewayConfig(
            host="127.0.0.1",
            port=0,
            token="unit-test-secret-token-xyz",
            auth_required=True,
            env=dict(os.environ),
        )
        _, _, base_url = self._start_test_server(cfg, runner=subprocess.run)

        # 缺失口令 -> 401
        code_missing, err_missing = _http_request(f"{base_url}/health")
        self.assertEqual(code_missing, 401)
        self.assertIn("error", err_missing)
        self.assertNotIn(cfg.token, json.dumps(err_missing))

        # 错误口令 -> 401
        code_wrong, err_wrong = _http_request(
            f"{base_url}/health",
            headers={"Authorization": "Bearer wrong-token"},
        )
        self.assertEqual(code_wrong, 401)
        self.assertNotIn(cfg.token, json.dumps(err_wrong))

        # 正确口令 -> 200，验证响应结构与本机真实探测到 codex
        code_ok, payload = _http_request(
            f"{base_url}/health",
            headers={"Authorization": f"Bearer {cfg.token}"},
        )
        self.assertEqual(code_ok, 200)
        self.assertEqual(payload.get("status"), "ok")
        self.assertTrue(payload.get("auth_required"))
        self.assertIsInstance(payload.get("available_backends"), list)
        local_codex_exists = bool(
            gw.resolve_cli_binary("codex", env=os.environ) or os.path.isfile(r"D:\codex\codex.ps1")
        )
        if local_codex_exists:
            self.assertIn("codex", payload["available_backends"])
            self.assertIn(payload.get("default_backend"), ("codex", "gemini", "claude"))

    def test_multimodal_multiturn_codex_invocation_and_temp_cleanup(self) -> None:
        with tempfile.TemporaryDirectory() as fake_bin_dir:
            fake_codex_ps1 = Path(fake_bin_dir) / "codex.ps1"
            fake_codex_ps1.write_text("# mock codex.ps1\n", encoding="utf-8")

            observed_calls: list[dict[str, Any]] = []

            def fake_runner(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[bytes]:
                self.assertIs(kwargs.get("shell"), False)
                tmpdir = Path(kwargs["cwd"])
                # 检查临时图片在 CLI 执行期间真实存在且字节一致
                img_idx = argv.index("-i") + 1
                img_path = Path(argv[img_idx])
                self.assertTrue(img_path.is_file())
                self.assertEqual(img_path.read_bytes(), SAMPLE_JPEG_BYTES)

                out_idx = argv.index("-o") + 1
                out_path = Path(argv[out_idx])
                out_path.write_text("结论：先算基期现期差再约分，选 B（+2.1%）。", encoding="utf-8")

                observed_calls.append(
                    {
                        "argv": list(argv),
                        "stdin": kwargs["input"].decode("utf-8"),
                        "tmpdir": str(tmpdir),
                        "img_path": str(img_path),
                    }
                )
                return subprocess.CompletedProcess(args=argv, returncode=0, stdout=b"ignored stdout", stderr=b"")

            env = {
                "PATH": os.environ.get("PATH", ""),
                "EXAMPAD_CODEX_BIN": str(fake_codex_ps1),
            }
            cfg = gw.GatewayConfig(
                host="127.0.0.1",
                port=0,
                token="secret-codex-token-9988",
                auth_required=True,
                env=env,
            )
            _, _, base_url = self._start_test_server(cfg, runner=fake_runner)

            # 按 iPad AIReviewService.buildGatewayChatRequest 完全一致的 JSON 发送
            request_body = {
                "model": "codex",
                "cli_backend": "codex",
                "temperature": 0.2,
                "messages": [
                    {"role": "system", "content": "跨 AI 记忆：考生常在比重差单位换算丢分。"},
                    {
                        "role": "user",
                        "content": [
                            {"type": "text", "text": "请结合蓝→红笔迹批改第 1 题"},
                            {"type": "image_url", "image_url": {"url": SAMPLE_JPEG_DATA_URL}},
                        ],
                    },
                    {"role": "assistant", "content": "第 1 题第一步列式正确，注意百分数点位。"},
                    {"role": "user", "content": "怎么 15 秒内估算？"},
                ],
            }

            code, resp = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body=request_body,
            )
            self.assertEqual(code, 200)
            self.assertEqual(resp["object"], "chat.completion")
            self.assertEqual(resp["model"], "codex")
            self.assertEqual(resp["choices"][0]["message"]["role"], "assistant")
            self.assertIn("选 B", resp["choices"][0]["message"]["content"])

            # 验证构造的 argv 安全且匹配 codex exec 真实参数
            self.assertEqual(len(observed_calls), 1)
            call = observed_calls[0]
            argv = call["argv"]
            self.assertIn("-File", argv)
            self.assertIn(str(fake_codex_ps1), argv)
            self.assertIn("exec", argv)
            self.assertIn("--skip-git-repo-check", argv)
            self.assertIn("--ephemeral", argv)
            self.assertIn("-s", argv)
            self.assertIn("read-only", argv)
            self.assertEqual(argv[-1], "-")
            self.assertIn("跨 AI 记忆", call["stdin"])
            self.assertIn("第 1 题第一步列式正确", call["stdin"])
            self.assertIn("怎么 15 秒内估算", call["stdin"])

            # 验证请求结束后临时图片与隔离目录彻底删除
            self.assertFalse(os.path.exists(call["img_path"]))
            self.assertFalse(os.path.exists(call["tmpdir"]))

    def test_gemini_claude_auto_routing_and_secret_redaction_on_failure(self) -> None:
        with tempfile.TemporaryDirectory() as fake_bin_dir:
            fake_gemini = Path(fake_bin_dir) / "gemini.exe"
            fake_claude = Path(fake_bin_dir) / "claude.exe"
            fake_gemini.write_text("stub", encoding="utf-8")
            fake_claude.write_text("stub", encoding="utf-8")

            seen_dirs: list[str] = []

            def mode_runner(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[bytes]:
                self.assertIs(kwargs.get("shell"), False)
                seen_dirs.append(kwargs["cwd"])
                exe_name = Path(argv[0]).name.lower()
                if "gemini" in exe_name:
                    return subprocess.CompletedProcess(args=argv, returncode=0, stdout="Gemini 答复 OK".encode("utf-8"), stderr=b"")
                # 模拟 claude 异常且 stderr 意外带出 Bearer 口令与 sk- 密钥
                leak = (
                    "fatal: Authorization: Bearer super-secret-gw-token-123 "
                    "and leaked sk-liveTestKey987654321"
                ).encode("utf-8")
                return subprocess.CompletedProcess(args=argv, returncode=2, stdout=b"", stderr=leak)

            env = {
                "PATH": "",
                "EXAMPAD_GEMINI_BIN": str(fake_gemini),
                "EXAMPAD_CLAUDE_BIN": str(fake_claude),
            }
            cfg = gw.GatewayConfig(
                host="127.0.0.1",
                port=0,
                token="super-secret-gw-token-123",
                auth_required=True,
                env=env,
            )
            _, _, base_url = self._start_test_server(cfg, runner=mode_runner)

            # auto 优先命中 gemini（因 codex 未配置在 env 中）
            code_auto, auto_resp = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body={
                    "model": "auto",
                    "cli_backend": "auto",
                    "messages": [
                        {
                            "role": "user",
                            "content": [
                                {"type": "text", "text": "分析图片"},
                                {"type": "image_url", "image_url": {"url": SAMPLE_PNG_DATA_URL}},
                            ],
                        }
                    ],
                },
            )
            self.assertEqual(code_auto, 200)
            self.assertEqual(auto_resp["model"], "gemini")
            self.assertEqual(auto_resp["choices"][0]["message"]["content"], "Gemini 答复 OK")

            # claude 失败返回 502 且彻底脱敏，同时清理临时目录
            code_fail, fail_resp = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body={
                    "model": "claude",
                    "cli_backend": "claude",
                    "messages": [{"role": "user", "content": "测试脱敏"}],
                },
            )
            self.assertEqual(code_fail, 502)
            err_msg = fail_resp["error"]["message"]
            self.assertNotIn("super-secret-gw-token-123", err_msg)
            self.assertNotIn("sk-liveTestKey987654321", err_msg)
            self.assertIn("***REDACTED***", err_msg)
            for d in seen_dirs:
                self.assertFalse(os.path.exists(d))

    def test_timeout_invalid_token_and_image_limits(self) -> None:
        with tempfile.TemporaryDirectory() as fake_bin_dir:
            fake_codex = Path(fake_bin_dir) / "codex.exe"
            fake_codex.write_text("stub", encoding="utf-8")
            seen_dirs: list[str] = []

            def timeout_runner(argv: list[str], **kwargs: Any) -> subprocess.CompletedProcess[bytes]:
                seen_dirs.append(kwargs["cwd"])
                raise subprocess.TimeoutExpired(cmd=argv, timeout=5)

            cfg = gw.GatewayConfig(
                host="127.0.0.1",
                port=0,
                token="limit-check-token",
                auth_required=True,
                max_images=2,
                max_image_bytes=64,
                env={"PATH": "", "EXAMPAD_CODEX_BIN": str(fake_codex)},
            )
            _, _, base_url = self._start_test_server(cfg, runner=timeout_runner)

            # 缺口令 POST /v1/chat/completions -> 401
            code_401, _ = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                json_body={"cli_backend": "codex", "messages": [{"role": "user", "content": "hi"}]},
            )
            self.assertEqual(code_401, 401)

            # 图片超过单图限制 -> 413
            code_413, _ = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body={
                    "cli_backend": "codex",
                    "messages": [
                        {
                            "role": "user",
                            "content": [{"type": "image_url", "image_url": {"url": SAMPLE_PNG_DATA_URL}}],
                        }
                    ],
                },
            )
            self.assertEqual(code_413, 413)

            # 图片数量超限 -> 400
            small_parts = [
                {"type": "image_url", "image_url": {"url": SAMPLE_JPEG_DATA_URL}},
                {"type": "image_url", "image_url": {"url": SAMPLE_JPEG_DATA_URL}},
                {"type": "image_url", "image_url": {"url": SAMPLE_JPEG_DATA_URL}},
            ]
            code_400, _ = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body={
                    "cli_backend": "codex",
                    "messages": [{"role": "user", "content": small_parts}],
                },
            )
            self.assertEqual(code_400, 400)

            # 超时 -> 504，并清理临时目录
            code_504, _ = _http_request(
                f"{base_url}/v1/chat/completions",
                method="POST",
                headers={"Authorization": f"Bearer {cfg.token}"},
                json_body={
                    "cli_backend": "codex",
                    "messages": [{"role": "user", "content": "trigger timeout"}],
                },
            )
            self.assertEqual(code_504, 504)
            for d in seen_dirs:
                self.assertFalse(os.path.exists(d))


def _sample_sync_snapshot() -> dict[str, Any]:
    return {
        "schemaVersion": 1,
        "updatedAt": 1765000000000,
        "streakDays": 6,
        "checkedInToday": True,
        "totalSessions": 7,
        "totalStudyMinutes": 257,
        "todayCompletedSessions": 1,
        "todayGoalSessions": 2,
        "latestPaperHash": "hash_2026_mock_01",
        "latestPaperTitle": "2026 模拟行测·资料分析与数量关系（样卷）",
        "latestQuestionId": "q001",
        "dailyHeatmap28d": [
            {
                "dateKey": f"2026-11-{11 + idx:02d}" if idx < 20 else f"2026-12-{idx - 19:02d}",
                "dayLabel": str(11 + idx if idx < 20 else idx - 19),
                "monthDayLabel": f"11/{11 + idx:02d}" if idx < 20 else f"12/{idx - 19:02d}",
                "weekdayMondayFirst": (idx % 7) + 1,
                "sessionCount": 1 if idx >= 22 else 0,
                "studyMinutes": 40 if idx >= 22 else 0,
                "intensityLevel": 3 if idx >= 22 else 0,
                "isToday": idx == 27,
            }
            for idx in range(28)
        ],
        "moduleBreakdown": [
            {
                "moduleTag": "资料分析",
                "questionCount": 4,
                "shareRatio": 0.5,
                "avgDurationSec": 58,
                "avgEraseCount": 1.5,
                "topErrorTags": ["方向看反", "估算过粗"],
            },
            {
                "moduleTag": "判断推理",
                "questionCount": 4,
                "shareRatio": 0.5,
                "avgDurationSec": 42,
                "avgEraseCount": 0.8,
                "topErrorTags": ["推理链断裂"],
            },
        ],
        "trendSeries": {
            "avgQuestionDurationSec": [
                {"id": "d1", "label": "12/06", "value": 64.0},
                {"id": "d2", "label": "12/07", "value": 52.0},
                {"id": "d3", "label": "12/08", "value": 44.0},
            ],
            "avgEraseCount": [
                {"id": "e1", "label": "12/06", "value": 2.0},
                {"id": "e2", "label": "12/07", "value": 1.2},
            ],
            "dailyStudyMinutes": [
                {"id": "m1", "label": "12/08", "value": 40.0},
            ],
        },
        "recentSessions": [
            {
                "sessionId": "s_active_today",
                "paperHash": "hash_2026_mock_01",
                "paperTitle": "2026 模拟行测·资料分析与数量关系（样卷）",
                "mode": "strict_exam",
                "status": "进行中",
                "startTs": 1764999000000,
                "endTs": None,
                "durationSec": 900,
                "eventCount": 42,
            },
            {
                "sessionId": "s_done_yesterday",
                "paperHash": "hash_2026_mock_02",
                "paperTitle": "2025 国考真题精选",
                "mode": "practice",
                "status": "已完成",
                "startTs": 1764900000000,
                "endTs": 1764901800000,
                "durationSec": 1800,
                "eventCount": 88,
            },
        ],
        "mistakes": [
            {
                "id": "led_001",
                "createdAt": 1764999500000,
                "paperHash": "hash_2026_mock_01",
                "paperTitle": "2026 模拟行测·资料分析与数量关系（样卷）",
                "questionLabel": "第 1 题（两期比重差）",
                "moduleTag": "资料分析",
                "errorTags": ["方向看反"],
                "durationSec": 68,
                "pauseCount": 1,
                "eraseCount": 2,
                "summary": "2024 与 2025 基准年份箭头看反",
                "takeaway": "先画 24 -> 25 箭头再比比重",
            },
            {
                "id": "led_002",
                "createdAt": 1764901000000,
                "paperHash": "hash_2026_mock_02",
                "paperTitle": "2025 国考真题精选",
                "questionLabel": "第 18 题（加强削弱）",
                "moduleTag": "判断推理",
                "errorTags": ["搭桥遗漏"],
                "durationSec": 45,
                "pauseCount": 0,
                "eraseCount": 1,
                "summary": "未先圈出论点核心词导致错选无关选项",
                "takeaway": "先划出论点因果词再找拆桥/搭桥",
            },
        ],
        "learnerMemoryMarkdown": "# 跨 AI 记忆\n\n- 资料分析优先标出基期与现期年份。",
        "recentThreads": [
            {
                "id": "thr_q1",
                "paperHash": "hash_2026_mock_01",
                "paperTitle": "2026 模拟行测·资料分析与数量关系（样卷）",
                "questionLabel": "第 1 题 · 比重差",
                "updatedAt": 1764999600000,
                "messageCount": 3,
                "lastMessagePreview": "1. 思路与笔迹偏差对照：年份基准写反。",
            }
        ],
        "launchUrls": {
            "continue": "exampad://continue",
            "today": "exampad://today",
            "latestQuestion": "exampad://open?paper=hash_2026_mock_01&question=q001&chat=1",
            "dashboard": "exampad://dashboard",
        },
    }


class ExamPadHubTestCase(unittest.TestCase):
    def _start_hub_server(self, data_dir: str, token: str = "hub-test-token-4455") -> tuple[gw.GatewayHTTPServer, str, dict[str, str]]:
        cfg = gw.GatewayConfig(
            host="127.0.0.1",
            port=0,
            token=token,
            auth_required=True,
            data_dir=data_dir,
            env={},
        )
        srv = gw.create_server(cfg, subprocess_runner=subprocess.run)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        host, port = srv.server_address
        return srv, f"http://{host}:{port}", {"Authorization": f"Bearer {token}"}

    def test_sync_auth_persistence_and_sanitization(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_data_dir:
            _, base_url, auth_hdr = self._start_hub_server(tmp_data_dir, token="hub-sync-secret-999")

            # 未授权同步 -> 401
            code_401, err_401 = _http_request(
                f"{base_url}/api/v1/sync",
                method="POST",
                json_body=_sample_sync_snapshot(),
            )
            self.assertEqual(code_401, 401)
            self.assertNotIn("hub-sync-secret-999", json.dumps(err_401))

            # 模拟快照意外混入敏感键和文本密钥，验证会被剥离与脱敏
            dirty_payload = _sample_sync_snapshot()
            dirty_payload["apiKey"] = "sk-should-be-stripped-immediately"
            dirty_payload["gatewayToken"] = "hub-sync-secret-999"
            dirty_payload["learnerMemoryMarkdown"] = (
                "保持严谨；误粘贴了 Authorization: Bearer hub-sync-secret-999 与 sk-leakKey1234567890"
            )

            code_ok, sync_res = _http_request(
                f"{base_url}/api/v1/sync",
                method="POST",
                headers=auth_hdr,
                json_body=dirty_payload,
            )
            self.assertEqual(code_ok, 200)
            self.assertEqual(sync_res["status"], "ok")
            self.assertEqual(sync_res["sessions"], 7)
            self.assertEqual(sync_res["mistakes"], 2)
            self.assertEqual(sync_res["threads"], 1)
            self.assertGreater(sync_res["receivedAt"], 0)

            snap_file = Path(tmp_data_dir) / "snapshot.json"
            self.assertTrue(snap_file.is_file())
            disk_text = snap_file.read_text(encoding="utf-8")
            self.assertNotIn("apiKey", disk_text)
            self.assertNotIn("gatewayToken", disk_text)
            self.assertNotIn("hub-sync-secret-999", disk_text)
            self.assertNotIn("sk-should-be-stripped-immediately", disk_text)
            self.assertNotIn("sk-leakKey1234567890", disk_text)
            self.assertIn("***REDACTED***", disk_text)

    def test_rest_api_queries_launch_link_and_openapi(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_data_dir:
            _, base_url, auth_hdr = self._start_hub_server(tmp_data_dir, token="hub-rest-token-777")

            # 未同步前优雅返回 synced=False
            code_empty, empty_today = _http_request(f"{base_url}/api/v1/today", headers=auth_hdr)
            self.assertEqual(code_empty, 200)
            self.assertFalse(empty_today["synced"])
            self.assertEqual(empty_today["launchUrls"]["today"], "exampad://today")

            # OpenAPI 3.1 Schema 无需强暴露真实 Token，包含全部新端点
            code_oa, schema = _http_request(f"{base_url}/openapi.json")
            self.assertEqual(code_oa, 200)
            self.assertEqual(schema["openapi"], "3.1.0")
            schema_text = json.dumps(schema, ensure_ascii=False)
            self.assertNotIn("hub-rest-token-777", schema_text)
            for p in (
                "/health",
                "/api/v1/sync",
                "/api/v1/today",
                "/api/v1/dashboard",
                "/api/v1/memory",
                "/api/v1/sessions",
                "/api/v1/sessions/{session_id}",
                "/api/v1/launch-link",
                "/mcp",
            ):
                self.assertIn(p, schema["paths"])

            # 写入同步数据后验证全部 REST 接口
            code_sync, _ = _http_request(
                f"{base_url}/api/v1/sync",
                method="POST",
                headers=auth_hdr,
                json_body=_sample_sync_snapshot(),
            )
            self.assertEqual(code_sync, 200)

            code_today, today = _http_request(f"{base_url}/api/v1/today", headers=auth_hdr)
            self.assertEqual(code_today, 200)
            self.assertTrue(today["synced"])
            self.assertEqual(today["streakDays"], 6)
            self.assertEqual(today["remainingSessions"], 1)
            self.assertEqual(today["launchUrls"]["continue"], "exampad://continue")

            code_dash, dash = _http_request(f"{base_url}/api/v1/dashboard?days=14", headers=auth_hdr)
            self.assertEqual(code_dash, 200)
            self.assertEqual(dash["days"], 14)
            self.assertEqual(len(dash["dailyHeatmap"]), 14)
            self.assertEqual(len(dash["moduleBreakdown"]), 2)
            self.assertIn("avgQuestionDurationSec", dash["trendSeries"])

            code_mem, mem = _http_request(
                f"{base_url}/api/v1/memory?module=%E8%B5%84%E6%96%99%E5%88%86%E6%9E%90",
                headers=auth_hdr,
            )
            self.assertEqual(code_mem, 200)
            self.assertEqual(mem["totalMistakes"], 2)
            self.assertEqual(mem["matchedCount"], 1)
            self.assertEqual(mem["mistakes"][0]["moduleTag"], "资料分析")
            self.assertIn("基期与现期年份", mem["learnerMemoryMarkdown"])

            code_sess, sessions = _http_request(f"{base_url}/api/v1/sessions", headers=auth_hdr)
            self.assertEqual(code_sess, 200)
            self.assertEqual(len(sessions["sessions"]), 2)

            code_detail, detail = _http_request(f"{base_url}/api/v1/sessions/s_active_today", headers=auth_hdr)
            self.assertEqual(code_detail, 200)
            self.assertEqual(detail["session"]["sessionId"], "s_active_today")
            self.assertEqual(len(detail["threads"]), 1)
            self.assertEqual(len(detail["mistakes"]), 1)

            code_404, _ = _http_request(f"{base_url}/api/v1/sessions/does_not_exist", headers=auth_hdr)
            self.assertEqual(code_404, 404)

            code_link, link = _http_request(
                f"{base_url}/api/v1/launch-link?action=open&paper=hash_2026_mock_01&question=q004&chat=1",
                headers=auth_hdr,
            )
            self.assertEqual(code_link, 200)
            self.assertEqual(link["url"], "exampad://open?paper=hash_2026_mock_01&question=q004&chat=1")
            self.assertIn("exampad://open", link["markdown"])

            code_bad_act, _ = _http_request(f"{base_url}/api/v1/launch-link?action=bad_route", headers=auth_hdr)
            self.assertEqual(code_bad_act, 400)

    def test_mcp_streamable_http_protocol_and_all_tools_resources(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_data_dir:
            _, base_url, auth_hdr = self._start_hub_server(tmp_data_dir, token="hub-mcp-token-555")

            # POST /mcp 未鉴权 -> 401
            code_unauth, _ = _http_request(
                f"{base_url}/mcp",
                method="POST",
                json_body={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
            )
            self.assertEqual(code_unauth, 401)

            # 先写入学习快照
            code_sync, _ = _http_request(
                f"{base_url}/api/v1/sync",
                method="POST",
                headers=auth_hdr,
                json_body=_sample_sync_snapshot(),
            )
            self.assertEqual(code_sync, 200)

            # 1. initialize + notifications/initialized + ping
            c1, init_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}},
            )
            self.assertEqual(c1, 200)
            self.assertEqual(init_res["result"]["protocolVersion"], "2025-03-26")
            self.assertEqual(init_res["result"]["serverInfo"]["name"], "exampad-hub")

            c_notif, notif_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={"jsonrpc": "2.0", "method": "notifications/initialized"},
            )
            self.assertEqual(c_notif, 202)
            self.assertIsNone(notif_res)

            c_ping, ping_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={"jsonrpc": "2.0", "id": 2, "method": "ping"},
            )
            self.assertEqual(c_ping, 200)
            self.assertEqual(ping_res["result"], {})

            # 2. tools/list 验证 5 个工具
            c_tlist, tlist_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={"jsonrpc": "2.0", "id": 3, "method": "tools/list"},
            )
            self.assertEqual(c_tlist, 200)
            tool_names = [t["name"] for t in tlist_res["result"]["tools"]]
            self.assertEqual(
                tool_names,
                [
                    "get_today_task",
                    "get_study_dashboard",
                    "get_mistakes_and_memory",
                    "get_session_detail",
                    "build_launch_link",
                ],
            )

            # 3. tools/call 逐个调用 5 个工具
            tool_calls = [
                (10, "get_today_task", {}),
                (11, "get_study_dashboard", {"days": 7}),
                (12, "get_mistakes_and_memory", {"module": "判断推理", "limit": 10}),
                (13, "get_session_detail", {"session_id": "s_done_yesterday"}),
                (14, "build_launch_link", {"action": "open", "paper": "hash_2026_mock_01", "question": "q003", "chat": True}),
            ]
            for rpc_id, name, args in tool_calls:
                c, res = _http_request(
                    f"{base_url}/mcp",
                    method="POST",
                    headers=auth_hdr,
                    json_body={
                        "jsonrpc": "2.0",
                        "id": rpc_id,
                        "method": "tools/call",
                        "params": {"name": name, "arguments": args},
                    },
                )
                self.assertEqual(c, 200)
                self.assertFalse(res["result"]["isError"])
                structured = res["result"]["structuredContent"]
                if name == "get_today_task":
                    self.assertEqual(structured["streakDays"], 6)
                elif name == "get_study_dashboard":
                    self.assertEqual(len(structured["dailyHeatmap"]), 7)
                elif name == "get_mistakes_and_memory":
                    self.assertEqual(structured["matchedCount"], 1)
                    self.assertEqual(structured["mistakes"][0]["moduleTag"], "判断推理")
                elif name == "get_session_detail":
                    self.assertEqual(structured["session"]["sessionId"], "s_done_yesterday")
                elif name == "build_launch_link":
                    self.assertEqual(structured["url"], "exampad://open?paper=hash_2026_mock_01&question=q003&chat=1")

            # 4. resources/list & resources/read
            c_rlist, rlist_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={"jsonrpc": "2.0", "id": 20, "method": "resources/list"},
            )
            self.assertEqual(c_rlist, 200)
            uris = [r["uri"] for r in rlist_res["result"]["resources"]]
            self.assertEqual(uris, ["exampad://memory/learner.md", "exampad://dashboard/latest.json"])

            c_rmem, rmem_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={
                    "jsonrpc": "2.0",
                    "id": 21,
                    "method": "resources/read",
                    "params": {"uri": "exampad://memory/learner.md"},
                },
            )
            self.assertEqual(c_rmem, 200)
            self.assertIn("基期与现期年份", rmem_res["result"]["contents"][0]["text"])

            c_rdash, rdash_res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={
                    "jsonrpc": "2.0",
                    "id": 22,
                    "method": "resources/read",
                    "params": {"uri": "exampad://dashboard/latest.json"},
                },
            )
            self.assertEqual(c_rdash, 200)
            latest_json = json.loads(rdash_res["result"]["contents"][0]["text"])
            self.assertEqual(latest_json["today"]["streakDays"], 6)

    def test_mcp_stdio_subprocess_end_to_end(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_data_dir:
            store = gw.HubDataStore(data_dir=tmp_data_dir)
            store.save_snapshot(_sample_sync_snapshot())

            stdio_script = GATEWAY_DIR / "mcp_stdio.py"
            requests = [
                {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}},
                {"jsonrpc": "2.0", "method": "notifications/initialized"},
                {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_today_task", "arguments": {}}},
                {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "build_launch_link", "arguments": {"action": "today"}}},
                {"jsonrpc": "2.0", "id": 5, "method": "resources/read", "params": {"uri": "exampad://memory/learner.md"}},
            ]
            stdin_payload = ("\n".join(json.dumps(r, ensure_ascii=False) for r in requests) + "\n").encode("utf-8")

            proc = subprocess.run(
                [sys.executable, "-B", str(stdio_script), "--data-dir", tmp_data_dir],
                input=stdin_payload,
                capture_output=True,
                shell=False,
                timeout=15,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr.decode("utf-8", errors="replace"))
            lines = [ln for ln in proc.stdout.decode("utf-8").splitlines() if ln.strip()]
            # notifications/initialized 不应产生输出行，因此共 5 条响应
            self.assertEqual(len(lines), 5)
            msgs = [json.loads(ln) for ln in lines]
            self.assertEqual(msgs[0]["result"]["protocolVersion"], "2024-11-05")
            self.assertEqual(len(msgs[1]["result"]["tools"]), 5)
            self.assertEqual(msgs[2]["result"]["structuredContent"]["streakDays"], 6)
            self.assertEqual(msgs[3]["result"]["structuredContent"]["url"], "exampad://today")
            self.assertIn("基期与现期年份", msgs[4]["result"]["contents"][0]["text"])


if __name__ == "__main__":
    unittest.main()
