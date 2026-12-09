#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter create --no-pub --platforms="${1:-android,macos,windows,linux}" --org dev.mochi --project-name mochi .
if [[ "${OSTYPE:-}" == msys* || "${OSTYPE:-}" == cygwin* ]]; then
  python tool/configure_platforms.py
else
  python3 tool/configure_platforms.py
fi
flutter pub get
