#!/usr/bin/env python3
"""
validate.py —— 逐行校验 events.jsonl 是否符合 schemas/events.schema.json

用法：
    python schemas/validate.py schemas/sample.events.jsonl
    python schemas/validate.py <path/to/events.jsonl> [--schema schemas/events.schema.json]
"""

import argparse
import json
import os
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

try:
    from jsonschema import Draft202012Validator
except ImportError:
    raise SystemExit("缺 jsonschema 依赖，请先运行: python -m pip install jsonschema")

DEFAULT_SCHEMA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "events.schema.json")


def validate_file(jsonl_path, schema_path=DEFAULT_SCHEMA):
    with open(schema_path, encoding="utf-8") as f:
        schema = json.load(f)
    validator = Draft202012Validator(schema)

    errors = []
    count = 0
    with open(jsonl_path, encoding="utf-8") as f:
        for lineno, raw in enumerate(f, start=1):
            line = raw.strip()
            if not line:
                continue
            count += 1
            try:
                obj = json.loads(line)
            except json.JSONDecodeError as e:
                errors.append(f"Line {lineno}: invalid JSON ({e})")
                continue
            for err in sorted(validator.iter_errors(obj), key=lambda x: list(x.path)):
                path = ".".join(str(p) for p in err.path) or "<root>"
                errors.append(f"Line {lineno} [{path}]: {err.message}")
    return count, errors


def main(argv=None):
    parser = argparse.ArgumentParser(description="Validate events.jsonl against events.schema.json")
    parser.add_argument("jsonl", help="Path to events.jsonl file")
    parser.add_argument("--schema", default=DEFAULT_SCHEMA, help="Path to JSON Schema file")
    args = parser.parse_args(argv)

    if not os.path.exists(args.jsonl):
        print(f"找不到文件: {args.jsonl}", file=sys.stderr)
        return 2
    if not os.path.exists(args.schema):
        print(f"找不到 Schema: {args.schema}", file=sys.stderr)
        return 2

    count, errors = validate_file(args.jsonl, args.schema)
    if errors:
        for e in errors:
            print(e, file=sys.stderr)
        print(f"校验失败: 共检查 {count} 行，发现 {len(errors)} 个错误。", file=sys.stderr)
        return 1

    print(f"校验通过: 共 {count} 条事件全部符合契约。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
