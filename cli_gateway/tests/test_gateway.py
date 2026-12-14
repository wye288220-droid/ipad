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
    def _start_hub_server(
        self,
        data_dir: str,
        token: str = "hub-test-token-4455",
        question_bank_dir: str = "",
    ) -> tuple[gw.GatewayHTTPServer, str, dict[str, str]]:
        cfg = gw.GatewayConfig(
            host="127.0.0.1",
            port=0,
            token=token,
            auth_required=True,
            data_dir=data_dir,
            question_bank_dir=question_bank_dir,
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

            # 2. tools/list 验证 6 个工具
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
                    "find_similar_questions",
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
            self.assertEqual(len(msgs[1]["result"]["tools"]), 6)
            self.assertEqual(msgs[2]["result"]["structuredContent"]["streakDays"], 6)
            self.assertEqual(msgs[3]["result"]["structuredContent"]["url"], "exampad://today")
            self.assertIn("基期与现期年份", msgs[4]["result"]["contents"][0]["text"])


def _build_synthetic_xingce_bank(parent_dir: Path) -> Path:
    """Create a synthetic local xingcezhenti fixture in a temp dir (never stored in repo)."""
    qb_root = parent_dir / "xingcezhenti_demo"
    data_dir = qb_root / "06-资料分析"
    quant_dir = qb_root / "04-数量关系"
    img_dir = qb_root / "90-图片" / "题目图"
    data_dir.mkdir(parents=True, exist_ok=True)
    quant_dir.mkdir(parents=True, exist_ok=True)
    img_dir.mkdir(parents=True, exist_ok=True)

    # Valid 1x1 PNG + an outside secret image above qb_root to verify traversal guard
    (img_dir / "chart_2025.png").write_bytes(SAMPLE_PNG_BYTES)
    (parent_dir / "outside_secret.png").write_bytes(SAMPLE_PNG_BYTES)
    (qb_root / "README.md").write_text("# Ignore README\n", encoding="utf-8")

    zl_md = """---
试卷: 2025年国考行测（副省级）真题
地区: 国考
年份: 2025
模块: 资料分析
题数: 2
---

## 材料 1

<p>2024年全国高技术制造业营业收入为 16.40 万亿元，同比增长 11.2%；&nbsp;2023年利润总额占比为 15.7%。</p>
<p><img src="../90-图片/题目图/chart_2025.png" alt="统计图" /></p>
<p><img src="../../outside_secret.png" alt="越界图" /></p>

### 第 1 题　<sub>qid 11226618 · 综合</sub>

2023年全国高技术制造业营业收入约为多少万亿元？

- **A**. 13.8
- **B**. 14.7 ✅
- **C**. 15.2
- **D**. 16.1

**答案**：B

**官方解析**

根据材料“2024年…同比增长 11.2%”，求 2023 年数值，可判定本题为基期计算问题。16.40 / (1 + 11.2%) ≈ 14.75。

### 第 2 题　<sub>qid 11226619 · 综合</sub>

2024年高技术制造业利润占比与上年相比变化约多少个百分点？

- **A**. 上升 0.7 个百分点 ✅
- **B**. 下降 0.7 个百分点
- **C**. 上升 1.4 个百分点
- **D**. 下降 1.4 个百分点

**答案**：A

**官方解析**

涉及两个年份比重差值，可判定本题为两期比重差问题。直接比较 a - b 判断方向。
"""
    (data_dir / "2025国考.md").write_text(zl_md, encoding="utf-8")

    qty_md = """---
试卷: 2024年省考真题卷
地区: 浙江
年份: 2024
模块: 数量关系
题数: 1
---

### 第 1 题　<sub>qid 22334455 · 综合</sub>

甲队单独完成工程需 12 天，乙队需 18 天，两队合作需要多少天？

- **A**. 6.5
- **B**. 7.2 ✅
- **C**. 8.0
- **D**. 9.0

**答案**：B

**官方解析**

给出各队单独完工时间，可判定本题为工程问题。赋值总量为 36。
"""
    (quant_dir / "2024浙江.md").write_text(qty_md, encoding="utf-8")
    return qb_root


class QuestionBankTestCase(unittest.TestCase):
    def _start_hub(
        self,
        data_dir: str,
        qb_dir: str = "",
        token: str = "qb-secret-token-7788",
    ) -> tuple[gw.GatewayHTTPServer, str, dict[str, str]]:
        cfg = gw.GatewayConfig(
            host="127.0.0.1",
            port=0,
            token=token,
            auth_required=True,
            data_dir=data_dir,
            question_bank_dir=qb_dir,
            env={},
        )
        srv = gw.create_server(cfg, subprocess_runner=subprocess.run)
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        host, port = srv.server_address
        return srv, f"http://{host}:{port}", {"Authorization": f"Bearer {token}"}

    def test_xingce_markdown_parser_materials_security_and_cache(self) -> None:
        from question_bank import XingceQuestionBank

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            qb_root = _build_synthetic_xingce_bank(tmp_path)
            cache_file = tmp_path / "hub_data" / "question_bank_index.json"

            qb = XingceQuestionBank(root_dir=qb_root, cache_path=cache_file)
            self.assertTrue(qb.available)
            self.assertTrue(cache_file.is_file())

            stats = qb.get_stats()
            self.assertEqual(stats["total_papers"], 2)
            self.assertEqual(stats["total_questions"], 3)
            self.assertEqual(stats["modules"]["资料分析"], 2)
            self.assertEqual(stats["modules"]["数量关系"], 1)

            res = qb.find_similar(
                module="资料分析",
                question_type="两期比重差",
                exclude_qids=["11226618"],
                count=2,
                include_images=True,
            )
            self.assertTrue(res["available"])
            self.assertEqual(res["matched_count"], 1)
            q = res["questions"][0]
            self.assertEqual(q["qid"], "11226619")
            self.assertEqual(q["question_type"], "两期比重差")
            self.assertIn("16.40 万亿元", q["material_text"])
            self.assertNotIn("<p>", q["material_text"])
            # Path traversal image ../../outside_secret.png must be rejected -> only 1 safe chart image
            self.assertEqual(len(q["material_images"]), 1)
            self.assertTrue(q["material_images"][0].startswith("data:image/png;base64,"))
            # Spoiler ✅ must be stripped from options
            self.assertNotIn("✅", q["options"]["A"])
            self.assertEqual(q["answer"], "A")

            # Verify warm reload from persistent index cache works
            qb_reloaded = XingceQuestionBank(root_dir=qb_root, cache_path=cache_file)
            self.assertTrue(qb_reloaded.available)
            self.assertEqual(qb_reloaded.get_stats()["total_questions"], 3)

    def test_question_bank_rest_endpoints_and_type_mastery_sync(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            data_dir = str(tmp_path / "hub_data")

            # 1. 未挂载真题库时优雅返回 available=False 与引导信息
            _, empty_url, empty_hdr = self._start_hub(data_dir, qb_dir="")
            code_oa, schema = _http_request(f"{empty_url}/openapi.json")
            self.assertEqual(code_oa, 200)
            self.assertIn("/api/v1/question-bank/stats", schema["paths"])
            self.assertIn("/api/v1/question-bank/similar", schema["paths"])

            c_st_empty, st_empty = _http_request(f"{empty_url}/api/v1/question-bank/stats", headers=empty_hdr)
            self.assertEqual(c_st_empty, 200)
            self.assertFalse(st_empty["available"])
            self.assertIn("xingcezhenti", st_empty["setup_hint"])

            c_sim_empty, sim_empty = _http_request(
                f"{empty_url}/api/v1/question-bank/similar",
                method="POST",
                headers=empty_hdr,
                json_body={"module": "资料分析", "question_type": "基期计算"},
            )
            self.assertEqual(c_sim_empty, 200)
            self.assertFalse(sim_empty["available"])
            self.assertEqual(sim_empty["questions"], [])
            self.assertIn("xingcezhenti", sim_empty["setup_hint"])

            # 2. 挂载真题库 + 同步 typeMastery & voiceDiscussions
            qb_root = _build_synthetic_xingce_bank(tmp_path)
            _, qb_url, qb_hdr = self._start_hub(str(tmp_path / "hub_data_2"), qb_dir=str(qb_root))

            c_st, st = _http_request(f"{qb_url}/api/v1/question-bank/stats", headers=qb_hdr)
            self.assertEqual(c_st, 200)
            self.assertTrue(st["available"])
            self.assertEqual(st["total_questions"], 3)

            c_sim, sim = _http_request(
                f"{qb_url}/api/v1/question-bank/similar",
                method="POST",
                headers=qb_hdr,
                json_body={
                    "module": "数量关系",
                    "question_type": "工程问题",
                    "keywords": ["甲队"],
                    "exclude_qids": [],
                    "count": 3,
                    "include_images": True,
                },
            )
            self.assertEqual(c_sim, 200)
            self.assertTrue(sim["available"])
            self.assertEqual(sim["matched_count"], 1)
            self.assertEqual(sim["questions"][0]["qid"], "22334455")
            self.assertEqual(sim["questions"][0]["question_type"], "工程问题")

            sync_payload = _sample_sync_snapshot()
            sync_payload["dueReviewCount"] = 3
            sync_payload["latestAccuracyPercent"] = 60.0
            sync_payload["typeMastery"] = [
                {
                    "id": "资料分析::两期比重差",
                    "module": "资料分析",
                    "questionType": "两期比重差",
                    "status": "retesting",
                    "retestRound": 1,
                    "usedBankQids": ["11226619"],
                    "keyInsights": "注意跳过 secret token Bearer qb-secret-token-7788",
                }
            ]
            sync_payload["voiceDiscussions"] = [
                {
                    "id": "vd_001",
                    "questionType": "两期比重差",
                    "transcript": "先标 24->25 箭头看方向",
                    "aiDiagnosis": "【核心题型】资料分析 · 两期比重差",
                }
            ]
            c_sync, sync_res = _http_request(
                f"{qb_url}/api/v1/sync",
                method="POST",
                headers=qb_hdr,
                json_body=sync_payload,
            )
            self.assertEqual(c_sync, 200)
            self.assertEqual(sync_res["typeMasteryCount"], 1)
            self.assertEqual(sync_res["voiceDiscussionsCount"], 1)

            c_mem, mem = _http_request(f"{qb_url}/api/v1/memory", headers=qb_hdr)
            self.assertEqual(c_mem, 200)
            self.assertEqual(len(mem["typeMastery"]), 1)
            self.assertEqual(mem["typeMastery"][0]["questionType"], "两期比重差")
            self.assertNotIn("qb-secret-token-7788", json.dumps(mem, ensure_ascii=False))
            self.assertEqual(len(mem["voiceDiscussions"]), 1)

    def test_mcp_find_similar_questions_http_and_stdio(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            data_dir = str(tmp_path / "hub_data")
            qb_root = _build_synthetic_xingce_bank(tmp_path)
            _, base_url, auth_hdr = self._start_hub(data_dir, qb_dir=str(qb_root))

            c_call, res = _http_request(
                f"{base_url}/mcp",
                method="POST",
                headers=auth_hdr,
                json_body={
                    "jsonrpc": "2.0",
                    "id": 99,
                    "method": "tools/call",
                    "params": {
                        "name": "find_similar_questions",
                        "arguments": {
                            "module": "资料分析",
                            "question_type": "基期计算",
                            "count": 2,
                            "include_images": True,
                        },
                    },
                },
            )
            self.assertEqual(c_call, 200)
            self.assertFalse(res["result"]["isError"])
            sc = res["result"]["structuredContent"]
            self.assertTrue(sc["available"])
            self.assertEqual(sc["questions"][0]["qid"], "11226618")
            self.assertIn("16.40 万亿元", sc["questions"][0]["material_text"])

            # stdio end-to-end with --question-bank-dir
            stdio_script = GATEWAY_DIR / "mcp_stdio.py"
            requests = [
                {"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
                {
                    "jsonrpc": "2.0",
                    "id": 2,
                    "method": "tools/call",
                    "params": {
                        "name": "find_similar_questions",
                        "arguments": {"module": "资料分析", "question_type": "两期比重差", "include_images": False},
                    },
                },
            ]
            stdin_payload = ("\n".join(json.dumps(r, ensure_ascii=False) for r in requests) + "\n").encode("utf-8")
            proc = subprocess.run(
                [sys.executable, "-B", str(stdio_script), "--data-dir", data_dir, "--question-bank-dir", str(qb_root)],
                input=stdin_payload,
                capture_output=True,
                shell=False,
                timeout=15,
            )
            self.assertEqual(proc.returncode, 0, msg=proc.stderr.decode("utf-8", errors="replace"))
            msgs = [json.loads(ln) for ln in proc.stdout.decode("utf-8").splitlines() if ln.strip()]
            self.assertEqual(len(msgs), 2)
            self.assertEqual(len(msgs[0]["result"]["tools"]), 6)
            self.assertEqual(msgs[1]["result"]["structuredContent"]["questions"][0]["qid"], "11226619")
            self.assertEqual(msgs[1]["result"]["structuredContent"]["questions"][0]["material_images"], [])

    def test_stem_lines_starting_with_abcd_not_misclassified_as_options_and_ttl_cache(self) -> None:
        from question_bank import XingceQuestionBank, parse_markdown_paper

        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            mod_dir = tmp_path / "01-数量关系"
            mod_dir.mkdir(parents=True)
            md_file = mod_dir / "2026-stem-edge.md"
            md_file.write_text(
                "---\n试卷: 2026 题干边界测试卷\n年份: 2026\n地区: 国考\n模块: 数量关系\n---\n\n"
                "### 第 1 题 <sub>qid 99887701</sub>\n\n"
                "A、B两地相距 360 千米，甲乙相向而行。\n"
                "CPI同比上涨 2.1%，同时测算显示：\n"
                "AI技术与 C919 产能协同提升效率 20%，问相遇时间多少小时？\n\n"
                "- **A** 2小时\n"
                "- B 3小时 ✅\n"
                "**C**、4小时\n"
                "D) 5小时\n\n"
                "**答案**：B\n"
                "**官方解析**：本题属于行程问题。\n",
                encoding="utf-8",
            )

            qs = parse_markdown_paper(md_file, tmp_path)
            self.assertEqual(len(qs), 1)
            q = qs[0]
            self.assertIn("A、B两地相距 360 千米", q["stem"])
            self.assertIn("CPI同比上涨 2.1%", q["stem"])
            self.assertIn("AI技术与 C919 产能协同提升效率 20%", q["stem"])
            self.assertEqual(q["options"], {"A": "2小时", "B": "3小时", "C": "4小时", "D": "5小时"})
            self.assertEqual(q["answer"], "B")

            # Verify 15s TTL throttle skips repeated rglob/stat inside window
            qb = XingceQuestionBank(root_dir=tmp_path, cache_path=tmp_path / "cache.json", scan_ttl_sec=15.0)
            calls = 0
            orig_iter = qb._iter_markdown_files

            def counted_iter():
                nonlocal calls
                calls += 1
                return orig_iter()

            qb._iter_markdown_files = counted_iter  # type: ignore[method-assign]
            _ = qb.get_stats()
            _ = qb.find_similar(module="数量关系", question_type="行程问题")
            self.assertEqual(calls, 0)


if __name__ == "__main__":
    unittest.main()
