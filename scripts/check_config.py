#!/usr/bin/env python3
"""Ensure olddefconfig/build.sh did not alter the verified PD2A configuration."""

import argparse
from pathlib import Path
import re

ALLOWED = {"CONFIG_UNUSED_KSYMS_WHITELIST"}
REQUIRED = {
    "CONFIG_MODULES": "y",
    "CONFIG_MODVERSIONS": "y",
    "CONFIG_LTO_CLANG": "y",
    "CONFIG_LTO_CLANG_FULL": "y",
    "CONFIG_CFI_CLANG": "y",
    "CONFIG_SHADOW_CALL_STACK": "y",
    "CONFIG_ARM64_BTI_KERNEL": "y",
    "CONFIG_WERROR": "y",
    "CONFIG_TRIM_UNUSED_KSYMS": "y",
    "CONFIG_SECURITY_SELINUX": "y",
    "CONFIG_MODULE_SIG": "n",
}


def parse(path: Path):
    result = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        match = re.match(r"^(CONFIG_[A-Z0-9_]+)=(.*)$", raw)
        if match:
            result[match.group(1)] = match.group(2)
            continue
        match = re.match(r"^# (CONFIG_[A-Z0-9_]+) is not set$", raw)
        if match:
            result[match.group(1)] = "n"
    return result


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("verified_input", type=Path)
    parser.add_argument("built", type=Path)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    before = parse(args.verified_input)
    after = parse(args.built)

    differences = []
    for key in sorted(set(before) | set(after)):
        if key in ALLOWED:
            continue
        if before.get(key) != after.get(key):
            differences.append(f"{key}: {before.get(key, '<absent>')} -> {after.get(key, '<absent>')}")
    required_failures = [
        f"{key}: expected {expected}, got {after.get(key, '<absent>')}"
        for key, expected in REQUIRED.items()
        if after.get(key) != expected
    ]
    whitelist = after.get("CONFIG_UNUSED_KSYMS_WHITELIST", "")
    if not whitelist.startswith('"') or not whitelist.endswith('"') or "abi_symbollist.raw" not in whitelist:
        required_failures.append("CONFIG_UNUSED_KSYMS_WHITELIST does not name an abi_symbollist.raw file")

    lines = [
        f"Verified input options: {len(before)}",
        f"Built options: {len(after)}",
        f"Unexpected value differences: {len(differences)}",
        f"Required-option failures: {len(required_failures)}",
        "The whitelist path is allowed to differ; its contents are checked separately.",
        "",
        "Unexpected differences:",
        *differences,
        "",
        "Required-option failures:",
        *required_failures,
    ]
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print("\n".join(lines))
    return 1 if differences or required_failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
