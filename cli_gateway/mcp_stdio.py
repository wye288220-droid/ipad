#!/usr/bin/env python3
"""ExamPad Hub local stdio MCP Server (pure Python 3 stdlib, zero third-party deps)."""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path
from typing import BinaryIO, Sequence

sys.dont_write_bytecode = True

GATEWAY_DIR = Path(__file__).resolve().parent
if str(GATEWAY_DIR) not in sys.path:
    sys.path.insert(0, str(GATEWAY_DIR))

from hub_core import ExamPadMCPHandler, HubDataStore, default_hub_data_dir  # noqa: E402
from question_bank import XingceQuestionBank  # noqa: E402


def serve_stdio(
    handler: ExamPadMCPHandler,
    in_stream: BinaryIO | None = None,
    out_stream: BinaryIO | None = None,
) -> int:
    """Process newline-delimited JSON-RPC 2.0 MCP messages over UTF-8 stdio."""
    reader = in_stream if in_stream is not None else sys.stdin.buffer
    writer = out_stream if out_stream is not None else sys.stdout.buffer

    while True:
        raw_line = reader.readline()
        if not raw_line:
            break
        line = raw_line.decode("utf-8", errors="replace").strip()
        if not line:
            continue

        try:
            payload = json.loads(line)
        except json.JSONDecodeError as exc:
            resp = handler._jsonrpc_error(None, -32700, f"Parse error: {exc}")
            writer.write((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))
            writer.flush()
            continue

        if isinstance(payload, list):
            batch_out = [
                res
                for item in payload
                if (res := handler.handle_payload(item)) is not None
            ]
            if batch_out:
                writer.write((json.dumps(batch_out, ensure_ascii=False) + "\n").encode("utf-8"))
                writer.flush()
            continue

        res = handler.handle_payload(payload)
        if res is not None:
            writer.write((json.dumps(res, ensure_ascii=False) + "\n").encode("utf-8"))
            writer.flush()

    return 0


def parse_args(argv: Sequence[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="ExamPad Hub local stdio MCP server")
    parser.add_argument(
        "--data-dir",
        default="",
        help="Hub snapshot persistence directory (or EXAMPAD_HUB_DATA_DIR)",
    )
    parser.add_argument(
        "--question-bank-dir",
        default="",
        help="Local ERRRC/xingcezhenti directory (or EXAMPAD_QUESTION_BANK_DIR)",
    )
    return parser.parse_args(argv)


def main(argv: Sequence[str] | None = None) -> int:
    args = parse_args(argv=argv)
    data_dir = args.data_dir.strip() or os.environ.get("EXAMPAD_HUB_DATA_DIR", "").strip() or default_hub_data_dir()
    qb_dir = args.question_bank_dir.strip() or os.environ.get("EXAMPAD_QUESTION_BANK_DIR", "").strip()
    store = HubDataStore(data_dir=data_dir)
    qb = XingceQuestionBank(root_dir=qb_dir or None, cache_path=store.data_dir / "question_bank_index.json")
    handler = ExamPadMCPHandler(store=store, question_bank=qb)
    return serve_stdio(handler)


if __name__ == "__main__":
    raise SystemExit(main())