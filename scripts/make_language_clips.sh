#!/bin/bash
# Generates the Language check's clips, one per language, from the sentences in clips.json.
# They stay on this Mac: Apple's licence does not allow publishing recordings of its voices.
# Without them the app makes the same clips itself, with the iPhone's voices.
set -euo pipefail
cd "$(dirname "$0")/../ios/App/LanguageCheck/Clips"
python3 - <<'PY'
import json, os, subprocess, sys
clips = json.load(open("clips.json", encoding="utf-8"))
installed = subprocess.run(["say", "-v", "?"], capture_output=True, text=True, check=True).stdout.splitlines()
# `say` reports success even when the voice does not exist.
missing = {clip["voice"] for clip in clips.values()} - {line.split()[0] for line in installed if line}
if missing:
    sys.exit(f"Missing macOS voice: {', '.join(sorted(missing))}. Add it under System Settings > "
             "Accessibility > Spoken Content > System Voice > Manage Voices, then run this again.")
total = 0
for language, clip in clips.items():
    file = f"{language}.m4a"
    subprocess.run(["say", "-v", clip["voice"], "-o", "clip.aiff", clip["text"]], check=True)
    # `say` can write m4a itself, but pads each file with about 30 KB.
    subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", "-b", "32000", "--no-filler", "clip.aiff", file], check=True)
    os.remove("clip.aiff")
    total += os.path.getsize(file)
    print(f"{file}  {os.path.getsize(file) / 1024:.0f} KB")
print(f"Generated {len(clips)} clips, {total / 1024:.0f} KB in total")
PY
