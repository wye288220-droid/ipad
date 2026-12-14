#!/usr/bin/env python3
"""Local parser, indexer, and type-similarity engine for ERRRC/xingcezhenti Markdown banks.

Pure Python 3 stdlib only. Strictly read-only against user-supplied local directories;
enforces root-directory containment on relative image paths and stores no copyrighted
content in this repository.
"""

from __future__ import annotations

import base64
import html
import json
import os
import re
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Iterable, Mapping, Sequence
from urllib.parse import unquote

sys.dont_write_bytecode = True

INDEX_SCHEMA_VERSION = 1
MAX_QUESTION_IMAGE_BYTES = 2 * 1024 * 1024  # 2 MB per image

DIR_TO_MODULE: dict[str, str] = {
    "01-政治理论": "政治理论",
    "02-常识判断": "常识判断",
    "03-言语理解与表达": "言语理解与表达",
    "04-数量关系": "数量关系",
    "05-判断推理": "判断推理",
    "06-资料分析": "资料分析",
}

SETUP_HINT_TEXT = (
    "尚未挂载本地行测真题库。请在 D 盘等个人目录执行："
    "git clone https://github.com/ERRRC/xingcezhenti D:\\xingcezhenti，"
    "随后在启动 ExamPad Hub 时传入 --question-bank-dir D:\\xingcezhenti "
    "（或设置环境变量 EXAMPAD_QUESTION_BANK_DIR，注意仅限个人学习使用）。"
)

ALLOWED_IMAGE_MIMES: dict[str, str] = {
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".gif": "image/gif",
}

# Canonical fine-grained Xingce question types (longest/most specific checked first during fallback matching)
HIGH_FREQ_QUESTION_TYPES: tuple[str, ...] = (
    # 资料分析
    "两期比重差",
    "基期比重",
    "现期比重",
    "平均数增长率",
    "平均数增长量",
    "两期平均数",
    "基期平均数",
    "现期平均数",
    "增长量比较",
    "增长率计算",
    "增长率比较",
    "增长量计算",
    "混合增长率",
    "年均增长率",
    "间隔增长率",
    "基期计算",
    "现期计算",
    "倍数计算",
    "综合分析",
    # 数量关系
    "工程问题",
    "行程问题",
    "经济利润",
    "排列组合",
    "概率问题",
    "几何问题",
    "容斥问题",
    "最值问题",
    "浓度问题",
    "年龄问题",
    "和差倍比",
    "牛吃草问题",
    "数列问题",
    # 判断推理
    "削弱质疑",
    "加强支持",
    "前提假设",
    "翻译推理",
    "真假推理",
    "日常结论",
    "原因解释",
    "位置规律",
    "样式规律",
    "属性规律",
    "数量规律",
    "空间重构",
    "立体拼合",
    "三视图",
    "截面图",
    "定义判断",
    "类比推理",
    # 言语理解与表达
    "中心理解",
    "细节判断",
    "语句排序",
    "语句填空",
    "下文推断",
    "逻辑填空",
    "标题填入",
    # 政治理论 / 常识判断
    "时政热点",
    "法律常识",
    "经济常识",
    "科技常识",
    "历史人文",
    "马克思主义",
)

TYPE_ALIAS_MAP: dict[str, str] = {
    "基期": "基期计算",
    "基期量计算": "基期计算",
    "基期值": "基期计算",
    "现期量计算": "现期计算",
    "现期": "现期计算",
    "两期比重比较": "两期比重差",
    "比重差": "两期比重差",
    "比重变化": "两期比重差",
    "比重变化差值": "两期比重差",
    "两期平均数比较": "两期平均数",
    "平均数变化": "两期平均数",
    "间隔增长": "间隔增长率",
    "隔年增长率": "间隔增长率",
    "复合增长率": "间隔增长率",
    "混合增速": "混合增长率",
    "年均增速": "年均增长率",
    "一般增长率": "增长率计算",
    "增长率": "增长率计算",
    "增长量": "增长量计算",
    "增量比较": "增长量比较",
    "工程": "工程问题",
    "行程": "行程问题",
    "利润问题": "经济利润",
    "利润": "经济利润",
    "经济问题": "经济利润",
    "概率": "概率问题",
    "几何": "几何问题",
    "最值": "最值问题",
    "极值问题": "最值问题",
    "削弱": "削弱质疑",
    "削弱论证": "削弱质疑",
    "质疑": "削弱质疑",
    "加强": "加强支持",
    "加强论证": "加强支持",
    "支持": "加强支持",
    "前提": "前提假设",
    "假设": "前提假设",
    "翻译": "翻译推理",
    "真假": "真假推理",
    "主旨概括": "中心理解",
    "主旨": "中心理解",
    "意图判断": "中心理解",
    "细节理解": "细节判断",
    "选词填空": "逻辑填空",
    "实词辨析": "逻辑填空",
    "成语辨析": "逻辑填空",
}

_FRONTMATTER_RE = re.compile(r"\A---\s*\r?\n(.*?)\r?\n---\s*(?:\r?\n|$)", re.DOTALL)
_IMG_HTML_RE = re.compile(r"<img\b[^>]*?\bsrc\s*=\s*[\"']([^\"']+)[\"'][^>]*>", re.IGNORECASE)
_IMG_MD_RE = re.compile(r"!\[[^\]]*\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
_MATERIAL_SPLIT_RE = re.compile(r"(?:^|\r?\n)##\s*材料\s*\d+[^\r\n]*\r?\n", re.MULTILINE)
_QUESTION_HDR_RE = re.compile(r"(?:^|\r?\n)###\s*第\s*(\d+)\s*题(?:[^\r\n]*)\r?\n", re.MULTILINE)
_QID_RE = re.compile(r"\bqid\s+([A-Za-z0-9_-]+)")
_SUB_TAG_RE = re.compile(r"<sub>(.*?)</sub>", re.IGNORECASE | re.DOTALL)
_OPTION_LINE_RE = re.compile(
    r"^\s*(?:[-*+]\s*(?:\*\*([A-Da-d])\*\*|([A-Da-d]))\s*[.．、:：)）]?|\*\*([A-Da-d])\*\*\s*[.．、:：)）]?|([A-Da-d])\s*[.．:：)）])\s*(.+?)\s*$"
)
_ANSWER_LINE_RE = re.compile(r"\*\*答案\*\*\s*[：:]\s*([A-Da-d]+)")
_EXPLANATION_HDR_RE = re.compile(r"\*\*官方解析\*\*\s*(?:[：:]\s*)?")
_CHECKMARK_SUFFIX_RE = re.compile(r"[\s\u3000]*[✅✓✔☑]+[\s\u3000]*$")
_HTML_BLOCK_BREAK_RE = re.compile(r"</(?:p|div|li|tr|h[1-6])>|<br\s*/?>", re.IGNORECASE)
_HTML_TAG_RE = re.compile(r"<[^>]+>")
_JUDGMENT_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"可判定(?:本题)?为[*`\s「【]*([^，。；：\r\n】」*`]{2,14}?)[*`\s」】]*(?:问题|题型|题)"),
    re.compile(r"(?:本题|该题)?属于[*`\s「【]*([^，。；：\r\n】」*`]{2,14}?)[*`\s」】]*(?:问题|题型|题)"),
    re.compile(r"考点(?:为|是)[*`\s「【]*([^，。；：\r\n】」*`]{2,14}?)[*`\s」】]*(?:[，。；\r\n]|$)"),
)


def _clean_html_text(raw: str, strip_images: bool = True) -> str:
    if not raw:
        return ""
    text = raw.replace("\r\n", "\n").replace("\r", "\n")
    if strip_images:
        text = _IMG_HTML_RE.sub("", text)
        text = _IMG_MD_RE.sub("", text)
    text = _HTML_BLOCK_BREAK_RE.sub("\n", text)
    text = _HTML_TAG_RE.sub("", text)
    text = html.unescape(text)
    text = text.replace("\u00a0", " ")
    lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in text.splitlines()]
    out_lines: list[str] = []
    prev_blank = False
    for ln in lines:
        if not ln:
            if out_lines and not prev_blank:
                out_lines.append("")
            prev_blank = True
        else:
            out_lines.append(ln)
            prev_blank = False
    return "\n".join(out_lines).strip()


def _extract_image_srcs(raw: str) -> list[str]:
    srcs: list[str] = []
    seen: set[str] = set()
    for match in _IMG_HTML_RE.finditer(raw):
        s = match.group(1).strip()
        if s and s not in seen:
            seen.add(s)
            srcs.append(s)
    for match in _IMG_MD_RE.finditer(raw):
        s = match.group(1).strip()
        if s and s not in seen:
            seen.add(s)
            srcs.append(s)
    return srcs


def _parse_frontmatter(text: str) -> tuple[dict[str, str], str]:
    match = _FRONTMATTER_RE.match(text)
    if not match:
        return {}, text
    meta: dict[str, str] = {}
    for line in match.group(1).splitlines():
        if ":" not in line:
            continue
        k, v = line.split(":", 1)
        clean_k = k.strip()
        clean_v = v.strip().strip("\"'")
        if clean_k:
            meta[clean_k] = clean_v
    return meta, text[match.end():]


def _normalize_module_name(raw_module: str, path_hint: str = "") -> str:
    clean = (raw_module or "").strip()
    if clean:
        for dir_key, canon in DIR_TO_MODULE.items():
            if clean == dir_key or clean == canon:
                return canon
        return clean
    for dir_key, canon in DIR_TO_MODULE.items():
        if dir_key in path_hint:
            return canon
    return "行测综合"


def _canonicalize_type(candidate: str) -> str:
    clean = re.sub(r"[*`\s【】「」]", "", candidate or "")
    if not clean:
        return ""
    if clean in HIGH_FREQ_QUESTION_TYPES:
        return clean
    if clean in TYPE_ALIAS_MAP:
        return TYPE_ALIAS_MAP[clean]
    for canonical in sorted(HIGH_FREQ_QUESTION_TYPES, key=len, reverse=True):
        if canonical in clean or clean in canonical:
            return canonical
    for alias in sorted(TYPE_ALIAS_MAP.keys(), key=len, reverse=True):
        if alias in clean:
            return TYPE_ALIAS_MAP[alias]
    return ""


def extract_question_type(explanation: str, stem: str, module: str) -> str:
    """Extract fine-grained Xingce question type from official explanation and stem."""
    for pat in _JUDGMENT_PATTERNS:
        m = pat.search(explanation or "")
        if m:
            raw_cand = m.group(1).strip()
            mapped = _canonicalize_type(raw_cand)
            if mapped:
                return mapped
            if 2 <= len(raw_cand) <= 10:
                return raw_cand

    # Priority scan over explanation, then stem, longest pattern first
    combined_priority = [explanation or "", stem or ""]
    sorted_canon = sorted(HIGH_FREQ_QUESTION_TYPES, key=len, reverse=True)
    sorted_alias = sorted(TYPE_ALIAS_MAP.keys(), key=len, reverse=True)

    for haystack in combined_priority:
        for qtype in sorted_canon:
            if qtype in haystack:
                return qtype
        for alias in sorted_alias:
            if alias in haystack:
                return TYPE_ALIAS_MAP[alias]

    if "资料分析" in module:
        return "综合分析"
    if "数量关系" in module:
        return "数学运算"
    if "判断推理" in module:
        return "逻辑判断"
    if "言语理解" in module:
        return "片段阅读"
    return module or "综合题型"


def _resolve_safe_image_path(md_file: Path, raw_src: str, root_dir: Path) -> str | None:
    """Resolve image path relative to md_file and reject any traversal escaping root_dir."""
    src = unquote((raw_src or "").strip())
    if not src or "://" in src or src.startswith("data:"):
        return None
    try:
        root_resolved = root_dir.resolve()
        candidate = (md_file.parent / src).resolve()
        if not candidate.is_relative_to(root_resolved):
            return None
        if candidate.suffix.lower() not in ALLOWED_IMAGE_MIMES:
            return None
        if not candidate.is_file():
            return None
        return str(candidate.relative_to(root_resolved)).replace("\\", "/")
    except (OSError, ValueError):
        return None


def _encode_image_data_url(root_dir: Path, rel_path: str, max_bytes: int = MAX_QUESTION_IMAGE_BYTES) -> str | None:
    try:
        root_resolved = root_dir.resolve()
        target = (root_resolved / rel_path).resolve()
        if not target.is_relative_to(root_resolved) or not target.is_file():
            return None
        mime = ALLOWED_IMAGE_MIMES.get(target.suffix.lower())
        if not mime:
            return None
        if target.stat().st_size > max_bytes:
            return None
        raw = target.read_bytes()
        if len(raw) > max_bytes:
            return None
        b64 = base64.b64encode(raw).decode("ascii")
        return f"data:{mime};base64,{b64}"
    except OSError:
        return None


def parse_markdown_paper(md_path: Path, root_dir: Path) -> list[dict[str, Any]]:
    """Parse one xingcezhenti Markdown file into structured question dicts."""
    raw_text = md_path.read_text(encoding="utf-8", errors="replace")
    meta, body = _parse_frontmatter(raw_text)

    paper_title = meta.get("试卷") or md_path.stem
    region = meta.get("地区") or ""
    year_str = meta.get("年份") or ""
    try:
        year = int(re.search(r"\d{4}", year_str).group(0)) if re.search(r"\d{4}", year_str) else 0
    except AttributeError:
        year = 0
    module = _normalize_module_name(meta.get("模块", ""), str(md_path))

    # Split into material chunks if ## 材料 N headers exist
    material_matches = list(_MATERIAL_SPLIT_RE.finditer(body))
    sections: list[tuple[str, list[str], str]] = []
    if material_matches:
        for idx, m in enumerate(material_matches):
            sec_start = m.end()
            sec_end = material_matches[idx + 1].start() if idx + 1 < len(material_matches) else len(body)
            sec_body = body[sec_start:sec_end]
            first_q = _QUESTION_HDR_RE.search(sec_body)
            if first_q:
                mat_raw = sec_body[:first_q.start()]
                q_region = sec_body[first_q.start():]
            else:
                mat_raw = sec_body
                q_region = ""
            mat_text = _clean_html_text(mat_raw, strip_images=True)
            mat_imgs: list[str] = []
            for src in _extract_image_srcs(mat_raw):
                rel_img = _resolve_safe_image_path(md_path, src, root_dir)
                if rel_img and rel_img not in mat_imgs:
                    mat_imgs.append(rel_img)
            sections.append((mat_text, mat_imgs, q_region))
    else:
        sections.append(("", [], body))

    parsed_questions: list[dict[str, Any]] = []
    for mat_text, mat_imgs, q_region in sections:
        if not q_region.strip():
            continue
        q_matches = list(_QUESTION_HDR_RE.finditer(q_region))
        for q_idx, qm in enumerate(q_matches):
            q_num = int(qm.group(1))
            hdr_line = qm.group(0)
            q_start = qm.end()
            q_end = q_matches[q_idx + 1].start() if q_idx + 1 < len(q_matches) else len(q_region)
            q_body = q_region[q_start:q_end]

            sub_m = _SUB_TAG_RE.search(hdr_line)
            sub_content = sub_m.group(1) if sub_m else hdr_line
            qid_m = _QID_RE.search(sub_content)
            qid = qid_m.group(1) if qid_m else f"{md_path.stem}_q{q_num:03d}"

            # Split answer / explanation block from stem + options
            ans_m = _ANSWER_LINE_RE.search(q_body)
            exp_m = _EXPLANATION_HDR_RE.search(q_body)
            cutoff = len(q_body)
            if ans_m:
                cutoff = min(cutoff, ans_m.start())
            if exp_m:
                cutoff = min(cutoff, exp_m.start())

            front_part = q_body[:cutoff]
            answer = ans_m.group(1).upper() if ans_m else ""
            raw_exp = q_body[exp_m.end():] if exp_m else ""
            explanation = _clean_html_text(raw_exp, strip_images=True)

            # Separate stem lines vs option lines
            stem_lines: list[str] = []
            options: dict[str, str] = {}
            in_options = False
            for ln in front_part.splitlines():
                opt_m = _OPTION_LINE_RE.match(ln)
                if opt_m:
                    in_options = True
                    letter = (opt_m.group(1) or opt_m.group(2) or opt_m.group(3) or opt_m.group(4) or "").upper()
                    opt_val = _CHECKMARK_SUFFIX_RE.sub("", opt_m.group(5)).strip()
                    opt_val = _clean_html_text(opt_val, strip_images=True)
                    if letter:
                        options[letter] = opt_val
                elif not in_options:
                    stem_lines.append(ln)

            raw_stem = "\n".join(stem_lines)
            stem_text = _clean_html_text(raw_stem, strip_images=True)
            stem_imgs: list[str] = []
            for src in _extract_image_srcs(raw_stem):
                rel_img = _resolve_safe_image_path(md_path, src, root_dir)
                if rel_img and rel_img not in stem_imgs:
                    stem_imgs.append(rel_img)

            q_type = extract_question_type(explanation, stem_text, module)
            parsed_questions.append(
                {
                    "qid": qid,
                    "paper_title": paper_title,
                    "year": year,
                    "region": region,
                    "module": module,
                    "question_type": q_type,
                    "question_number": q_num,
                    "material_text": mat_text,
                    "material_image_rels": list(mat_imgs),
                    "stem": stem_text,
                    "stem_image_rels": stem_imgs,
                    "options": options,
                    "answer": answer,
                    "explanation": explanation,
                }
            )

    return parsed_questions


class XingceQuestionBank:
    """Thread-safe local ERRRC/xingcezhenti parser, persistent index cache, and similarity engine."""

    def __init__(
        self,
        root_dir: str | Path | None = None,
        cache_path: str | Path | None = None,
        scan_ttl_sec: float = 15.0,
    ) -> None:
        raw_dir = str(root_dir).strip() if root_dir is not None else os.environ.get("EXAMPAD_QUESTION_BANK_DIR", "").strip()
        self.root_dir: Path | None = Path(raw_dir) if raw_dir else None
        if cache_path:
            self.cache_path = Path(cache_path)
        else:
            hub_dir = Path(os.environ.get("EXAMPAD_HUB_DATA_DIR", "").strip() or (Path(__file__).resolve().parent / "hub_data"))
            self.cache_path = hub_dir / "question_bank_index.json"
        self._lock = threading.Lock()
        self._questions: list[dict[str, Any]] = []
        self._paper_count: int = 0
        self._loaded_fingerprint: str = ""
        self._scan_ttl_sec: float = max(0.0, float(scan_ttl_sec))
        self._last_scan_mono: float = 0.0
        self._ensure_loaded()

    @property
    def available(self) -> bool:
        return bool(self.root_dir and self.root_dir.is_dir() and len(self._questions) > 0)

    def _iter_markdown_files(self) -> list[Path]:
        if not self.root_dir or not self.root_dir.is_dir():
            return []
        files: list[Path] = []
        # Prefer known 01..06 dirs if present, plus any non-README markdown files in subdirectories
        for entry in sorted(self.root_dir.iterdir(), key=lambda p: p.name):
            if entry.is_dir() and not entry.name.startswith(".") and not entry.name.startswith("90-"):
                for md in sorted(entry.rglob("*.md")):
                    if md.name.lower() == "readme.md":
                        continue
                    files.append(md)
        return files

    def _compute_fingerprint(self, md_files: Sequence[Path]) -> str:
        if not self.root_dir or not md_files:
            return ""
        max_mtime = 0
        for p in md_files:
            try:
                mt = p.stat().st_mtime_ns
                if mt > max_mtime:
                    max_mtime = mt
            except OSError:
                continue
        return f"{self.root_dir.resolve()}|{len(md_files)}|{max_mtime}"

    def _ensure_loaded(self, force: bool = False) -> None:
        with self._lock:
            if not self.root_dir or not self.root_dir.is_dir():
                self._questions = []
                self._paper_count = 0
                self._loaded_fingerprint = ""
                self._last_scan_mono = 0.0
                return

            now_mono = time.monotonic()
            if (
                not force
                and self._loaded_fingerprint
                and self._scan_ttl_sec > 0
                and (now_mono - self._last_scan_mono) < self._scan_ttl_sec
            ):
                return

            md_files = self._iter_markdown_files()
            fp = self._compute_fingerprint(md_files)
            if fp and fp == self._loaded_fingerprint:
                self._last_scan_mono = now_mono
                return

            # Try persistent cache first
            if fp and self.cache_path.is_file():
                try:
                    cached = json.loads(self.cache_path.read_text(encoding="utf-8"))
                    if (
                        isinstance(cached, dict)
                        and cached.get("version") == INDEX_SCHEMA_VERSION
                        and cached.get("fingerprint") == fp
                        and isinstance(cached.get("questions"), list)
                    ):
                        self._questions = cached["questions"]
                        self._paper_count = int(cached.get("paper_count") or len(md_files))
                        self._loaded_fingerprint = fp
                        self._last_scan_mono = now_mono
                        return
                except (OSError, UnicodeDecodeError, json.JSONDecodeError, TypeError, ValueError):
                    pass

            questions: list[dict[str, Any]] = []
            for md in md_files:
                try:
                    questions.extend(parse_markdown_paper(md, self.root_dir))
                except OSError:
                    continue

            self._questions = questions
            self._paper_count = len(md_files)
            self._loaded_fingerprint = fp
            self._last_scan_mono = now_mono

            if fp:
                self._write_cache_unlocked(fp, len(md_files), questions)

    def _write_cache_unlocked(self, fingerprint: str, paper_count: int, questions: list[dict[str, Any]]) -> None:
        payload = {
            "version": INDEX_SCHEMA_VERSION,
            "fingerprint": fingerprint,
            "updated_at": int(time.time() * 1000),
            "paper_count": paper_count,
            "questions": questions,
        }
        try:
            self.cache_path.parent.mkdir(parents=True, exist_ok=True)
            serialized = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            fd, tmp_path = tempfile.mkstemp(prefix=".qb_index_", suffix=".tmp", dir=str(self.cache_path.parent))
            try:
                with os.fdopen(fd, "wb") as fh:
                    fh.write(serialized)
                    fh.flush()
                    os.fsync(fh.fileno())
                os.replace(tmp_path, self.cache_path)
            except BaseException:
                if os.path.exists(tmp_path):
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                raise
        except OSError:
            pass

    def get_stats(self) -> dict[str, Any]:
        self._ensure_loaded()
        configured = bool(self.root_dir)
        if not self.available:
            return {
                "available": False,
                "root_dir_configured": configured,
                "total_papers": 0,
                "total_questions": 0,
                "modules": {},
                "question_types": [],
                "setup_hint": SETUP_HINT_TEXT,
            }

        mod_counts: dict[str, int] = {}
        type_counts: dict[str, int] = {}
        for q in self._questions:
            m = str(q.get("module") or "行测综合")
            mod_counts[m] = mod_counts.get(m, 0) + 1
            qt = str(q.get("question_type") or "")
            if qt:
                type_counts[qt] = type_counts.get(qt, 0) + 1

        top_types = [
            {"question_type": qt, "count": cnt}
            for qt, cnt in sorted(type_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:40]
        ]
        return {
            "available": True,
            "root_dir_configured": configured,
            "total_papers": self._paper_count,
            "total_questions": len(self._questions),
            "modules": mod_counts,
            "question_types": top_types,
            "setup_hint": None,
        }

    def find_similar(
        self,
        module: str | None = None,
        question_type: str | None = None,
        keywords: Sequence[str] | None = None,
        exclude_qids: Iterable[str] | None = None,
        count: int = 3,
        include_images: bool = True,
    ) -> dict[str, Any]:
        self._ensure_loaded()
        if not self.available or self.root_dir is None:
            return {
                "available": False,
                "matched_count": 0,
                "questions": [],
                "setup_hint": SETUP_HINT_TEXT,
            }

        clamped_count = max(1, min(10, int(count)))
        exclude_set = {str(x).strip() for x in (exclude_qids or ()) if str(x).strip()}
        mod_filter = (module or "").strip()
        qtype_raw = (question_type or "").strip()
        qtype_canon = _canonicalize_type(qtype_raw) or qtype_raw
        kw_list = [str(k).strip().lower() for k in (keywords or ()) if str(k).strip()]
        has_criteria = bool(mod_filter or qtype_canon or kw_list)

        scored: list[tuple[int, int, str, dict[str, Any]]] = []
        for q in self._questions:
            qid = str(q.get("qid") or "")
            if qid in exclude_set:
                continue

            q_mod = str(q.get("module") or "")
            q_type = str(q.get("question_type") or "")
            q_stem = str(q.get("stem") or "")
            q_mat = str(q.get("material_text") or "")
            q_exp = str(q.get("explanation") or "")
            q_title = str(q.get("paper_title") or "")
            searchable = f"{q_type}\n{q_stem}\n{q_exp}\n{q_mat}\n{q_title}".lower()

            score = 0
            if mod_filter:
                mod_norm = mod_filter.lower()
                q_mod_low = q_mod.lower()
                if mod_norm == q_mod_low or mod_norm in q_mod_low or q_mod_low in mod_norm:
                    score += 120
                else:
                    # Strictly deprioritize unrelated module unless query omits module
                    continue

            if qtype_canon:
                qt_low = qtype_canon.lower()
                raw_low = qtype_raw.lower()
                if q_type.lower() == qt_low or (raw_low and q_type.lower() == raw_low):
                    score += 200
                elif qt_low in q_type.lower() or q_type.lower() in qt_low:
                    score += 120
                elif qt_low in searchable or (raw_low and raw_low in searchable):
                    score += 80

            for kw in kw_list:
                if kw in searchable:
                    score += 25

            if has_criteria and score <= 0:
                continue
            # Also if user gave BOTH module + question_type (no keywords) and only module matched, keep as fallback with lower score
            scored.append((score, int(q.get("year") or 0), qid, q))

        scored.sort(key=lambda row: (-row[0], -row[1], row[2]))
        chosen = scored[:clamped_count]

        out_items: list[dict[str, Any]] = []
        for _, _, _, q in chosen:
            mat_images: list[str] = []
            stem_images: list[str] = []
            if include_images:
                for rel in q.get("material_image_rels") or []:
                    encoded = _encode_image_data_url(self.root_dir, str(rel))
                    if encoded:
                        mat_images.append(encoded)
                for rel in q.get("stem_image_rels") or []:
                    encoded = _encode_image_data_url(self.root_dir, str(rel))
                    if encoded:
                        stem_images.append(encoded)

            out_items.append(
                {
                    "qid": q.get("qid") or "",
                    "paper_title": q.get("paper_title") or "",
                    "year": int(q.get("year") or 0),
                    "region": q.get("region") or "",
                    "module": q.get("module") or "",
                    "question_type": q.get("question_type") or "",
                    "material_text": q.get("material_text") or "",
                    "material_images": mat_images,
                    "stem": q.get("stem") or "",
                    "stem_images": stem_images,
                    "options": dict(q.get("options") or {}),
                    "answer": q.get("answer") or "",
                    "explanation": q.get("explanation") or "",
                }
            )

        return {
            "available": True,
            "matched_count": len(out_items),
            "questions": out_items,
            "setup_hint": None,
        }
