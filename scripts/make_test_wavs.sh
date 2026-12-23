#!/bin/bash
# Regenerates the clips listed in scripts/assets/clips.json with macOS voices (16 kHz mono 16-bit).
# If a voice is missing: System Settings > Accessibility > Spoken Content > System Voice.
set -euo pipefail
cd "$(dirname "$0")/assets"
python3 - <<'PY'
import json, subprocess
voices = {"th": "Kanya", "en": "Samantha"}
for clip in json.load(open("clips.json", encoding="utf-8")):
    subprocess.run(["say", "-v", voices[clip["language"]], "-o", clip["file"],
                    "--file-format=WAVE", "--data-format=LEI16@16000", clip["text"]], check=True)
    print(clip["file"])
PY
