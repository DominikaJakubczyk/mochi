#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter create --platforms=android,macos,windows,linux --org dev.mochi --project-name mochi .
python3 tool/configure_platforms.py
flutter pub get
