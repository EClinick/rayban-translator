"""The seams of the translator. Each stage can be replaced without touching the others."""

from __future__ import annotations

from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from typing import Callable, Protocol

import numpy as np

from .timing import UtteranceTiming

STT_RATE = 16000


class SetupError(Exception):
    """Something the user has to do first. The message says what."""


@dataclass(frozen=True)
class Transcript:
    text: str
    is_final: bool
    # Where the phrase starts and ends in the audio stream, in seconds. For a partial, the end is
    # how far recognition has got.
    start: float
    end: float


class SpeechToText(Protocol):
    """Streaming recognition of one language."""

    language: str

    def accept(self, samples: np.ndarray) -> list[Transcript]:
        """Take mono float32 audio at STT_RATE. Finals come at the end of each phrase."""

    def finish(self) -> list[Transcript]:
        """Flush whatever has not been finalized."""


@dataclass
class Usage:
    """Tokens for one request. On a ChatGPT plan these count against the plan's limits."""

    model: str = ""
    input_tokens: int = 0
    cached_tokens: int = 0
    output_tokens: int = 0
    reasoning_tokens: int = 0


class Translator(Protocol):
    """Text to text, streamed."""

    name: str

    def translate(self, text: str, source: str, target: str) -> Iterator[str]:
        """Yield the translation in pieces as they arrive."""

    def last_usage(self) -> Usage | None:
        """Token usage of the most recently completed translation."""


class TextToSpeech(Protocol):
    """Speech for one language."""

    name: str
    sample_rate: int

    def stream(self, text: str) -> Iterator[np.ndarray]:
        """Yield mono float32 audio, first piece as early as possible."""


class AudioOut(Protocol):
    def play(self, samples: np.ndarray, rate: int,
             on_first_sample: Callable[[float], None] | None = None) -> None:
        """Queue audio. The callback gets the monotonic time its first sound reaches the device."""


class Backend(Protocol):
    """Speech in, translated speech out, one timing record per utterance.

    This is the outermost seam. LocalPipeline builds it from the three stages above. A
    speech-to-speech service implements it directly and replaces all three as one unit; it leaves
    the stage timings it cannot see empty and still reports speech end and first audio out.
    """

    def run(self, audio: Iterable[np.ndarray], out: AudioOut,
            log: Callable[[UtteranceTiming], None]) -> None:
        """Consume STT_RATE mono audio, arriving in real time, until it ends."""
