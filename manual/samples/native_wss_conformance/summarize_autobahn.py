#!/usr/bin/env python3
"""Create a stable bounded summary from Autobahn per-case JSON reports."""

from __future__ import annotations

import json
import pathlib
import sys
from collections import Counter


def main() -> int:
    report_root = pathlib.Path(sys.argv[1])
    counts: Counter[str] = Counter()
    case_files = 0
    opening_handshake_incomplete = 0
    first_failure = ""
    for path in sorted(report_root.rglob("*.json")):
        try:
            value = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            continue
        if not isinstance(value, dict) or "behavior" not in value or "id" not in value:
            continue
        case_files += 1
        behavior = str(value.get("behavior", "UNKNOWN"))
        counts[behavior] += 1
        if value.get("httpResponse") == "?":
            opening_handshake_incomplete += 1
        if not first_failure and behavior.upper() == "FAILED":
            first_failure = (
                f"case-{value.get('id', 'unknown')}:"
                f"{value.get('resultClose') or value.get('result') or 'failed'}"
            ).replace(";", ",").replace("\n", " ")
    fields = [f"cases={case_files}"]
    fields.extend(f"{key.lower()}={counts[key]}" for key in sorted(counts))
    fields.append(f"opening-handshake-incomplete={opening_handshake_incomplete}")
    if first_failure:
        fields.append(f"first-failure={first_failure}")
    accepted = case_files > 0 and not any(
        name.upper() in {"FAILED", "NON-STRICT", "UNIMPLEMENTED"} and count > 0
        for name, count in counts.items()
    )
    fields.append(f"result={'accepted' if accepted else 'review-required'}")
    print(";".join(fields))
    if case_files == 0:
        return 2
    return 0 if accepted else 1


if __name__ == "__main__":
    raise SystemExit(main())
