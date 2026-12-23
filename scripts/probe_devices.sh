#!/bin/bash
# Lists audio devices and highlights the glasses. Changes nothing and needs no packages.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ -x .venv/bin/python ]; then
  python=.venv/bin/python
elif xcode-select -p >/dev/null 2>&1 || [ "$(command -v python3)" != /usr/bin/python3 ]; then
  python=python3
else
  echo "Python 3 is missing. Run 'xcode-select --install', then try again." >&2
  exit 2
fi
exec "$python" scripts/probe_devices.py "$@"
