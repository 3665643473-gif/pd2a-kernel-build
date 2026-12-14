#!/usr/bin/env python3
"""Strictly compare the stock vmlinux symbol baseline with a new Module.symvers."""

import argparse
from collections import Counter
import json
from pathlib import Path
import sys


def parse(path: Path):
    rows = {}
    duplicates = []
    malformed = []
    for number, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if not raw.strip():
            continue
        fields = raw.split("\t")
        if len(fields) < 4 or not fields[0].startswith("0x"):
            malformed.append({"line": number, "text": raw})
            continue
        crc, symbol, module, export_type = fields[:4]
        namespace = fields[4] if len(fields) > 4 else ""
        key = (module, symbol)
        if key in rows:
            duplicates.append({"module": module, "symbol": symbol, "line": number})
            continue
        rows[key] = {
            "crc": f"{int(crc, 16):08x}",
            "module": module,
            "symbol": symbol,
            "export_type": export_type,
            "namespace": namespace,
        }
    if malformed or duplicates:
        raise ValueError(f"Malformed or duplicate rows in {path}: malformed={len(malformed)}, duplicates={len(duplicates)}")
    return rows


def names(items):
    return sorted(items)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("baseline", type=Path)
    parser.add_argument("new_symvers", type=Path)
    parser.add_argument("--json", dest="json_report", type=Path, required=True)
    parser.add_argument("--text", dest="text_report", type=Path, required=True)
    args = parser.parse_args()

    old_all = parse(args.baseline)
    old_modules = Counter(module for module, _ in old_all)
    if old_modules != Counter({"vmlinux": 7100}):
        raise ValueError(f"Unexpected baseline composition: {dict(old_modules)}")
    new_all = parse(args.new_symvers)
    old = {symbol: row for (module, symbol), row in old_all.items()}
    new = {symbol: row for (module, symbol), row in new_all.items() if module == "vmlinux"}

    missing = names(set(old) - {symbol for module, symbol in new_all})
    moved = names(symbol for symbol in set(old) & {symbol for module, symbol in new_all} if symbol not in new)
    added = names(set(new) - set(old))
    common = set(old) & set(new)
    crc_changed = names(symbol for symbol in common if old[symbol]["crc"] != new[symbol]["crc"])
    export_changed = names(symbol for symbol in common if old[symbol]["export_type"] != new[symbol]["export_type"])
    namespace_changed = names(symbol for symbol in common if old[symbol]["namespace"] != new[symbol]["namespace"])

    categories = {
        "missing_symbols": missing,
        "moved_from_vmlinux": moved,
        "crc_changed": crc_changed,
        "export_type_changed": export_changed,
        "namespace_changed": namespace_changed,
        "added_vmlinux_exports": added,
    }
    details = {
        symbol: {"old": old[symbol], "new": new.get(symbol)}
        for category in categories.values()
        for symbol in category
    }
    failed = any(categories.values())
    report = {
        "verdict": "FAIL" if failed else "PASS",
        "baseline_symbols": len(old),
        "new_vmlinux_symbols": len(new),
        "counts": {name: len(items) for name, items in categories.items()},
        "changes": categories,
        "details": details,
    }
    args.json_report.parent.mkdir(parents=True, exist_ok=True)
    args.json_report.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    lines = [
        f"ABI verdict: {report['verdict']}",
        f"Baseline vmlinux symbols: {len(old)}",
        f"New vmlinux symbols: {len(new)}",
    ]
    for name, items in categories.items():
        lines.append(f"{name}: {len(items)}")
        lines.extend(f"  {symbol}" for symbol in items[:50])
        if len(items) > 50:
            lines.append(f"  ... {len(items) - 50} more; see JSON report")
    args.text_report.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
