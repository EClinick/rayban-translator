#!/usr/bin/env python3
"""Median and p90 per stage from latency logs. Standard library only.

With no arguments it reads the newest log. Runs are grouped by direction, audio source and
engines, so synthetic and real-microphone numbers never mix.
"""

import argparse
import json
import math
import statistics
import sys
from collections import defaultdict
from pathlib import Path

LOGS = Path(__file__).resolve().parent.parent / "logs"
STAGES = {
    "stt_final": "speech end -> STT final",
    "first_token": "STT final -> first translation token",
    "full_translation": "STT final -> full translation",
    "tts_first_audio": "first clause -> TTS first audio",
    "playout": "TTS first audio -> audio out",
    "end_to_end": "END TO END: speech end -> audio out",
    "local_stages_only": "speech end -> audio out, NO translation",
}


def p90(values: list) -> float:
    """Nearest rank: the smallest value that at least 90% of the values do not exceed."""
    return sorted(values)[math.ceil(0.9 * len(values)) - 1]


def group_key(record: dict) -> tuple:
    run = record.get("run", {})
    usage = record.get("usage") or {}
    return (f"{record['source']} -> {record['target']}", run.get("kind", "?"),
            run.get("backend", "?"), f"STT {run.get('stt')}",
            f"translator {usage.get('model') or run.get('translator') or 'skipped'}",
            f"TTS {run.get('tts')}", f"output {run.get('output', '?')}")


def report(records: list) -> None:
    groups = defaultdict(list)
    for record in records:
        groups[group_key(record)].append(record)
    for key, rows in groups.items():
        good = [r for r in rows if not r.get("error")]
        print("\n" + " | ".join(key))
        failed = len(rows) - len(good)
        print(f"  utterances: {len(good)}" + (f", failed: {failed}" if failed else ""))
        print(f"  {'stage (ms)':<42}{'n':>4}{'median':>9}{'p90':>9}")
        for stage, label in STAGES.items():
            values = [r["stages_ms"][stage] for r in good
                      if r["stages_ms"].get(stage) is not None]
            if values:
                print(f"  {label:<42}{len(values):>4}{statistics.median(values):>9.0f}"
                      f"{p90(values):>9.0f}")
        usage = [r["usage"] for r in good if r.get("usage")]
        if usage:
            total = {k: sum(u[k] for u in usage)
                     for k in ("input_tokens", "cached_tokens", "output_tokens",
                               "reasoning_tokens")}
            print(f"  tokens: {total['input_tokens']} in ({total['cached_tokens']} cached), "
                  f"{total['output_tokens']} out ({total['reasoning_tokens']} reasoning), "
                  f"{(total['input_tokens'] + total['output_tokens']) / len(usage):.0f} "
                  "per utterance")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("logs", nargs="*", type=Path)
    paths = parser.parse_args().logs or sorted(LOGS.glob("latency-*.jsonl"))[-1:]
    if not paths:
        print("No latency logs yet. Run scripts/latency_bench.py or scripts/translate_live.py.")
        return 1
    records, unreadable = [], 0
    for path in paths:
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except OSError as error:
            print(f"Cannot read {path}: {error.strerror}", file=sys.stderr)
            return 1
        for line in filter(str.strip, lines):
            try:
                record = json.loads(line)
                record["stages_ms"], record["source"], record["target"]
                records.append(record)
            except (ValueError, KeyError, TypeError):
                unreadable += 1
    print("Log: " + ", ".join(str(p) for p in paths))
    if unreadable:
        print(f"Skipped {unreadable} unreadable line(s).")
    report(records)
    return 0


if __name__ == "__main__":
    sys.exit(main())
