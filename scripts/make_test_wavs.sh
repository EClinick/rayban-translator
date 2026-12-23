#!/bin/bash
# Generates the clips listed in scripts/assets/clips.json with macOS voices (16 kHz mono 16-bit).
# They stay on this Mac: Apple's licence does not allow publishing recordings of its voices.
set -euo pipefail
cd "$(dirname "$0")/assets"
python=../../.venv/bin/python
[ -x "$python" ] || python=python3
"$python" - <<'PY'
import json, subprocess, sys
voices = {"th": "Kanya", "en": "Samantha"}
installed = {line.split()[0] for line in subprocess.run(
    ["say", "-v", "?"], capture_output=True, text=True, check=True).stdout.splitlines() if line}
# `say` reports success even when the voice does not exist.
missing = set(voices.values()) - installed
if missing:
    sys.exit(f"Missing macOS voice: {', '.join(sorted(missing))}. Add it under System Settings > "
             "Accessibility > Spoken Content > System Voice > Manage Voices, then run "
             "scripts/make_test_wavs.sh.")
clips = json.load(open("clips.json", encoding="utf-8"))
for clip in clips:
    subprocess.run(["say", "-v", voices[clip["language"]], "-o", clip["file"],
                    "--file-format=WAVE", "--data-format=LEI16@16000", clip["text"]], check=True)
print(f"Generated {len(clips)} test clips in scripts/assets")
PY
