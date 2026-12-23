#!/bin/bash
# Regenerates the bundled test clips with macOS voices (24 kHz mono 16-bit, the Realtime API format).
# If a voice is missing: System Settings > Accessibility > Spoken Content > System Voice > Manage Voices.
set -euo pipefail
cd "$(dirname "$0")/assets"
make_clip() {
  local voice=$1 file=$2 text=$3
  if ! say -v '?' | grep -q "^$voice "; then
    echo "Voice '$voice' is not installed; see the comment at the top of this script." >&2
    exit 1
  fi
  say -v "$voice" -o "$file" --file-format=WAVE --data-format=LEI16@24000 "$text"
  echo "$file: $(afinfo "$file" | awk '/estimated duration/ {print $3}') s"
}
make_clip Kanya th.wav "ขอโทษครับ สถานีรถไฟฟ้าที่ใกล้ที่สุดอยู่ที่ไหนครับ"
make_clip Samantha en.wav "Excuse me, how much does this cost, and can I pay by card?"
