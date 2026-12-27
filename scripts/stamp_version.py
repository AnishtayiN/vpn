#!/usr/bin/env python3
"""Stamp the release version everywhere it is hardcoded.

Single source of truth: pubspec.yaml. This script writes the same version
into pubspec.yaml and the AppInfo default (lib/app_info.dart) so a dev
build never reports an older version than the last release — the
force-update gate compares AppInfo.version against the latest release and
a stale default would retire the build immediately.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def parse(raw: str) -> tuple[str, int]:
    v = raw.strip().lstrip("vV")
    if not re.fullmatch(r"\d+\.\d+\.\d+", v):
        raise SystemExit(
            f"Invalid version '{raw}'. Use semantic version like 1.0.0"
        )
    major, minor, patch = (int(p) for p in v.split("."))
    for part, name in ((minor, "minor"), (patch, "patch")):
        if part >= 100:
            raise SystemExit(
                f"{name} version component {part} >= 100 would collide with "
                "the next component in the numeric version code; bump the "
                "major version instead"
            )
    code = major * 10000 + minor * 100 + patch
    # Google Play / Android versionCode ceiling (Phase 8).
    assert code <= 2100000000, f"versionCode {code} exceeds 2100000000"
    if code < 1:
        code = 1
    return v, code


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit("usage: stamp_version.py 1.2.3")
    version, code = parse(sys.argv[1])
    pubspec = ROOT / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    text = re.sub(r"^version:.*$", f"version: {version}+{code}", text, count=1, flags=re.M)
    pubspec.write_text(text, encoding="utf-8")
    app_info = ROOT / "lib" / "app_info.dart"
    text = app_info.read_text(encoding="utf-8")
    text, n = re.subn(
        r"(String\.fromEnvironment\('VOIDRAU_VERSION', defaultValue: ')[^']+(')",
        rf"\g<1>{version}\g<2>", text, count=1)
    if n != 1:
        raise SystemExit("AppInfo.version default not found in lib/app_info.dart")
    app_info.write_text(text, encoding="utf-8")
    print(f"stamped version {version} code {code} (pubspec + AppInfo)")


if __name__ == "__main__":
    main()
