#!/usr/bin/env python3
"""Download a public Android CI artifact through its short-lived viewer URL."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import sys
import time
import urllib.request


def open_url(url: str, timeout: int = 90):
    request = urllib.request.Request(url, headers={"User-Agent": "pd2a-stock-build/1.0"})
    return urllib.request.urlopen(request, timeout=timeout)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("viewer_url")
    parser.add_argument("output", type=Path)
    parser.add_argument("--sha256", required=True)
    args = parser.parse_args()

    last_error = None
    for attempt in range(1, 5):
        try:
            with open_url(args.viewer_url) as response:
                page = response.read().decode("utf-8", "strict")
            match = re.search(r"var JSVariables = (\{.*?\});", page, re.DOTALL)
            if not match:
                raise RuntimeError("Android CI viewer did not expose artifact metadata")
            metadata = json.loads(match.group(1))
            artifact_url = metadata["artifactUrl"]
            if not artifact_url.startswith("https://storage.googleapis.com/android-build/"):
                raise RuntimeError("Unexpected Android CI artifact host")

            args.output.parent.mkdir(parents=True, exist_ok=True)
            temporary = args.output.with_suffix(args.output.suffix + ".part")
            digest = hashlib.sha256()
            with open_url(artifact_url, timeout=180) as response, temporary.open("wb") as output:
                while True:
                    block = response.read(1024 * 1024)
                    if not block:
                        break
                    digest.update(block)
                    output.write(block)
            actual = digest.hexdigest()
            if actual.lower() != args.sha256.lower():
                temporary.unlink(missing_ok=True)
                raise RuntimeError(f"SHA-256 mismatch: expected {args.sha256}, got {actual}")
            temporary.replace(args.output)
            print(f"Verified {args.output.name}: {args.output.stat().st_size} bytes, sha256={actual}")
            return 0
        except Exception as error:  # Network failures are retried; hash failures are not hidden.
            last_error = error
            print(f"Download attempt {attempt} failed: {error}", file=sys.stderr)
            if attempt < 4:
                time.sleep(attempt * 5)
    print(f"Unable to fetch required Android CI artifact: {last_error}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
