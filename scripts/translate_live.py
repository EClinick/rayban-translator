#!/usr/bin/env python3
"""Prototype live run: microphone to translated speech. Ctrl-C stops it."""

import argparse
import signal
import sys
import threading
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from translator import audio, config  # noqa: E402
from translator.interfaces import SetupError  # noqa: E402
from translator.timing import LatencyLog  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--from", dest="source", default="th", choices=["th", "en"])
    parser.add_argument("--to", dest="target", default="en", choices=["th", "en", "es"])
    parser.add_argument("--input", help='part of a device name, e.g. "MacBook"')
    parser.add_argument("--output", help="part of a device name")
    args = parser.parse_args()
    if args.source == args.target:
        parser.error("--from and --to must differ")
    try:
        settings = config.load()
        source = args.input or settings["audio"]["input"]
        target = args.output or settings["audio"]["output"]
        audio.find_device(source, "input"), audio.find_device(target, "output")
        print("Loading models. The first run downloads them.")
        backend = config.create_backend(
            settings, args.source, args.target,
            run={"kind": "mic", "input": source, "output": target},
            on_text=lambda language, text: print(f"  {language}: {text}", flush=True))
        log, stop = LatencyLog(), threading.Event()
        signal.signal(signal.SIGINT, lambda *_: stop.set())
        microphone, player = audio.open_pair(source, target)
        print(f"Listening ({args.source} to {args.target}). Ctrl-C to stop.", flush=True)
        backend.run(microphone.stream(stop), player, log)
        microphone.close()
        player.drain()
        player.close()
        print(f"\nTimings: {log.path}\nSummary: .venv/bin/python scripts/latency_report.py")
        return 0
    except SetupError as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
