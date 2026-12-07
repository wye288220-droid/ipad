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
    json_body: dict[str, Any] | None = None,
) -> tuple[int, dict[str, Any]]:
    data = json.dumps(json_body).encode("utf-8") if json_body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    if json_body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as err:
        return err.code, json.loads(err.read().decode("utf-8"))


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


if __name__ == "__main__":
    unittest.main()
