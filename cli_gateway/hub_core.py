#!/usr/bin/env python3
"""ExamPad Hub core store, REST query builders, OpenAPI 3.1 schema, and MCP handler."""

from __future__ import annotations

import json
import os
import re
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Callable, Mapping
from urllib.parse import urlencode

from question_bank import SETUP_HINT_TEXT, XingceQuestionBank

MAX_SYNC_BODY_BYTES = 10 * 1024 * 1024  # 10 MB
HUB_VERSION = "1.7.0"
SUPPORTED_MCP_VERSIONS: tuple[str, ...] = ("2025-03-26", "2024-11-05")
SUPPORTED_LAUNCH_ACTIONS: tuple[str, ...] = ("continue", "today", "open", "dashboard", "models")

_SENSITIVE_FIELD_NAMES: frozenset[str] = frozenset(
    {
        "apikey",
        "api_key",
        "gatewaytoken",
        "gateway_token",
        "bearertoken",
        "bearer_token",
        "authorization",
        "password",
        "secret",
        "token",
        "access_token",
        "refresh_token",
    }
)
_QUERY_BEARER_RE = re.compile(r"(Bearer\s+)[^\s,;\"']+", re.IGNORECASE)
_QUERY_KEY_RE = re.compile(r"\b(?:sk-[A-Za-z0-9_-]{8,}|AIza[0-9A-Za-z_-]{16,})\b")


def default_hub_data_dir() -> str:
    return str(Path(__file__).resolve().parent / "hub_data")


def _default_redact(text: str, extra_secrets: tuple[str, ...] = ()) -> str:
    if not text:
        return text
    out = text
    for sec in extra_secrets:
        clean = sec.strip() if sec else ""
        if len(clean) >= 4:
            out = out.replace(clean, "***REDACTED***")
    return _QUERY_KEY_RE.sub("***REDACTED***", _QUERY_BEARER_RE.sub(r"\1***REDACTED***", out))


def sanitize_value(
    value: Any,
    redact_fn: Callable[[str], str] = _default_redact,
) -> Any:
    """Recursively strip sensitive key names and redact secret patterns from values."""
    if isinstance(value, Mapping):
        cleaned: dict[str, Any] = {}
        for k, v in value.items():
            key_str = str(k)
            if key_str.strip().lower() in _SENSITIVE_FIELD_NAMES:
                continue
            cleaned[key_str] = sanitize_value(v, redact_fn=redact_fn)
        return cleaned
    if isinstance(value, list):
        return [sanitize_value(item, redact_fn=redact_fn) for item in value]
    if isinstance(value, str):
        return redact_fn(value)
    return value


def _to_int(val: Any, default: int = 0) -> int:
    try:
        return int(val)
    except (TypeError, ValueError):
        return default


def _to_bool(val: Any, default: bool = False) -> bool:
    if isinstance(val, bool):
        return val
    if isinstance(val, str):
        return val.strip().lower() in ("1", "true", "yes")
    if isinstance(val, (int, float)):
        return bool(val)
    return default


def normalize_snapshot(
    raw: Mapping[str, Any],
    redact_fn: Callable[[str], str] = _default_redact,
) -> dict[str, Any]:
    """Validate and normalize iPad StudySyncSnapshot JSON into sanitized canonical form."""
    sanitized = sanitize_value(dict(raw), redact_fn=redact_fn)
    if not isinstance(sanitized, dict):
        raise ValueError("Snapshot payload must be a JSON object")

    heatmap = sanitized.get("dailyHeatmap28d")
    modules = sanitized.get("moduleBreakdown")
    trends = sanitized.get("trendSeries")
    sessions = sanitized.get("recentSessions")
    mistakes = sanitized.get("mistakes")
    threads = sanitized.get("recentThreads")
    launch_urls = sanitized.get("launchUrls")
    type_mastery = sanitized.get("typeMastery")
    voice_discussions = sanitized.get("voiceDiscussions")

    latest_hash = sanitized.get("latestPaperHash")
    latest_title = sanitized.get("latestPaperTitle")
    latest_q = sanitized.get("latestQuestionId")

    raw_due = sanitized.get("dueReviewCount")
    raw_acc = sanitized.get("latestAccuracyPercent")
    due_review_count = max(0, _to_int(raw_due, 0)) if raw_due is not None else None
    latest_acc: float | None = None
    if raw_acc is not None:
        try:
            latest_acc = round(float(raw_acc), 2)
        except (TypeError, ValueError):
            latest_acc = None

    if isinstance(type_mastery, list):
        norm_type_mastery: Any = type_mastery
    elif isinstance(type_mastery, dict):
        norm_type_mastery = type_mastery
    else:
        norm_type_mastery = []

    norm: dict[str, Any] = {
        "schemaVersion": _to_int(sanitized.get("schemaVersion"), 1),
        "updatedAt": _to_int(sanitized.get("updatedAt"), int(time.time() * 1000)),
        "streakDays": max(0, _to_int(sanitized.get("streakDays"), 0)),
        "checkedInToday": _to_bool(sanitized.get("checkedInToday"), False),
        "totalSessions": max(0, _to_int(sanitized.get("totalSessions"), 0)),
        "totalStudyMinutes": max(0, _to_int(sanitized.get("totalStudyMinutes"), 0)),
        "todayCompletedSessions": max(0, _to_int(sanitized.get("todayCompletedSessions"), 0)),
        "todayGoalSessions": max(1, _to_int(sanitized.get("todayGoalSessions"), 1)),
        "latestPaperHash": str(latest_hash) if latest_hash else None,
        "latestPaperTitle": str(latest_title) if latest_title else None,
        "latestQuestionId": str(latest_q) if latest_q else None,
        "dailyHeatmap28d": heatmap if isinstance(heatmap, list) else [],
        "moduleBreakdown": modules if isinstance(modules, list) else [],
        "trendSeries": trends if isinstance(trends, dict) else {},
        "recentSessions": sessions if isinstance(sessions, list) else [],
        "mistakes": mistakes if isinstance(mistakes, list) else [],
        "learnerMemoryMarkdown": str(sanitized.get("learnerMemoryMarkdown") or ""),
        "recentThreads": threads if isinstance(threads, list) else [],
        "typeMastery": norm_type_mastery,
        "voiceDiscussions": voice_discussions if isinstance(voice_discussions, list) else [],
        "dueReviewCount": due_review_count,
        "latestAccuracyPercent": latest_acc,
        "launchUrls": launch_urls if isinstance(launch_urls, dict) else {},
    }

    # Ensure core launchUrls are always present cleanly
    norm_urls = dict(norm["launchUrls"])
    norm_urls.setdefault("continue", "exampad://continue")
    norm_urls.setdefault("today", "exampad://today")
    norm_urls.setdefault("dashboard", "exampad://dashboard")
    if "latestQuestion" not in norm_urls:
        norm_urls["latestQuestion"] = build_launch_url(
            "open",
            paper=norm["latestPaperHash"],
            question=norm["latestQuestionId"],
            chat=True,
        )
    norm["launchUrls"] = norm_urls
    return norm


def build_launch_url(
    action: str,
    paper: str | None = None,
    question: str | None = None,
    chat: bool = False,
) -> str:
    """Build canonical exampad:// Deep Link matching iOS DeepLinkRouter."""
    act = (action or "").strip().lower()
    if act not in SUPPORTED_LAUNCH_ACTIONS:
        raise ValueError(f"Unsupported launch action '{action}'; expected one of: {', '.join(SUPPORTED_LAUNCH_ACTIONS)}")
    if act != "open":
        return f"exampad://{act}"

    params: list[tuple[str, str]] = []
    if paper and str(paper).strip():
        params.append(("paper", str(paper).strip()))
    if question and str(question).strip():
        params.append(("question", str(question).strip()))
    if chat:
        params.append(("chat", "1"))
    if not params:
        return "exampad://open"
    return f"exampad://open?{urlencode(params)}"


class HubDataStore:
    """Thread-safe atomic JSON persistence store for ExamPad Hub snapshots."""

    def __init__(self, data_dir: str | Path | None = None) -> None:
        base = str(data_dir).strip() if data_dir else ""
        self.data_dir = Path(base or os.environ.get("EXAMPAD_HUB_DATA_DIR", "").strip() or default_hub_data_dir())
        self.snapshot_path = self.data_dir / "snapshot.json"
        self._lock = threading.Lock()

    def save_snapshot(
        self,
        raw_snapshot: Mapping[str, Any],
        redact_fn: Callable[[str], str] = _default_redact,
    ) -> dict[str, Any]:
        normalized = normalize_snapshot(raw_snapshot, redact_fn=redact_fn)
        received_at = int(time.time() * 1000)
        envelope = {
            "receivedAt": received_at,
            "snapshot": normalized,
        }
        serialized = json.dumps(envelope, ensure_ascii=False, indent=2).encode("utf-8")

        with self._lock:
            self.data_dir.mkdir(parents=True, exist_ok=True)
            fd, tmp_path = tempfile.mkstemp(prefix=".snapshot_", suffix=".tmp", dir=str(self.data_dir))
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(serialized)
                    fh.flush()
                    os.fsync(fh.fileno())
                os.replace(tmp_path, self.snapshot_path)
            except BaseException:
                if os.path.exists(tmp_path):
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                raise

        return {
            "status": "ok",
            "receivedAt": received_at,
            "sessions": normalized["totalSessions"],
            "mistakes": len(normalized["mistakes"]),
            "threads": len(normalized["recentThreads"]),
            "typeMasteryCount": len(normalized["typeMastery"]),
            "voiceDiscussionsCount": len(normalized["voiceDiscussions"]),
        }

    def load_envelope(self) -> dict[str, Any] | None:
        with self._lock:
            if not self.snapshot_path.is_file():
                return None
            try:
                raw = json.loads(self.snapshot_path.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError):
                return None
        if not isinstance(raw, dict) or not isinstance(raw.get("snapshot"), dict):
            return None
        return raw

    def _snapshot_or_empty(self) -> tuple[bool, int | None, dict[str, Any]]:
        env = self.load_envelope()
        if not env:
            return (
                False,
                None,
                normalize_snapshot({}),
            )
        return True, _to_int(env.get("receivedAt"), 0) or None, normalize_snapshot(env["snapshot"])

    # MARK: - Shared Domain Queries (used by both REST API and MCP tools/resources)

    def get_today_task(self) -> dict[str, Any]:
        synced, received_at, snap = self._snapshot_or_empty()
        completed = snap["todayCompletedSessions"]
        goal = snap["todayGoalSessions"]
        remaining = max(0, goal - completed)

        pending_tasks: list[dict[str, Any]] = []
        if not synced:
            pending_tasks.append(
                {
                    "type": "sync_required",
                    "title": "等待 iPad 端首次同步数据",
                    "detail": "请在 ExamPad「模型与记忆 -> 跨助手数据互联」开启自动同步或点击「立即同步数据」。",
                    "launchUrl": "exampad://today",
                }
            )
        else:
            if remaining > 0 or not snap["checkedInToday"]:
                pending_tasks.append(
                    {
                        "type": "today_goal",
                        "title": f"完成今日刷题任务（已完成 {completed}/{goal} 场）",
                        "detail": "点击下方链接直达 ExamPad 今日任务做题画布。",
                        "launchUrl": snap["launchUrls"].get("today", "exampad://today"),
                    }
                )
            in_progress = next((s for s in snap["recentSessions"] if s.get("status") == "进行中"), None)
            if in_progress:
                pending_tasks.append(
                    {
                        "type": "continue_session",
                        "title": f"继续未完成试卷：{in_progress.get('paperTitle') or in_progress.get('sessionId')}",
                        "detail": f"已用时 {max(1, _to_int(in_progress.get('durationSec')) // 60)} 分钟，已记录 {_to_int(in_progress.get('eventCount'))} 条书写事件。",
                        "launchUrl": snap["launchUrls"].get("continue", "exampad://continue"),
                    }
                )
            top_mod = snap["moduleBreakdown"][0] if snap["moduleBreakdown"] else None
            if top_mod and snap["mistakes"]:
                pending_tasks.append(
                    {
                        "type": "mistake_review",
                        "title": f"重点复盘模块：{top_mod.get('moduleTag')}",
                        "detail": f"均耗时 {top_mod.get('avgDurationSec')}s · 高频错因：{'、'.join(top_mod.get('topErrorTags') or ['无'])}",
                        "launchUrl": snap["launchUrls"].get("latestQuestion", "exampad://continue"),
                    }
                )

        if not synced:
            summary_text = "尚未收到 iPad 学习快照，可直接点击 exampad://today 打开 ExamPad 开始今日练习。"
        elif remaining > 0:
            summary_text = (
                f"连续打卡 {snap['streakDays']} 天，今日已完成 {completed}/{goal} 场，"
                f"还差 {remaining} 场即可完成今日目标。最近试卷：{snap['latestPaperTitle'] or '待选择'}。"
            )
        else:
            summary_text = (
                f"今日已打卡完成（{completed}/{goal} 场），当前连击 {snap['streakDays']} 天，"
                f"累计刷题 {snap['totalStudyMinutes']} 分钟。"
            )

        return {
            "synced": synced,
            "receivedAt": received_at,
            "updatedAt": snap["updatedAt"] if synced else None,
            "checkedInToday": snap["checkedInToday"],
            "streakDays": snap["streakDays"],
            "todayCompletedSessions": completed,
            "todayGoalSessions": goal,
            "remainingSessions": remaining,
            "latestPaper": {
                "paperHash": snap["latestPaperHash"],
                "paperTitle": snap["latestPaperTitle"],
                "latestQuestionId": snap["latestQuestionId"],
            },
            "pendingTasks": pending_tasks,
            "launchUrls": snap["launchUrls"],
            "summaryText": summary_text,
        }

    def get_study_dashboard(self, days: int = 28) -> dict[str, Any]:
        synced, received_at, snap = self._snapshot_or_empty()
        clamped_days = max(1, min(90, int(days)))
        heatmap = snap["dailyHeatmap28d"][-clamped_days:] if snap["dailyHeatmap28d"] else []
        return {
            "synced": synced,
            "receivedAt": received_at,
            "updatedAt": snap["updatedAt"] if synced else None,
            "days": clamped_days,
            "overview": {
                "streakDays": snap["streakDays"],
                "checkedInToday": snap["checkedInToday"],
                "totalSessions": snap["totalSessions"],
                "totalStudyMinutes": snap["totalStudyMinutes"],
                "todayCompletedSessions": snap["todayCompletedSessions"],
                "todayGoalSessions": snap["todayGoalSessions"],
                "totalMistakes": len(snap["mistakes"]),
            },
            "dailyHeatmap": heatmap,
            "moduleBreakdown": snap["moduleBreakdown"],
            "trendSeries": snap["trendSeries"],
            "launchUrls": snap["launchUrls"],
        }

    def get_mistakes_and_memory(self, module: str | None = None, limit: int = 50) -> dict[str, Any]:
        synced, received_at, snap = self._snapshot_or_empty()
        clamped_limit = max(1, min(200, int(limit)))
        clean_mod = (module or "").strip()
        all_mistakes = snap["mistakes"]
        if clean_mod:
            needle = clean_mod.lower()
            filtered = [
                m
                for m in all_mistakes
                if needle in str(m.get("moduleTag") or "").lower()
                or any(needle in str(t).lower() for t in (m.get("errorTags") or []))
            ]
        else:
            filtered = list(all_mistakes)

        return {
            "synced": synced,
            "receivedAt": received_at,
            "updatedAt": snap["updatedAt"] if synced else None,
            "moduleFilter": clean_mod or None,
            "totalMistakes": len(all_mistakes),
            "matchedCount": len(filtered),
            "mistakes": filtered[:clamped_limit],
            "learnerMemoryMarkdown": snap["learnerMemoryMarkdown"],
            "typeMastery": snap["typeMastery"],
            "voiceDiscussions": snap["voiceDiscussions"][:clamped_limit],
            "recentThreads": snap["recentThreads"][:clamped_limit],
        }

    def list_sessions(self, limit: int = 20) -> dict[str, Any]:
        synced, received_at, snap = self._snapshot_or_empty()
        clamped_limit = max(1, min(100, int(limit)))
        return {
            "synced": synced,
            "receivedAt": received_at,
            "updatedAt": snap["updatedAt"] if synced else None,
            "totalSessions": snap["totalSessions"],
            "sessions": snap["recentSessions"][:clamped_limit],
            "recentThreads": snap["recentThreads"][:clamped_limit],
        }

    def get_session_detail(self, session_id: str | None = None) -> dict[str, Any] | None:
        synced, received_at, snap = self._snapshot_or_empty()
        sessions = snap["recentSessions"]
        if not synced or not sessions:
            if session_id:
                return None
            return {
                "synced": synced,
                "receivedAt": received_at,
                "session": None,
                "threads": [],
                "mistakes": [],
                "launchUrl": "exampad://continue",
            }

        target = None
        if session_id and session_id.strip():
            sid = session_id.strip()
            target = next((s for s in sessions if s.get("sessionId") == sid), None)
            if target is None:
                return None
        else:
            target = sessions[0]

        paper_hash = target.get("paperHash")
        related_threads = (
            [t for t in snap["recentThreads"] if t.get("paperHash") == paper_hash]
            if paper_hash
            else list(snap["recentThreads"])
        )
        related_mistakes = (
            [m for m in snap["mistakes"] if m.get("paperHash") == paper_hash]
            if paper_hash
            else []
        )
        launch_url = build_launch_url(
            "open",
            paper=paper_hash,
            question=snap["latestQuestionId"] if paper_hash == snap["latestPaperHash"] else None,
            chat=bool(related_threads),
        )
        return {
            "synced": synced,
            "receivedAt": received_at,
            "session": target,
            "threads": related_threads,
            "mistakes": related_mistakes,
            "launchUrl": launch_url,
        }

    def build_launch_link_payload(
        self,
        action: str = "continue",
        paper: str | None = None,
        question: str | None = None,
        chat: bool = False,
    ) -> dict[str, Any]:
        act = (action or "continue").strip().lower()
        resolved_paper = paper.strip() if paper and paper.strip() else None
        resolved_q = question.strip() if question and question.strip() else None
        if act == "open" and resolved_paper is None:
            synced, _, snap = self._snapshot_or_empty()
            if synced:
                resolved_paper = snap["latestPaperHash"]
                if resolved_q is None:
                    resolved_q = snap["latestQuestionId"]

        url = build_launch_url(act, paper=resolved_paper, question=resolved_q, chat=chat)
        labels = {
            "continue": "继续上次做题进度",
            "today": "完成今天的刷题任务",
            "open": "打开指定试卷与原位题目",
            "dashboard": "查看学情统计面板",
            "models": "打开模型与记忆配置",
        }
        label = labels.get(act, "打开 ExamPad")
        return {
            "action": act,
            "url": url,
            "label": label,
            "markdown": f"[点击打开 ExamPad：{label}]({url})",
        }


# MARK: - OpenAPI 3.1.0 Schema Builder (contains ZERO real secrets)

def build_openapi_schema(server_url: str) -> dict[str, Any]:
    clean_url = server_url.rstrip("/") or f"http://127.0.0.1:8788"
    bearer_sec = [{"BearerAuth": []}]
    return {
        "openapi": "3.1.0",
        "info": {
            "title": "ExamPad Hub API",
            "version": HUB_VERSION,
            "description": (
                "ExamPad Hub：集 iPad CLI 订阅直调、学习快照持久化、学情 REST API "
                "与 Streamable HTTP MCP (`/mcp`) 于一体的个人助手互联中心。"
            ),
        },
        "servers": [{"url": clean_url, "description": "ExamPad Hub Gateway"}],
        "components": {
            "securitySchemes": {
                "BearerAuth": {
                    "type": "http",
                    "scheme": "bearer",
                    "description": "使用网关启动口令（EXAMPAD_GATEWAY_TOKEN）通过 Authorization: Bearer <token> 鉴权。",
                }
            },
            "schemas": {
                "ErrorResponse": {
                    "type": "object",
                    "properties": {
                        "error": {
                            "type": "object",
                            "properties": {
                                "message": {"type": "string"},
                                "type": {"type": "string"},
                                "code": {"type": "string"},
                            },
                        }
                    },
                }
            },
        },
        "paths": {
            "/health": {
                "get": {
                    "operationId": "getGatewayHealth",
                    "summary": "网关与本地 CLI 健康探测",
                    "security": bearer_sec,
                    "responses": {"200": {"description": "网关在线及可用 CLI 列表"}},
                }
            },
            "/api/v1/sync": {
                "post": {
                    "operationId": "syncStudySnapshot",
                    "summary": "接收 iPad ExamPad v1.5 上传的脱敏学习快照并原子持久化",
                    "security": bearer_sec,
                    "requestBody": {
                        "required": True,
                        "content": {"application/json": {"schema": {"type": "object"}}},
                    },
                    "responses": {"200": {"description": "同步持久化成功"}},
                }
            },
            "/api/v1/today": {
                "get": {
                    "operationId": "getTodayTask",
                    "summary": "获取今日打卡状态、待完成刷题任务与一键直达 exampad:// 链接",
                    "security": bearer_sec,
                    "responses": {"200": {"description": "今日任务与打卡概览"}},
                }
            },
            "/api/v1/dashboard": {
                "get": {
                    "operationId": "getStudyDashboard",
                    "summary": "获取连击天数、近 N 天打卡热力日历、模块分布与变化趋势",
                    "security": bearer_sec,
                    "parameters": [
                        {
                            "name": "days",
                            "in": "query",
                            "required": False,
                            "schema": {"type": "integer", "default": 28, "minimum": 1, "maximum": 90},
                        }
                    ],
                    "responses": {"200": {"description": "学情统计面板数据"}},
                }
            },
            "/api/v1/memory": {
                "get": {
                    "operationId": "getMistakesAndMemory",
                    "summary": "查询跨 AI 通用长期学习记忆（learner_memory.md）与错因台账",
                    "security": bearer_sec,
                    "parameters": [
                        {"name": "module", "in": "query", "required": False, "schema": {"type": "string"}},
                        {"name": "limit", "in": "query", "required": False, "schema": {"type": "integer", "default": 50}},
                    ],
                    "responses": {"200": {"description": "错因台账与长期学习记忆"}},
                }
            },
            "/api/v1/sessions": {
                "get": {
                    "operationId": "listRecentSessions",
                    "summary": "获取最近练习场次列表与单题讨论摘要",
                    "security": bearer_sec,
                    "parameters": [
                        {"name": "limit", "in": "query", "required": False, "schema": {"type": "integer", "default": 20}},
                    ],
                    "responses": {"200": {"description": "最近练习场次"}},
                }
            },
            "/api/v1/sessions/{session_id}": {
                "get": {
                    "operationId": "getSessionDetail",
                    "summary": "获取指定练习场次的明细、错题及单题 AI 讨论",
                    "security": bearer_sec,
                    "parameters": [
                        {"name": "session_id", "in": "path", "required": True, "schema": {"type": "string"}},
                    ],
                    "responses": {
                        "200": {"description": "场次明细"},
                        "404": {"description": "场次不存在"},
                    },
                }
            },
            "/api/v1/launch-link": {
                "get": {
                    "operationId": "buildLaunchLink",
                    "summary": "生成拉起 iPad ExamPad 指定做题页或任务的 exampad:// 深度链接",
                    "security": bearer_sec,
                    "parameters": [
                        {
                            "name": "action",
                            "in": "query",
                            "required": False,
                            "schema": {"type": "string", "enum": list(SUPPORTED_LAUNCH_ACTIONS), "default": "continue"},
                        },
                        {"name": "paper", "in": "query", "required": False, "schema": {"type": "string"}},
                        {"name": "question", "in": "query", "required": False, "schema": {"type": "string"}},
                        {"name": "chat", "in": "query", "required": False, "schema": {"type": "string"}},
                    ],
                    "responses": {"200": {"description": "规范深度链接与 Markdown 文案"}},
                }
            },
            "/api/v1/question-bank/stats": {
                "get": {
                    "operationId": "getQuestionBankStats",
                    "summary": "获取本地 ERRRC/xingcezhenti 真题库挂载状态、总题数及模块/高频题型分布",
                    "security": bearer_sec,
                    "responses": {"200": {"description": "本地真题库统计或挂载引导信息"}},
                }
            },
            "/api/v1/question-bank/similar": {
                "post": {
                    "operationId": "findSimilarQuestions",
                    "summary": "按模块、细粒度题型及关键词从本地真题库检索相似真题（资料分析附带完整材料与配图）",
                    "security": bearer_sec,
                    "requestBody": {
                        "required": True,
                        "content": {
                            "application/json": {
                                "schema": {
                                    "type": "object",
                                    "properties": {
                                        "module": {"type": "string"},
                                        "question_type": {"type": "string"},
                                        "keywords": {"type": "array", "items": {"type": "string"}},
                                        "exclude_qids": {"type": "array", "items": {"type": "string"}},
                                        "count": {"type": "integer", "default": 3, "minimum": 1, "maximum": 10},
                                        "include_images": {"type": "boolean", "default": True},
                                    },
                                }
                            }
                        },
                    },
                    "responses": {"200": {"description": "匹配相似真题列表或未挂载提示"}},
                }
            },
            "/mcp": {
                "post": {
                    "operationId": "mcpJsonRpcEndpoint",
                    "summary": "Streamable HTTP MCP 服务端点（JSON-RPC 2.0）",
                    "security": bearer_sec,
                    "requestBody": {
                        "required": True,
                        "content": {"application/json": {"schema": {"type": "object"}}},
                    },
                    "responses": {"200": {"description": "MCP JSON-RPC 2.0 响应"}},
                }
            },
        },
    }


# MARK: - Shared MCP JSON-RPC 2.0 Protocol Handler (HTTP /mcp & stdio)

MCP_TOOL_DEFINITIONS: list[dict[str, Any]] = [
    {
        "name": "get_today_task",
        "description": "查询用户今日打卡状态、待完成刷题任务、最近试卷及一键直达 iPad ExamPad 的 exampad:// 深度链接。",
        "inputSchema": {
            "type": "object",
            "properties": {},
            "additionalProperties": False,
        },
    },
    {
        "name": "get_study_dashboard",
        "description": "查询连续打卡天数、近 N 天热力日历、各题型模块耗时与错题分布及变化趋势曲线。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "days": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 90,
                    "default": 28,
                    "description": "返回最近多少天的热力日历（默认 28）。",
                }
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "get_mistakes_and_memory",
        "description": "查询错因台账（可按模块关键词筛选）与跨 AI 通用长期学习记忆档案 learner_memory.md。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "module": {
                    "type": "string",
                    "description": "可选模块过滤关键词，例如：资料分析、判断推理。",
                },
                "limit": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 200,
                    "default": 50,
                    "description": "最多返回的错因条数（默认 50）。",
                },
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "get_session_detail",
        "description": "查询指定场次或最近一场练习的明细、状态、耗时、错题及关联单题 AI 对话摘要。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "session_id": {
                    "type": "string",
                    "description": "可选场次 ID；不传则返回最近一场。",
                }
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "build_launch_link",
        "description": "生成直接唤起 iPad ExamPad 指定页面或做题画布的 exampad:// 深度链接与可点击 Markdown 文案。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {
                    "type": "string",
                    "enum": list(SUPPORTED_LAUNCH_ACTIONS),
                    "description": "目标路由：continue(继续做题)、today(今日任务)、open(打开试卷/题目)、dashboard(学情统计)、models(模型与记忆)。",
                },
                "paper": {
                    "type": "string",
                    "description": "可选试卷 SHA-256 哈希或前缀（action=open 时使用）。",
                },
                "question": {
                    "type": "string",
                    "description": "可选题号 ID，如 q001（action=open 时使用）。",
                },
                "chat": {
                    "type": "boolean",
                    "default": False,
                    "description": "action=open 时是否默认展开原位 AI 对话抽屉。",
                },
            },
            "required": ["action"],
            "additionalProperties": False,
        },
    },
    {
        "name": "find_similar_questions",
        "description": "按行测模块、细粒度题型标签（如基期计算、两期比重差、工程问题、削弱质疑）与关键词从本地 ERRRC/xingcezhenti 真题库召回同题型相似真题（资料分析自动附带完整材料与图表）。",
        "inputSchema": {
            "type": "object",
            "properties": {
                "module": {
                    "type": "string",
                    "description": "行测模块名称，例如：资料分析、数量关系、判断推理、言语理解与表达。",
                },
                "question_type": {
                    "type": "string",
                    "description": "细粒度题型名称，例如：基期计算、两期比重差、增长量比较、工程问题、削弱质疑。",
                },
                "keywords": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "可选补充关键词列表，如 ['比重', '2024']。",
                },
                "exclude_qids": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "需要排除的已刷真题 qid 列表，避免重复推题。",
                },
                "count": {
                    "type": "integer",
                    "minimum": 1,
                    "maximum": 10,
                    "default": 3,
                    "description": "返回题数上限（默认 3，最多 10）。",
                },
                "include_images": {
                    "type": "boolean",
                    "default": True,
                    "description": "是否随题附带 Base64 编码的本地材料图/题干图（默认 true）。",
                },
            },
            "additionalProperties": False,
        },
    },
]

MCP_RESOURCES: list[dict[str, Any]] = [
    {
        "uri": "exampad://memory/learner.md",
        "name": "learner_memory.md",
        "description": "ExamPad 跨 AI 通用长期学习记忆档案（Markdown）",
        "mimeType": "text/markdown",
    },
    {
        "uri": "exampad://dashboard/latest.json",
        "name": "latest_dashboard.json",
        "description": "ExamPad 最新结构化学情、打卡与今日任务快照（JSON）",
        "mimeType": "application/json",
    },
]


class ExamPadMCPHandler:
    """Stateless JSON-RPC 2.0 MCP handler shared across HTTP /mcp and stdio."""

    def __init__(
        self,
        store: HubDataStore,
        question_bank: XingceQuestionBank | None = None,
    ) -> None:
        self.store = store
        self.question_bank = question_bank or XingceQuestionBank(
            cache_path=store.data_dir / "question_bank_index.json"
        )

    def handle_payload(self, request_obj: Any) -> dict[str, Any] | None:
        """Process one JSON-RPC 2.0 message. Returns None for notifications."""
        if not isinstance(request_obj, Mapping):
            return self._jsonrpc_error(None, -32600, "Invalid Request: body must be a JSON object")

        jsonrpc = request_obj.get("jsonrpc")
        if jsonrpc != "2.0":
            return self._jsonrpc_error(request_obj.get("id"), -32600, "Invalid Request: jsonrpc must be '2.0'")

        method = request_obj.get("method")
        if not isinstance(method, str) or not method:
            return self._jsonrpc_error(request_obj.get("id"), -32600, "Invalid Request: missing method")

        is_notification = "id" not in request_obj
        req_id = request_obj.get("id")
        params = request_obj.get("params")
        if params is None:
            params = {}
        elif not isinstance(params, Mapping):
            if is_notification:
                return None
            return self._jsonrpc_error(req_id, -32602, "Invalid params: expected object")

        if method == "notifications/initialized" or method.startswith("notifications/"):
            return None

        if method == "initialize":
            client_proto = str(params.get("protocolVersion") or "").strip()
            proto = client_proto if client_proto in SUPPORTED_MCP_VERSIONS else SUPPORTED_MCP_VERSIONS[0]
            result = {
                "protocolVersion": proto,
                "capabilities": {
                    "tools": {"listChanged": False},
                    "resources": {"subscribe": False, "listChanged": False},
                },
                "serverInfo": {
                    "name": "exampad-hub",
                    "version": HUB_VERSION,
                },
            }
            return None if is_notification else self._jsonrpc_ok(req_id, result)

        if method == "ping":
            return None if is_notification else self._jsonrpc_ok(req_id, {})

        if method == "tools/list":
            return None if is_notification else self._jsonrpc_ok(req_id, {"tools": MCP_TOOL_DEFINITIONS})

        if method == "tools/call":
            if is_notification:
                return None
            return self._handle_tool_call(req_id, params)

        if method == "resources/list":
            return None if is_notification else self._jsonrpc_ok(req_id, {"resources": MCP_RESOURCES})

        if method == "resources/read":
            if is_notification:
                return None
            return self._handle_resource_read(req_id, params)

        if is_notification:
            return None
        return self._jsonrpc_error(req_id, -32601, f"Method not found: {method}")

    def _handle_tool_call(self, req_id: Any, params: Mapping[str, Any]) -> dict[str, Any]:
        name = params.get("name")
        if not isinstance(name, str) or not name:
            return self._jsonrpc_error(req_id, -32602, "Invalid params: missing tool name")
        args = params.get("arguments") or {}
        if not isinstance(args, Mapping):
            return self._jsonrpc_error(req_id, -32602, "Invalid params: arguments must be an object")

        try:
            if name == "get_today_task":
                data = self.store.get_today_task()
                return self._tool_result(req_id, data)
            if name == "get_study_dashboard":
                days = _to_int(args.get("days"), 28) if "days" in args else 28
                data = self.store.get_study_dashboard(days=days)
                return self._tool_result(req_id, data)
            if name == "get_mistakes_and_memory":
                mod = str(args.get("module")) if args.get("module") is not None else None
                limit = _to_int(args.get("limit"), 50) if "limit" in args else 50
                data = self.store.get_mistakes_and_memory(module=mod, limit=limit)
                return self._tool_result(req_id, data)
            if name == "get_session_detail":
                sid = str(args.get("session_id")) if args.get("session_id") is not None else None
                detail = self.store.get_session_detail(session_id=sid)
                if detail is None:
                    return self._tool_error(req_id, f"未找到场次 '{sid}'")
                return self._tool_result(req_id, detail)
            if name == "build_launch_link":
                action = str(args.get("action") or "").strip()
                if not action:
                    return self._tool_error(req_id, "缺少必填参数 action (continue|today|open|dashboard|models)")
                paper = str(args.get("paper")) if args.get("paper") is not None else None
                question = str(args.get("question")) if args.get("question") is not None else None
                chat = _to_bool(args.get("chat"), False)
                data = self.store.build_launch_link_payload(action=action, paper=paper, question=question, chat=chat)
                return self._tool_result(req_id, data)
            if name == "find_similar_questions":
                mod = str(args.get("module")) if args.get("module") is not None else None
                qtype = str(args.get("question_type")) if args.get("question_type") is not None else None
                raw_kw = args.get("keywords")
                keywords = [str(k) for k in raw_kw] if isinstance(raw_kw, list) else None
                raw_ex = args.get("exclude_qids")
                exclude_qids = [str(x) for x in raw_ex] if isinstance(raw_ex, list) else None
                count = _to_int(args.get("count"), 3) if "count" in args else 3
                include_images = _to_bool(args.get("include_images"), True)
                data = self.question_bank.find_similar(
                    module=mod,
                    question_type=qtype,
                    keywords=keywords,
                    exclude_qids=exclude_qids,
                    count=count,
                    include_images=include_images,
                )
                return self._tool_result(req_id, data)
        except ValueError as exc:
            return self._tool_error(req_id, str(exc))

        return self._jsonrpc_error(req_id, -32602, f"Unknown tool: {name}")

    def _handle_resource_read(self, req_id: Any, params: Mapping[str, Any]) -> dict[str, Any]:
        uri = str(params.get("uri") or "").strip()
        if not uri:
            return self._jsonrpc_error(req_id, -32602, "Invalid params: missing resource uri")
        if uri == "exampad://memory/learner.md":
            mem = self.store.get_mistakes_and_memory()
            md = mem["learnerMemoryMarkdown"] or "# ExamPad 跨 AI 通用长期学习记忆档案\n\n（尚未同步学习记忆，请先在 iPad 端点击同步）"
            return self._jsonrpc_ok(
                req_id,
                {"contents": [{"uri": uri, "mimeType": "text/markdown", "text": md}]},
            )
        if uri == "exampad://dashboard/latest.json":
            snapshot_view = {
                "today": self.store.get_today_task(),
                "dashboard": self.store.get_study_dashboard(days=28),
            }
            return self._jsonrpc_ok(
                req_id,
                {
                    "contents": [
                        {
                            "uri": uri,
                            "mimeType": "application/json",
                            "text": json.dumps(snapshot_view, ensure_ascii=False, indent=2),
                        }
                    ]
                },
            )
        return self._jsonrpc_error(req_id, -32002, f"Resource not found: {uri}")

    @staticmethod
    def _tool_result(req_id: Any, payload: Mapping[str, Any]) -> dict[str, Any]:
        return ExamPadMCPHandler._jsonrpc_ok(
            req_id,
            {
                "content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False, indent=2)}],
                "structuredContent": dict(payload),
                "isError": False,
            },
        )

    @staticmethod
    def _tool_error(req_id: Any, message: str) -> dict[str, Any]:
        return ExamPadMCPHandler._jsonrpc_ok(
            req_id,
            {
                "content": [{"type": "text", "text": message}],
                "isError": True,
            },
        )

    @staticmethod
    def _jsonrpc_ok(req_id: Any, result: Any) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "result": result}

    @staticmethod
    def _jsonrpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}
