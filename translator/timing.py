"""Per-utterance timing: one JSON line each, in logs/latency-YYYYMMDD.jsonl."""

from __future__ import annotations

import json
import threading
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

LOG_DIR = Path(__file__).resolve().parent.parent / "logs"

# stage: (from event, to event). Reports print them in this order.
STAGES = {
    "stt_final": ("speech_end", "stt_final"),
    "first_token": ("stt_final", "first_token"),
    "full_translation": ("stt_final", "translation_done"),
    "tts_first_audio": ("tts_start", "tts_first_audio"),
    "playout": ("tts_first_audio", "audio_out"),
    "end_to_end": ("speech_end", "audio_out"),
}


@dataclass
class UtteranceTiming:
    """Monotonic times, in seconds, of what happened to one utterance. None means it did not."""

    source: str
    target: str
    # What produced it: engine names, "mic" or "synthetic-wav", and so on.
    run: dict[str, Any] = field(default_factory=dict)
    speech_start: float | None = None
    speech_end: float | None = None
    stt_final: float | None = None
    first_token: float | None = None
    translation_done: float | None = None
    tts_start: float | None = None
    tts_first_audio: float | None = None
    audio_out: float | None = None
    # A skipped translation makes speech end to audio out meaningless as an end-to-end figure.
    translation_skipped: bool = False
    usage: Any = None
    error: str | None = None
    text: dict[str, str] | None = None

    def stages_ms(self) -> dict[str, float | None]:
        result: dict[str, float | None] = {}
        for name, (start, end) in STAGES.items():
            a, b = getattr(self, start), getattr(self, end)
            result[name] = None if a is None or b is None else round((b - a) * 1000, 1)
        if self.translation_skipped:
            result["local_stages_only"] = result["end_to_end"]
            result["end_to_end"] = result["first_token"] = result["full_translation"] = None
        return result

    def to_json(self) -> dict[str, Any]:
        origin = self.speech_start if self.speech_start is not None else self.speech_end or 0.0
        events = ("speech_start", "speech_end", "stt_final", "first_token", "translation_done",
                  "tts_start", "tts_first_audio", "audio_out")
        skipped = ("first_token", "translation_done") if self.translation_skipped else ()
        record = {
            "logged_at": datetime.now().astimezone().isoformat(timespec="milliseconds"),
            "source": self.source,
            "target": self.target,
            "run": self.run,
            "translation_skipped": self.translation_skipped,
            "events_ms": {
                e: None if getattr(self, e) is None or e in skipped
                else round((getattr(self, e) - origin) * 1000, 1)
                for e in events
            },
            "stages_ms": self.stages_ms(),
            "usage": asdict(self.usage) if self.usage else None,
            "error": self.error,
        }
        if self.text:
            record["text"] = self.text
        return record


class LatencyLog:
    """Appends utterances to a dated file. What was said is left out unless asked for."""

    def __init__(self, path: Path | None = None):
        self.path = path or LOG_DIR / f"latency-{datetime.now():%Y%m%d}.jsonl"
        self._lock = threading.Lock()

    def __call__(self, utterance: UtteranceTiming) -> None:
        line = json.dumps(utterance.to_json(), ensure_ascii=False)
        with self._lock:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            with self.path.open("a", encoding="utf-8") as out:
                out.write(line + "\n")
