#!/bin/bash
# Sets up everything inside this folder: Python 3.12, .venv, the macOS voice helper and test clips.
# No root, nothing installed system-wide. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Apple's command line tools are missing. Run 'xcode-select --install', then try again." >&2
  exit 2
fi
export UV_PYTHON_INSTALL_DIR="$PWD/.tools/python"
if command -v uv >/dev/null; then
  uv=uv
else
  [ -x .tools/uv/bin/uv ] || { python3 -m venv .tools/uv && .tools/uv/bin/pip install -q uv; }
  uv=.tools/uv/bin/uv
fi
"$uv" venv --quiet --allow-existing --python 3.12 .venv
"$uv" pip install --quiet --python .venv/bin/python -r requirements.txt
mkdir -p build
swiftc -swift-version 5 -O native/apple_tts.swift -o build/apple_tts
scripts/make_test_wavs.sh
echo "Ready: $(.venv/bin/python --version) in .venv"
