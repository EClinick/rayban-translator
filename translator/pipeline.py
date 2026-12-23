"""The local backend: STT, translation and TTS joined, with every stage timed."""

from __future__ import annotations

import queue
import re
import threading
import time
from collections.abc import Callable, Iterable, Iterator
from typing import Any

import numpy as np

from .interfaces import (STT_RATE, AudioOut, SpeechToText, TextToSpeech, Transcript, Translator)
from .timing import UtteranceTiming

# Thai does not use sentence punctuation; a space there separates phrases.
_BOUNDARY = {"th": re.compile(r"[\s.!?,;:]+"), "": re.compile(r"[.!?,;:]+\s+")}
MIN_CLAUSE_CHARS = 12
CLOCK_DRIFT = 2e-4


def clauses(pieces: Iterable[str], language: str) -> Iterator[str]:
    """Regroup streamed text into clauses long enough to sound natural on their own."""
    boundary = _BOUNDARY.get(language, _BOUNDARY[""])
    text = ""
    for piece in pieces:
        text += piece
        while match := boundary.search(text, MIN_CLAUSE_CHARS):
            yield text[:match.end()].strip()
            text = text[match.end():]
    if text.strip():
        yield text.strip()


class LocalPipeline:
    def __init__(self, source: str, target: str, stt: SpeechToText, tts: TextToSpeech,
                 translator: Translator | None, run: dict[str, Any] | None = None,
                 stand_in: Callable[[str], str] | None = None, log_text: bool = False,
                 on_text: Callable[[str, str], None] | None = None):
        """Without a translator, `stand_in` supplies text for TTS so local stages can be timed."""
        if (translator is None) == (stand_in is None):
            raise ValueError("Give either a translator or a stand-in.")
        self._source, self._target = source, target
        self._stt, self._tts, self._translator = stt, tts, translator
        self._stand_in, self._log_text = stand_in, log_text
        self._on_text = on_text or (lambda *_: None)
        self._run = {"backend": "local-pipeline", "stt": type(stt).__name__, "tts": tts.name,
                     "translator": translator.name if translator else None, **(run or {})}

    def run(self, audio: Iterable[np.ndarray], out: AudioOut,
            log: Callable[[UtteranceTiming], None]) -> None:
        phrases: queue.Queue = queue.Queue()
        worker = threading.Thread(target=self._speak_all, args=(phrases, out, log), daemon=True)
        worker.start()
        received = 0
        anchor = float("inf")
        try:
            for chunk in audio:
                received += len(chunk)
                # Stream position 0 on the monotonic clock. The earliest estimate is the true one:
                # a late chunk only means this loop was busy. The leak follows clock drift.
                anchor = min(anchor + CLOCK_DRIFT * len(chunk) / STT_RATE,
                             time.monotonic() - received / STT_RATE)
                for transcript in self._stt.accept(chunk):
                    self._handle(transcript, anchor, phrases)
            for transcript in self._stt.finish():
                self._handle(transcript, anchor, phrases)
        finally:
            phrases.put(None)
            worker.join()

    def _handle(self, transcript: Transcript, anchor: float, phrases: queue.Queue) -> None:
        if not transcript.is_final:
            return
        timing = UtteranceTiming(
            self._source, self._target, run=self._run,
            speech_start=anchor + transcript.start, speech_end=anchor + transcript.end,
            stt_final=time.monotonic(), translation_skipped=self._translator is None)
        phrases.put((transcript.text, timing))

    def _speak_all(self, phrases: queue.Queue, out: AudioOut,
                   log: Callable[[UtteranceTiming], None]) -> None:
        while (item := phrases.get()) is not None:
            text, timing = item
            heard = threading.Event()
            try:
                self._speak(text, timing, out, heard)
            except Exception as error:  # One failed phrase must not end the conversation.
                timing.error = f"{type(error).__name__}: {error}"
                self._on_text("error", timing.error)
            if timing.tts_first_audio is not None:
                # Playback of the previous phrase may still be ahead of this one.
                heard.wait(30)
            log(timing)

    def _speak(self, text: str, timing: UtteranceTiming, out: AudioOut,
               heard: threading.Event) -> None:
        self._on_text(self._source, text)
        translated: list[str] = []

        def pieces() -> Iterator[str]:
            stream = (self._translator.translate(text, self._source, self._target)
                      if self._translator else iter([self._stand_in(text)]))
            for piece in stream:
                if timing.first_token is None and piece.strip():
                    timing.first_token = time.monotonic()
                translated.append(piece)
                yield piece
            timing.translation_done = time.monotonic()
            if self._translator:
                timing.usage = self._translator.last_usage()

        def reached_device(at: float) -> None:
            timing.audio_out = at
            heard.set()

        # Translation keeps streaming while earlier clauses are synthesized.
        ready: queue.Queue = queue.Queue()

        def collect() -> None:
            try:
                for clause in clauses(pieces(), self._target):
                    ready.put(clause)
                ready.put(None)
            except Exception as error:
                ready.put(error)

        threading.Thread(target=collect, daemon=True).start()
        while (clause := ready.get()) is not None:
            if isinstance(clause, Exception):
                raise clause
            if timing.tts_start is None:
                timing.tts_start = time.monotonic()
            for samples in self._tts.stream(clause):
                if timing.tts_first_audio is None:
                    timing.tts_first_audio = time.monotonic()
                    out.play(samples, self._tts.sample_rate, reached_device)
                else:
                    out.play(samples, self._tts.sample_rate)
        full = "".join(translated).strip()
        self._on_text(self._target, full)
        if self._log_text:
            timing.text = {"source": text, "target": full}
