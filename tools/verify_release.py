#!/usr/bin/env python3
"""Release gate for music-player-lab APK (v2.9.56, after the 2.9.55
in-app/system version mismatch incident — the SAME class of bug as the
v2.9.39 drift).

Run AFTER `flutter build apk --release`, BEFORE copying to dist/apk.
Exits non-zero on any failure so it can gate a script/hook.

Checks:
  1. lib/gen/version.g.dart matches pubspec.yaml version (the exact
     2.9.55 failure: generator not run before build).
  2. APK resources.arsc contains drawable/ic_notification and the
     audio_service icons (release resource-shrink crash, v2.9.52).
  3. dist/apk/version.json, if present, matches the APK's actual
     versionCode/versionName (aapt badging).
Usage:
  python tools/verify_release.py [path/to/app-release.apk]
  (default: apps/mini_player/build/app/outputs/flutter-apk/app-release.apk)
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "apps" / "mini_player"
SDK = Path(r"D:\tools\Security\Reverse\Android\dev\AndroidSDK")
AAPT = next(iter(sorted((SDK / "build-tools").glob("*/aapt.exe"))), None)


def fail(msg: str) -> None:
    print(f"FAIL: {msg}")


def ok(msg: str) -> None:
    print(f"ok:   {msg}")


def read_pubspec_version() -> tuple[str, int]:
    text = (APP / "pubspec.yaml").read_text(encoding="utf-8")
    m = re.search(r"^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$",
                  text, re.M)
    if not m:
        raise SystemExit("FAIL: no version: line in pubspec.yaml")
    return f"{m[1]}.{m[2]}.{m[3]}", int(m[4])


def read_gen_version() -> tuple[str | None, int | None]:
    f = APP / "lib" / "gen" / "version.g.dart"
    if not f.exists():
        return None, None
    m = re.search(r"kGenVersionCode = (\d+)", f.read_text(encoding="utf-8"))
    n = re.search(r"kGenVersionName = '([^']+)'", f.read_text(encoding="utf-8"))
    return (n.group(1) if n else None, int(m.group(1)) if m else None)


def apk_badging(apk: Path) -> dict:
    out = subprocess.run(
        [str(AAPT), "dump", "badging", str(apk)],
        capture_output=True, text=True, check=True).stdout
    v = re.search(r"versionCode='(\d+)' versionName='([^']+)'", out)
    return {"code": int(v.group(1)), "name": v.group(2)} if v else {}


def apk_has_resource(apk: Path, pattern: str) -> bool:
    out = subprocess.run(
        [str(AAPT), "dump", "resources", str(apk)],
        capture_output=True, text=True, check=True).stdout
    return bool(re.search(pattern, out))


def main() -> int:
    apk_arg = sys.argv[1] if len(sys.argv) > 1 else \
        str(APP / "build" / "app" / "outputs" / "flutter-apk" / "app-release.apk")
    apk = Path(apk_arg)
    errors: list[str] = []

    if not apk.exists():
        fail(f"APK not found: {apk}")
        return 1

    pub_name, pub_code = read_pubspec_version()
    gen_name, gen_code = read_gen_version()

    # -- Check 1: generated version matches pubspec (2.9.55 incident) --
    if gen_name != pub_name or gen_code != pub_code:
        errors.append(
            f"version.g.dart ({gen_name}+{gen_code}) != pubspec.yaml "
            f"({pub_name}+{pub_code}) — run: dart run tool/gen_version.dart, "
            f"then REBUILD the APK")
    else:
        ok(f"gen version matches pubspec: {pub_name}+{pub_code}")

    # -- Check 2: APK actual badging matches pubspec --
    if AAPT is None:
        errors.append("aapt.exe not found under Android SDK build-tools")
    else:
        badging = apk_badging(apk)
        if badging.get("name") != pub_name or badging.get("code") != pub_code:
            errors.append(
                f"APK badging ({badging.get('name')}+{badging.get('code')}) "
                f"!= pubspec ({pub_name}+{pub_code}) — stale build? rebuild")
        else:
            ok(f"APK badging matches pubspec: {pub_name}+{pub_code}")
        # -- Check 3: crash-prevention resources survived shrink --
        if not apk_has_resource(apk, r"drawable/ic_notification"):
            errors.append("drawable/ic_notification missing from APK "
                          "resources (v2.9.52 crash regression)")
        else:
            ok("drawable/ic_notification present in APK resources")
        if "audio_service" not in subprocess.run(
                [str(AAPT), "dump", "resources", str(apk)],
                capture_output=True, text=True).stdout:
            errors.append("audio_service icons missing from APK resources")
        else:
            ok("audio_service icons present in APK resources")

    # -- Check 4: dist/apk/version.json consistency (if publishing) --
    vjson = ROOT / "dist" / "apk" / "version.json"
    if vjson.exists():
        try:
            d = json.loads(vjson.read_text(encoding="utf-8"))
            vc, vn = d.get("versionCode") or d.get("code"), \
                d.get("versionName") or d.get("version")
            if vc != pub_code or vn != pub_name:
                errors.append(
                    f"dist/apk/version.json ({vn}+{vc}) != pubspec "
                    f"({pub_name}+{pub_code}) — update version.json")
            else:
                ok(f"dist/apk/version.json matches: {pub_name}+{pub_code}")
        except Exception as e:
            errors.append(f"dist/apk/version.json unreadable: {e}")

    if errors:
        print("\n=== RELEASE BLOCKED ===")
        for e in errors:
            print(f"  - {e}")
        return 1
    print("\n=== RELEASE OK ===")
    return 0


if __name__ == "__main__":
    sys.exit(main())
