#!/bin/bash
# Creates .venv in this repo and installs requirements.txt into it. No root, nothing global.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 9))' 2>/dev/null; then
  echo "Python 3.9 or later is needed. Run 'xcode-select --install', then try again." >&2
  exit 2
fi
python3 -m venv .venv
.venv/bin/python -m pip install --quiet --disable-pip-version-check -r requirements.txt
echo "Ready: $(.venv/bin/python --version) in .venv"
