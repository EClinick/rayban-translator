#!/usr/bin/env python3
"""List CoreAudio devices and highlight the glasses. Read-only, standard library only."""

from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from translator import coreaudio as ca  # noqa: E402

BOLD, GREEN, YELLOW, RESET = (
    ("\033[1m", "\033[32m", "\033[33m", "\033[0m") if sys.stdout.isatty() else ("", "", "", "")
)


def print_devices(devices: list[ca.Device]) -> None:
    print(f"{BOLD}CoreAudio devices{RESET}")
    for d in devices:
        color, mark = (GREEN, ">>>") if d.is_glasses else ("", "   ")
        roles = [r for r, on in (("default input", d.default_input),
                                 ("default output", d.default_output)) if on]
        role_text = f"  [{', '.join(roles)}]" if roles else ""
        print(f"{color}{mark} {d.name}{role_text}{RESET}")
        print(f"      {d.transport}, in={d.inputs} ch, out={d.outputs} ch, "
              f"rate={d.rate:.0f} Hz, supports={', '.join(d.available_rates) or '?'}")


def print_bluetooth() -> bool:
    """Show the glasses' block from system_profiler. Returns True if they are paired."""
    print(f"\n{BOLD}Bluetooth (system_profiler){RESET}")
    try:
        text = subprocess.run(
            ["system_profiler", "SPBluetoothDataType"],
            capture_output=True, text=True, timeout=60, check=False,
        ).stdout
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"   unavailable: {error}")
        return False
    section, found, block_indent = "", False, None
    for line in text.splitlines():
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip())
        if block_indent is not None and indent > block_indent:
            # Serial numbers and addresses do not belong in a pasted log.
            if not re.search(r"serial|address", line, re.IGNORECASE):
                print(f"      {line.strip()}")
            continue
        block_indent = None
        label = line.strip().rstrip(":")
        if label in ("Connected", "Not Connected"):
            section = label
        elif line.rstrip().endswith(":") and section and ca.GLASSES_RE.search(label):
            print(f"{GREEN}>>> {label}: {section}{RESET}")
            found, block_indent = True, indent
    if not found:
        print("   No paired device matches Ray-Ban/Meta/Oakley.")
    return found


def print_codec_log(minutes: int) -> None:
    """bluetoothd names the negotiated HFP/A2DP codec in the unified log."""
    print(f"\n{BOLD}Bluetooth codec log, last {minutes} min{RESET}")
    try:
        result = subprocess.run(
            ["/usr/bin/log", "show", "--style", "compact", "--last", f"{minutes}m",
             "--predicate", 'process == "bluetoothd"'],
            capture_output=True, text=True, timeout=120, check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"   unavailable: {error}")
        return
    if result.returncode:
        print(f"   unavailable (needs an admin account): {result.stderr.strip()[:200]}")
        return
    wanted = re.compile(r"HFPAudioDevice|setAudioCodec|Selected preferred codec|A2DP configured at|"
                        r"A2DP Latency", re.IGNORECASE)
    mac_address = re.compile(r"\b(?:[0-9A-F]{2}[:-]){5}[0-9A-F]{2}\b", re.IGNORECASE)
    lines = [mac_address.sub("<address>", x) for x in result.stdout.splitlines() if wanted.search(x)]
    for line in lines[-20:]:
        print(f"   {line}")
    if not lines:
        print("   No codec lines. Reconnect the glasses or run record_test.py, then probe again.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log-minutes", type=int, default=30,
                        help="how far back to search the Bluetooth log (0 skips it)")
    args = parser.parse_args()

    devices = ca.devices()
    print_devices(devices)
    paired = print_bluetooth()
    if args.log_minutes > 0:
        print_codec_log(args.log_minutes)

    glasses = [d for d in devices if d.is_glasses]
    mic = next((d for d in glasses if d.inputs), None)
    speaker = next((d for d in glasses if d.outputs), None)
    print(f"\n{BOLD}Result{RESET}")
    if mic:
        print(f"{GREEN}   PASS mic:     {mic.name} at {mic.rate:.0f} Hz "
              f"({ca.hfp_codec_guess(mic.rate)}){RESET}")
    else:
        print(f"{YELLOW}   MISSING mic:  no glasses input device{RESET}")
    if speaker:
        print(f"{GREEN}   PASS speaker: {speaker.name} at {speaker.rate:.0f} Hz{RESET}")
    else:
        print(f"{YELLOW}   MISSING speaker: no glasses output device{RESET}")
    if not (mic and speaker):
        print("   Paired but not exposed as audio: turn off Bluetooth on the phone, reconnect "
              "from the Mac, retry." if paired else
              "   Pair the glasses first: see 'Pair the glasses with the Mac' in "
              "docs/phase0-report.md.")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
