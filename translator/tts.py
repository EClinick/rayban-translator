"""On-device speech synthesis engines."""

from __future__ import annotations

import atexit
import struct
import subprocess
from collections.abc import Iterator
from pathlib import Path

import numpy as np

from . import models
from .interfaces import SetupError, TextToSpeech

_APPLE_HELPER = Path(__file__).resolve().parent.parent / "build/apple_tts"


class AppleSpeech:
    """macOS system voices through AVSpeechSynthesizer."""

    name = "apple"

    def __init__(self, language: str):
        if not _APPLE_HELPER.exists():
            raise SetupError("The macOS voice helper is not built. Run scripts/setup.sh.")
        self._process = subprocess.Popen(
            [str(_APPLE_HELPER), language], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE)
        atexit.register(self._process.kill)
        self.voice = self._process.stderr.readline().decode().strip()
        if not self.voice.startswith("voice: "):
            raise SetupError(self.voice or "The macOS voice helper did not start.")
        self.sample_rate = self._read_count()

    def _read(self, size: int) -> bytes:
        data = self._process.stdout.read(size)
        if len(data) != size:
            raise RuntimeError("The macOS voice helper stopped unexpectedly.")
        return data

    def _read_count(self) -> int:
        return struct.unpack("<i", self._read(4))[0]

    def stream(self, text: str) -> Iterator[np.ndarray]:
        self._process.stdin.write(" ".join(text.split()).encode() + b"\n")
        self._process.stdin.flush()
        while count := self._read_count():
            yield np.frombuffer(self._read(4 * count), dtype="<f4")


class KokoroThai:
    """AWS Labs' Thai fine-tune of Kokoro. Synthesizes a whole clause at a time."""

    name = "kokoro-thai"
    sample_rate = 24000

    def __init__(self, language: str = "th"):
        import warnings

        with warnings.catch_warnings():
            warnings.simplefilter("ignore", SyntaxWarning)
            from fastthaig2p import TTS

        self._tts = TTS(
            models.fetch("kokoro-thai/kokoro_thai.onnx"),
            models.fetch("kokoro-thai/thai_som.npy"),
            config_path=models.fetch("kokoro-thai/config.json"),
        )
        self._tts.generate("ครับ")

    def stream(self, text: str) -> Iterator[np.ndarray]:
        audio = self._tts.generate(text)
        if len(audio):
            yield audio


class Kokoro:
    """Kokoro-82M for English and Spanish. Synthesizes a whole clause at a time."""

    name = "kokoro"
    sample_rate = 24000
    VOICES = {"en": ("af_heart", "en-us"), "es": ("ef_dora", "es")}

    def __init__(self, language: str = "en"):
        from kokoro_onnx import Kokoro as Engine

        if language not in self.VOICES:
            raise SetupError(f"Kokoro is not set up for '{language}'.")
        self._voice, self._language = self.VOICES[language]
        self._engine = Engine(str(models.fetch("kokoro/kokoro-v1.0.onnx")),
                              str(models.fetch("kokoro/voices-v1.0.bin")))
        next(self.stream("ok"), None)

    def stream(self, text: str) -> Iterator[np.ndarray]:
        audio, _ = self._engine.create(text, voice=self._voice, lang=self._language)
        if len(audio):
            yield audio.astype(np.float32)


ENGINES = {"apple": AppleSpeech, "kokoro": Kokoro, "kokoro-thai": KokoroThai}


def create(engine: str, language: str) -> TextToSpeech:
    if engine not in ENGINES:
        raise SetupError(f"Unknown TTS engine '{engine}'. Choose from: {', '.join(ENGINES)}.")
    return ENGINES[engine](language)
