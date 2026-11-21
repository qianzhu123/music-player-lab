#!/usr/bin/env bash
# Release build for mini_player APK. ALWAYS use this instead of raw
# `flutter build apk` — it regenerates lib/gen/version.g.dart from
# pubspec.yaml first, so the in-app version can never drift from the
# package version (the v2.9.39 "app shows 2.9.38" bug).
#
# Usage: tools/build_apk.sh   (from repo root or anywhere; paths absolute)
set -euo pipefail

FLUTTER_BIN="/d/tools/Dev/Runtime/flutter_3.44.8/bin"
APP_DIR="/d/code/myweb/music-player-lab/apps/mini_player"

cd "$APP_DIR"
export PATH="$FLUTTER_BIN:$PATH"

dart run tool/gen_version.dart
flutter build apk --release "$@"

echo "APK: $APP_DIR/build/app/outputs/flutter-apk/app-release.apk"
