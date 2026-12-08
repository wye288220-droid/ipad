#!/usr/bin/env python3
"""ExamPad CLI subscription gateway (pure Python 3 stdlib, zero third-party deps)."""

from __future__ import annotations

import argparse
import base64
import binascii
import hmac
import json
import os
import platform
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import time
import uuid
from dataclasses import dataclass, field
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Callable, Mapping, Sequence
from urllib.parse import parse_qs, unquote, urlsplit

from hub_core import (
    HUB_VERSION,
    MAX_SYNC_BODY_BYTES,
    ExamPadMCPHandler,
    HubDataStore,
    build_openapi_schema,
    default_hub_data_dir,
)
from question_bank import XingceQuestionBank

SUPPORTED_BACKENDS: tuple[str, ...] = ("codex", "gemini", "claude")
BACKEND_ENV_VARS: dict[str, str] = {b: f"EXAMPAD_{b.upper()}_BIN" for b in SUPPORTED_BACKENDS}
ALLOWED_IMAGE_MIMES: dict[str, str] = {
    "image/jpeg": ".jpg",
    "image/jpg": ".jpg",
    "image/png": ".png",
    "image/webp": ".webp",
    "image/gif": ".gif",
    "image/heic": ".heic",
}
DEFAULT_PORT = 8788
DEFAULT_TIMEOUT_SEC = 120
MAX_IMAGE_BYTES = 15 * 1024 * 1024
MAX_IMAGES_PER_REQUEST = 8
MAX_REQUEST_BODY_BYTES = 160 * 1024 * 1024

_DATA_URL_RE = re.compile(r"^data:([^;,]+);base64,(.+)$", re.DOTALL | re.IGNORECASE)
_BEARER_RE = re.compile(r"(Bearer\s+)[^\s,;\"']+", re.IGNORECASE)
_API_KEY_RE = re.compile(r"\b(?:sk-[A-Za-z0-9_-]{8,}|AIza[0-9A-Za-z_-]{16,})\b")


class GatewayHTTPError(Exception):
    """Structured HTTP error mapped to OpenAI-compatible JSON."""

    def __init__(self, status_code: int, message: str, error_type: str = "invalid_request_error", code: str = "gateway_error") -> None:
        super().__init__(message)
        self.status_code = status_code
        self.message = message
        self.error_type = error_type
        self.code = code


@dataclass(frozen=True)
class GatewayConfig:
    """Runtime configuration for CLI gateway."""

    host: str = "0.0.0.0"
    port: int = DEFAULT_PORT
    token: str = ""
    auth_required: bool = True
    token_generated: bool = False
    timeout_sec: int = DEFAULT_TIMEOUT_SEC
    preferred_default_backend: str = "auto"
    max_image_bytes: int = MAX_IMAGE_BYTES
    max_images: int = MAX_IMAGES_PER_REQUEST
    max_body_bytes: int = MAX_REQUEST_BODY_BYTES
    data_dir: str = ""
    question_bank_dir: str = ""
    env: Mapping[str, str] = field(default_factory=lambda: os.environ)


def redact_secrets(text: str, extra_secrets: Sequence[str] = ()) -> str:
    """Strip Bearer tokens and common API keys from error details/logs."""
    if not text:
        return text
    out = text
    for secret in extra_secrets:
        clean = secret.strip() if secret else ""
        if len(clean) >= 4:
            out = out.replace(clean, "***REDACTED***")
    return _API_KEY_RE.sub("***REDACTED***", _BEARER_RE.sub(r"\1***REDACTED***", out))


def resolve_cli_binary(backend: str, env: Mapping[str, str] | None = None) -> str | None:
    """Resolve official CLI binary path with env override and Windows .ps1 fallback."""
    if backend not in SUPPORTED_BACKENDS:
        return None
    environ = env if env is not None else os.environ
    override = environ.get(BACKEND_ENV_VARS[backend], "").strip()
    path_env = environ.get("PATH", "")
    if override:
        return os.path.abspath(override) if os.path.isfile(override) else shutil.which(override, path=path_env)

    resolved = shutil.which(backend, path=path_env)
    if resolved or os.name != "nt":
        return resolved
    for entry in path_env.split(os.pathsep):
        d = entry.strip().strip('"')
        if d and os.path.isfile(ps1 := os.path.join(d, f"{backend}.ps1")):
            return ps1
    return None


def detect_available_backends(env: Mapping[str, str] | None = None) -> dict[str, str]:
    """Detect available local CLIs among codex, gemini, claude."""
    return {b: p for b in SUPPORTED_BACKENDS if (p := resolve_cli_binary(b, env=env))}


def pick_default_backend(available: Sequence[str], preferred: str = "auto") -> str | None:
    """Select default backend by preference or priority order."""
    if preferred in available:
        return preferred
    return next((b for b in SUPPORTED_BACKENDS if b in available), None)


def build_cli_prefix(binary_path: str) -> list[str]:
    """Build cross-platform argv prefix without shell=True."""
    if binary_path.lower().endswith(".ps1"):
        ps = shutil.which("pwsh") or shutil.which("powershell.exe") or "powershell.exe"
        return [ps, "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", binary_path]
    return [binary_path]


def verify_bearer_token(header_value: str | None, expected_token: str) -> bool:
    """Constant-time check for Authorization: Bearer <token>."""
    if not expected_token:
        return True
    if not header_value:
        return False
    parts = header_value.strip().split(None, 1)
    if len(parts) != 2 or parts[0].lower() != "bearer":
        return False
    return hmac.compare_digest(parts[1].strip().encode("utf-8"), expected_token.encode("utf-8"))


def _decode_image_part(part: Mapping[str, Any], tmpdir: str, idx: int, max_bytes: int) -> str:
    raw_url = part.get("image_url")
    url = raw_url.get("url") if isinstance(raw_url, Mapping) else (raw_url if isinstance(raw_url, str) else part.get("url"))
    if not isinstance(url, str):
        raise GatewayHTTPError(400, "image_url requires a url string")
    m = _DATA_URL_RE.match(url.strip())
    if not m:
        raise GatewayHTTPError(400, "Only data:image/*;base64,... URLs are supported")
    ext = ALLOWED_IMAGE_MIMES.get(m.group(1).strip().lower())
    if not ext:
        raise GatewayHTTPError(400, f"Unsupported image MIME type: {m.group(1).strip()}")
    b64 = re.sub(r"\s+", "", m.group(2))
    if (len(b64) * 3) // 4 > max_bytes + 4:
        raise GatewayHTTPError(413, f"Image #{idx + 1} exceeds 15MB limit")
    try:
        raw = base64.b64decode(b64, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise GatewayHTTPError(400, f"Invalid base64 for image #{idx + 1}: {exc}") from exc
    if not raw or len(raw) > max_bytes:
        raise GatewayHTTPError(413 if raw else 400, f"Invalid or oversized image #{idx + 1}")
    out = os.path.join(tmpdir, f"img_{idx}{ext}")
    with open(out, "wb") as fh:
        fh.write(raw)
    return out


def parse_chat_messages(messages: Any, tmpdir: str, max_images: int = MAX_IMAGES_PER_REQUEST, max_image_bytes: int = MAX_IMAGE_BYTES) -> tuple[str, list[str]]:
    """Parse multimodal OpenAI messages into CLI prompt text and isolated temp images."""
    if not isinstance(messages, list) or not messages:
        raise GatewayHTTPError(400, "messages must be a non-empty array")
    sys_blocks: list[str] = []
    turns: list[tuple[str, str]] = []
    imgs: list[str] = []

    for msg in messages:
        if not isinstance(msg, Mapping):
            raise GatewayHTTPError(400, "Each message must be an object")
        role = str(msg.get("role") or "user").strip().lower()
        content = msg.get("content")
        texts: list[str] = []
        if isinstance(content, str):
            if content.strip():
                texts.append(content.strip())
        elif isinstance(content, list):
            for p in content:
                if not isinstance(p, Mapping):
                    raise GatewayHTTPError(400, "Each content part must be an object")
                pt = str(p.get("type") or "").strip().lower()
                if pt == "text":
                    if txt := str(p.get("text") or "").strip():
                        texts.append(txt)
                elif pt == "image_url":
                    if len(imgs) >= max_images:
                        raise GatewayHTTPError(400, f"At most {max_images} images per request")
                    imgs.append(_decode_image_part(p, tmpdir, len(imgs), max_image_bytes))
                else:
                    raise GatewayHTTPError(400, f"Unsupported part type: {pt or '(empty)'}")
        elif content is not None:
            raise GatewayHTTPError(400, "message.content must be string or array")

        merged = "\n".join(texts).strip()
        if merged:
            (sys_blocks if role == "system" else turns).append(merged if role == "system" else (role, merged))  # type: ignore[arg-type]

    if not turns and not sys_blocks and not imgs:
        raise GatewayHTTPError(400, "messages contain no text or images")

    parts: list[str] = []
    if sys_blocks:
        parts.append("[System / Memory Context]\n" + "\n\n".join(sys_blocks))
    if len(turns) > 1:
        parts.append("[Previous Turns]\n" + "\n\n".join(f"[{r}]: {t}" for r, t in turns[:-1]))
    if turns:
        lr, lt = turns[-1]
        parts.append(f"[Latest {lr}]\n{lt}")
    if imgs:
        parts.append("[Attached Images]\n" + ", ".join(os.path.basename(i) for i in imgs))
    return "\n\n".join(parts), imgs


def resolve_target_backend(payload: Mapping[str, Any], available: Mapping[str, str], preferred_default: str = "auto") -> tuple[str, str, str | None]:
    """Select backend CLI from cli_backend/model and optional explicit model override."""
    raw_b, raw_m = payload.get("cli_backend"), payload.get("model")
    req = str(raw_b if raw_b is not None else (raw_m or "auto")).strip().lower() or "auto"
    if req == "auto":
        chosen = pick_default_backend(list(available.keys()), preferred=preferred_default)
        if not chosen:
            raise GatewayHTTPError(503, "No available CLI detected (codex / gemini / claude)", "service_unavailable", "no_cli_available")
    elif req in SUPPORTED_BACKENDS:
        if req not in available:
            avail = ", ".join(available.keys()) or "none"
            raise GatewayHTTPError(503, f"Backend '{req}' unavailable; available: {avail}", "service_unavailable", "backend_unavailable")
        chosen = req
    else:
        raise GatewayHTTPError(400, f"Unsupported cli_backend: '{req}'", "invalid_request_error", "invalid_backend")

    explicit_model = raw_m.strip() if isinstance(raw_m, str) and raw_m.strip().lower() not in (*SUPPORTED_BACKENDS, "auto", "") else None
    return chosen, available[chosen], explicit_model


def build_backend_command(backend: str, binary_path: str, prompt_text: str, image_paths: Sequence[str], tmpdir: str, explicit_model: str | None = None) -> tuple[list[str], str, str | None]:
    """Build non-interactive argv (shell=False), stdin prompt, and optional output path."""
    prefix = build_cli_prefix(binary_path)
    if backend == "codex":
        out_file = os.path.join(tmpdir, "codex_last_message.txt")
        argv = [*prefix, "exec", "--skip-git-repo-check", "--ephemeral", "--color", "never", "-s", "read-only", "-C", tmpdir, "-o", out_file]
        if explicit_model:
            argv.extend(["-m", explicit_model])
        for img in image_paths:
            argv.extend(["-i", img])
        argv.append("-")
        return argv, prompt_text, out_file
    if backend == "gemini":
        argv = [*prefix, *(["-m", explicit_model] if explicit_model else []), "-p", "Answer from stdin prompt and attached images without editing files."]
        prompt = f"{' '.join('@' + os.path.basename(p) for p in image_paths)}\n\n{prompt_text}" if image_paths else prompt_text
        return argv, prompt, None
    if backend == "claude":
        argv = [*prefix, "-p", "--output-format", "text", *(["--model", explicit_model] if explicit_model else [])]
        prompt = f"{prompt_text}\n\nAttached image paths:\n" + "\n".join(f"- {p}" for p in image_paths) if image_paths else prompt_text
        return argv, prompt, None
    raise GatewayHTTPError(400, f"Unknown backend: {backend}")


def invoke_cli_backend(
    backend: str,
    binary_path: str,
    prompt_text: str,
    image_paths: Sequence[str],
    tmpdir: str,
    timeout_sec: int,
    secret_to_redact: str = "",
    explicit_model: str | None = None,
    runner: Callable[..., subprocess.CompletedProcess[bytes]] = subprocess.run,
) -> str:
    """Invoke target CLI with shell=False and redact secrets from all output."""
    argv, stdin_prompt, out_file = build_backend_command(backend, binary_path, prompt_text, image_paths, tmpdir, explicit_model)
    try:
        proc = runner(argv, input=stdin_prompt.encode("utf-8"), capture_output=True, shell=False, timeout=timeout_sec, cwd=tmpdir)
    except subprocess.TimeoutExpired as exc:
        raise GatewayHTTPError(504, f"CLI '{backend}' timed out after {timeout_sec}s", "timeout_error", "cli_timeout") from exc
    except OSError as exc:
        raise GatewayHTTPError(502, f"Failed to spawn '{backend}': {redact_secrets(str(exc), [secret_to_redact])}", "bad_gateway", "cli_spawn_failed") from exc

    stdout = proc.stdout.decode("utf-8", errors="replace").strip() if proc.stdout else ""
    stderr = proc.stderr.decode("utf-8", errors="replace").strip() if proc.stderr else ""
    file_out = ""
    if out_file and os.path.isfile(out_file):
        with open(out_file, "r", encoding="utf-8", errors="replace") as fh:
            file_out = fh.read().strip()
    if proc.returncode != 0:
        detail = redact_secrets((stderr or stdout or f"exit={proc.returncode}")[:600], [secret_to_redact])
        raise GatewayHTTPError(502, f"CLI '{backend}' failed (exit={proc.returncode}): {detail}", "bad_gateway", "cli_failed")
    reply = file_out or stdout
    if not reply:
        raise GatewayHTTPError(502, f"CLI '{backend}' returned empty output", "bad_gateway", "empty_cli_output")
    return redact_secrets(reply, [secret_to_redact])


class GatewayHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, server_address: tuple[str, int], config: GatewayConfig, subprocess_runner: Callable[..., subprocess.CompletedProcess[bytes]] = subprocess.run) -> None:
        self.config = config
        self.subprocess_runner = subprocess_runner
        resolved_data_dir = config.data_dir or config.env.get("EXAMPAD_HUB_DATA_DIR", "").strip() or default_hub_data_dir()
        resolved_qb_dir = config.question_bank_dir or config.env.get("EXAMPAD_QUESTION_BANK_DIR", "").strip()
        self.hub_store = HubDataStore(data_dir=resolved_data_dir)
        self.question_bank = XingceQuestionBank(
            root_dir=resolved_qb_dir or None,
            cache_path=Path(resolved_data_dir) / "question_bank_index.json",
        )
        self.mcp_handler = ExamPadMCPHandler(self.hub_store, question_bank=self.question_bank)
        super().__init__(server_address, GatewayRequestHandler)


class GatewayRequestHandler(BaseHTTPRequestHandler):
    server: GatewayHTTPServer
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A003
        safe_args = [redact_secrets(str(a), [self.server.config.token]) for a in args]
        sys.stderr.write(f"[cli_gateway] {format % tuple(safe_args)}\n")

    def _send_json(self, status_code: int, payload: Any) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(status_code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_empty(self, status_code: int) -> None:
        self.send_response(status_code)
        self.send_header("Content-Length", "0")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()

    def _read_json_body(self, max_bytes: int) -> Any:
        raw_len = self.headers.get("Content-Length")
        if raw_len is None:
            raise GatewayHTTPError(411, "Missing Content-Length", code="length_required")
        try:
            length = int(raw_len)
        except ValueError as exc:
            raise GatewayHTTPError(400, "Invalid Content-Length", code="invalid_content_length") from exc
        if length <= 0 or length > max_bytes:
            raise GatewayHTTPError(413 if length > max_bytes else 400, "Invalid request body size", code="invalid_body_size")
        try:
            return json.loads(self.rfile.read(length).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as exc:
            raise GatewayHTTPError(400, f"Invalid JSON: {exc}", code="invalid_json") from exc

    @staticmethod
    def _parse_int_query(query: Mapping[str, list[str]], key: str, default: int) -> int:
        vals = query.get(key)
        if not vals or not vals[0].strip():
            return default
        try:
            return int(vals[0].strip())
        except ValueError as exc:
            raise GatewayHTTPError(400, f"Query parameter '{key}' must be an integer", code="invalid_query") from exc

    def _send_error_json(self, err: GatewayHTTPError) -> None:
        self._send_json(err.status_code, {"error": {"message": redact_secrets(err.message, [self.server.config.token]), "type": err.error_type, "code": err.code}})

    def _require_auth(self) -> None:
        cfg = self.server.config
        if cfg.auth_required and not verify_bearer_token(self.headers.get("Authorization"), cfg.token):
            raise GatewayHTTPError(HTTPStatus.UNAUTHORIZED, "Missing or invalid Bearer token", "authentication_error", "invalid_token")

    def do_GET(self) -> None:  # noqa: N802
        try:
            parsed = urlsplit(self.path)
            path = parsed.path
            query = parse_qs(parsed.query, keep_blank_values=False)

            if path == "/openapi.json":
                host_hdr = (self.headers.get("Host") or "").strip()
                proto_hdr = (self.headers.get("X-Forwarded-Proto") or "http").split(",")[0].strip() or "http"
                server_url = f"{proto_hdr}://{host_hdr}" if host_hdr else f"http://127.0.0.1:{self.server.server_address[1]}"
                self._send_json(200, build_openapi_schema(server_url))
                return

            if path == "/health":
                self._require_auth()
                cfg = self.server.config
                avail = list(detect_available_backends(env=cfg.env).keys())
                self._send_json(200, {
                    "status": "ok",
                    "hub_version": HUB_VERSION,
                    "available_backends": avail,
                    "default_backend": pick_default_backend(avail, preferred=cfg.preferred_default_backend) or "",
                    "auth_required": cfg.auth_required,
                    "platform": platform.system().lower(),
                })
                return

            if path == "/api/v1/today":
                self._require_auth()
                self._send_json(200, self.server.hub_store.get_today_task())
                return

            if path == "/api/v1/dashboard":
                self._require_auth()
                days = self._parse_int_query(query, "days", 28)
                self._send_json(200, self.server.hub_store.get_study_dashboard(days=days))
                return

            if path == "/api/v1/memory":
                self._require_auth()
                module = query.get("module", [None])[0]
                limit = self._parse_int_query(query, "limit", 50)
                self._send_json(200, self.server.hub_store.get_mistakes_and_memory(module=module, limit=limit))
                return

            if path == "/api/v1/sessions":
                self._require_auth()
                limit = self._parse_int_query(query, "limit", 20)
                self._send_json(200, self.server.hub_store.list_sessions(limit=limit))
                return

            if path.startswith("/api/v1/sessions/"):
                self._require_auth()
                session_id = unquote(path[len("/api/v1/sessions/"):]).strip()
                if not session_id:
                    raise GatewayHTTPError(400, "Missing session_id", code="invalid_request")
                detail = self.server.hub_store.get_session_detail(session_id=session_id)
                if detail is None:
                    raise GatewayHTTPError(404, f"Session '{session_id}' not found", code="not_found")
                self._send_json(200, detail)
                return

            if path == "/api/v1/launch-link":
                self._require_auth()
                action = query.get("action", ["continue"])[0]
                paper = query.get("paper", [None])[0]
                question = query.get("question", [None])[0]
                chat_raw = (query.get("chat", ["0"])[0] or "0").strip().lower()
                chat = chat_raw in ("1", "true", "yes")
                try:
                    link_payload = self.server.hub_store.build_launch_link_payload(
                        action=action,
                        paper=paper,
                        question=question,
                        chat=chat,
                    )
                except ValueError as exc:
                    raise GatewayHTTPError(400, str(exc), code="invalid_action") from exc
                self._send_json(200, link_payload)
                return

            if path == "/api/v1/question-bank/stats":
                self._require_auth()
                self._send_json(200, self.server.question_bank.get_stats())
                return

            raise GatewayHTTPError(404, f"Unknown path: {path}", code="not_found")
        except GatewayHTTPError as err:
            self._send_error_json(err)
        except Exception as exc:  # noqa: BLE001
            self._send_error_json(GatewayHTTPError(500, f"Internal error: {exc}", "server_error"))

    def do_POST(self) -> None:  # noqa: N802
        try:
            path = urlsplit(self.path).path
            self._require_auth()
            cfg = self.server.config

            if path == "/api/v1/sync":
                payload = self._read_json_body(MAX_SYNC_BODY_BYTES)
                if not isinstance(payload, Mapping):
                    raise GatewayHTTPError(400, "JSON body must be an object", code="invalid_json")
                result = self.server.hub_store.save_snapshot(
                    payload,
                    redact_fn=lambda s: redact_secrets(s, [cfg.token]),
                )
                self._send_json(200, result)
                return

            if path == "/mcp":
                payload = self._read_json_body(MAX_SYNC_BODY_BYTES)
                if isinstance(payload, list):
                    responses = [
                        res
                        for item in payload
                        if (res := self.server.mcp_handler.handle_payload(item)) is not None
                    ]
                    if not responses:
                        self._send_empty(202)
                    else:
                        self._send_json(200, responses)
                    return
                res = self.server.mcp_handler.handle_payload(payload)
                if res is None:
                    self._send_empty(202)
                else:
                    self._send_json(200, res)
                return

            if path == "/api/v1/question-bank/similar":
                payload = self._read_json_body(MAX_SYNC_BODY_BYTES)
                if not isinstance(payload, Mapping):
                    raise GatewayHTTPError(400, "JSON body must be an object", code="invalid_json")
                raw_mod = payload.get("module")
                raw_qtype = payload.get("question_type")
                raw_kw = payload.get("keywords")
                raw_ex = payload.get("exclude_qids")
                raw_count = payload.get("count", 3)
                try:
                    count_val = int(raw_count)
                except (TypeError, ValueError) as exc:
                    raise GatewayHTTPError(400, "Field 'count' must be an integer", code="invalid_request") from exc
                raw_img = payload.get("include_images", True)
                include_images = raw_img if isinstance(raw_img, bool) else str(raw_img).strip().lower() in ("1", "true", "yes")
                result = self.server.question_bank.find_similar(
                    module=str(raw_mod) if raw_mod is not None else None,
                    question_type=str(raw_qtype) if raw_qtype is not None else None,
                    keywords=[str(k) for k in raw_kw] if isinstance(raw_kw, list) else None,
                    exclude_qids=[str(x) for x in raw_ex] if isinstance(raw_ex, list) else None,
                    count=count_val,
                    include_images=include_images,
                )
                self._send_json(200, result)
                return

            if path != "/v1/chat/completions":
                raise GatewayHTTPError(404, f"Unknown path: {path}", code="not_found")

            payload = self._read_json_body(cfg.max_body_bytes)
            if not isinstance(payload, Mapping):
                raise GatewayHTTPError(400, "JSON body must be an object", code="invalid_json")

            available = detect_available_backends(env=cfg.env)
            backend, bin_path, exp_model = resolve_target_backend(payload, available, cfg.preferred_default_backend)
            with tempfile.TemporaryDirectory(prefix="exampad_gw_") as tmpdir:
                prompt, imgs = parse_chat_messages(payload.get("messages"), tmpdir, cfg.max_images, cfg.max_image_bytes)
                reply = invoke_cli_backend(backend, bin_path, prompt, imgs, tmpdir, cfg.timeout_sec, cfg.token, exp_model, self.server.subprocess_runner)

            self._send_json(200, {
                "id": f"chatcmpl-{uuid.uuid4().hex[:16]}",
                "object": "chat.completion",
                "created": int(time.time()),
                "model": backend,
                "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
            })
        except GatewayHTTPError as err:
            self._send_error_json(err)
        except Exception as exc:  # noqa: BLE001
            self._send_error_json(GatewayHTTPError(500, f"Internal error: {exc}", "server_error"))


def resolve_gateway_config(argv: Sequence[str] | None = None, env: Mapping[str, str] | None = None) -> GatewayConfig:
    """Parse CLI args and environment variables into GatewayConfig."""
    environ = env if env is not None else os.environ
    try:
        default_port = int(environ.get("EXAMPAD_GATEWAY_PORT", "").strip() or DEFAULT_PORT)
    except ValueError:
        default_port = DEFAULT_PORT
    p = argparse.ArgumentParser(description="ExamPad cross-platform CLI subscription gateway")
    p.add_argument("--host", default="0.0.0.0", help="Bind host (default 0.0.0.0)")
    p.add_argument("--port", type=int, default=default_port, help="Bind port (default 8788)")
    p.add_argument("--token", default="", help="Bearer auth token (or EXAMPAD_GATEWAY_TOKEN)")
    p.add_argument("--allow-no-auth", action="store_true", help="Disable auth check (trusted LAN debug only)")
    p.add_argument("--timeout", type=int, default=DEFAULT_TIMEOUT_SEC, help="CLI timeout in seconds (default 120)")
    p.add_argument("--default-backend", choices=("auto", *SUPPORTED_BACKENDS), default="auto", help="Default backend")
    p.add_argument("--data-dir", default="", help="Hub snapshot persistence dir (or EXAMPAD_HUB_DATA_DIR)")
    p.add_argument("--question-bank-dir", default="", help="Local ERRRC/xingcezhenti dir (or EXAMPAD_QUESTION_BANK_DIR)")
    args = p.parse_args(argv)

    auth_req = not bool(args.allow_no_auth)
    token = args.token.strip() or environ.get("EXAMPAD_GATEWAY_TOKEN", "").strip() if auth_req else ""
    generated = False
    if auth_req and not token:
        token, generated = secrets.token_urlsafe(24), True
    data_dir = args.data_dir.strip() or environ.get("EXAMPAD_HUB_DATA_DIR", "").strip() or default_hub_data_dir()
    qb_dir = args.question_bank_dir.strip() or environ.get("EXAMPAD_QUESTION_BANK_DIR", "").strip()
    return GatewayConfig(host=args.host, port=args.port, token=token, auth_required=auth_req, token_generated=generated, timeout_sec=max(5, int(args.timeout)), preferred_default_backend=args.default_backend, data_dir=data_dir, question_bank_dir=qb_dir, env=environ)


def create_server(config: GatewayConfig, subprocess_runner: Callable[..., subprocess.CompletedProcess[bytes]] = subprocess.run) -> GatewayHTTPServer:
    return GatewayHTTPServer((config.host, config.port), config=config, subprocess_runner=subprocess_runner)


def _guess_lan_ipv4() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 80))
        return str(s.getsockname()[0])
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


def main(argv: Sequence[str] | None = None) -> int:
    cfg = resolve_gateway_config(argv=argv)
    avail = detect_available_backends(env=cfg.env)
    srv = create_server(cfg)
    ip = _guess_lan_ipv4() if cfg.host == "0.0.0.0" else cfg.host
    bound_port = srv.server_address[1]
    auth_desc = f"Random token (printed once): {cfg.token}" if cfg.token_generated else ("Enabled" if cfg.auth_required else "Disabled (--allow-no-auth)")
    qb_stats = srv.question_bank.get_stats()
    qb_desc = (
        f"Loaded {qb_stats['total_questions']} questions ({qb_stats['total_papers']} papers)"
        if qb_stats["available"]
        else "Not mounted (pass --question-bank-dir or EXAMPAD_QUESTION_BANK_DIR)"
    )
    print(
        f"=== ExamPad Hub Gateway ===\n"
        f"Listen  : http://{cfg.host}:{bound_port}\n"
        f"iPad    : http://{ip}:{bound_port}\n"
        f"MCP     : http://{ip}:{bound_port}/mcp\n"
        f"OpenAPI : http://{ip}:{bound_port}/openapi.json\n"
        f"DataDir : {srv.hub_store.data_dir}\n"
        f"QBank   : {qb_desc}\n"
        f"CLIs    : {', '.join(avail) or 'none'}\n"
        f"Auth    : {auth_desc}",
        flush=True,
    )
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down gateway...", flush=True)
    finally:
        srv.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
