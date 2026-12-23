"""Playback to, and capture from, a chosen CoreAudio device."""

from __future__ import annotations

import collections
import queue
import threading
import time
from collections.abc import Callable, Iterator

import numpy as np
import sounddevice as sd
import soxr

from . import coreaudio
from .interfaces import STT_RATE, SetupError

# Streams on one device must agree on this: PortAudio resizes the device buffer for a new stream
# and silently stops the ones already open.
BLOCK_FRAMES = 512
AUDIBLE = 0.005
FIRST_AUDIO_TIMEOUT_S = 8.0
STALL_TIMEOUT_S = 5.0
SETTLE_S = 0.5
REOPEN_ATTEMPTS = 3


def find_device(name: str, direction: str) -> int:
    """Index of the first device whose name contains `name`; "glasses" matches the glasses."""
    usable = [(i, d["name"]) for i, d in enumerate(sd.query_devices())
              if d[f"max_{direction}_channels"] > 0]
    for index, device in usable:
        if coreaudio.GLASSES_RE.search(device) if name == "glasses" else name.lower() in device.lower():
            return index
    available = ", ".join(n for _, n in usable) or "none"
    raise SetupError(f"No {direction} device matches '{name}'. Available: {available}.")


class Player:
    """Keeps one output stream open, because starting a Bluetooth stream is slow."""

    def __init__(self, device: int, start: bool = True):
        self.rate = int(sd.query_devices(device)["default_samplerate"])
        self._queue: collections.deque = collections.deque()
        self._lock = threading.Lock()
        self._idle = threading.Event()
        self._idle.set()
        self._stream = sd.OutputStream(
            device=device, channels=1, samplerate=self.rate, dtype="float32",
            blocksize=BLOCK_FRAMES, callback=self._fill)
        if start:
            self.start()

    def start(self) -> None:
        self._stream.start()

    def play(self, samples: np.ndarray, rate: int,
             on_first_sample: Callable[[float], None] | None = None) -> None:
        audible = np.flatnonzero(np.abs(samples) > AUDIBLE)
        first = int(audible[0] * self.rate / rate) if len(audible) else 0
        converted = soxr.resample(samples, rate, self.rate) if rate != self.rate else samples
        with self._lock:
            self._queue.append([converted, 0, first, on_first_sample])
            self._idle.clear()

    def _fill(self, out: np.ndarray, frames: int, times, _status) -> None:
        out[:] = 0
        reaches_device = time.monotonic() + (times.outputBufferDacTime - times.currentTime)
        done = 0
        with self._lock:
            while done < frames and self._queue:
                item = self._queue[0]
                samples, position, first, notify = item
                count = min(frames - done, len(samples) - position)
                out[done:done + count, 0] = samples[position:position + count]
                if notify and position + count > first:
                    notify(reaches_device + (done + first - position) / self.rate)
                    item[3] = None
                item[1] += count
                done += count
                if item[1] >= len(samples):
                    self._queue.popleft()
            if not self._queue:
                self._idle.set()

    def drain(self, timeout_s: float = 60) -> None:
        self._idle.wait(timeout_s)
        time.sleep(2 * BLOCK_FRAMES / self.rate)

    def close(self) -> None:
        self._stream.close()


class Microphone:
    """Mono audio at STT_RATE. Opens the mic at its own rate: Bluetooth mics can deliver
    nothing at any other."""

    def __init__(self, device: int):
        rate = int(sd.query_devices(device)["default_samplerate"])
        self._chunks: queue.Queue[np.ndarray] = queue.Queue()
        self._resampler = soxr.ResampleStream(rate, STT_RATE, 1, dtype="float32", quality="MQ")
        self._stream = sd.InputStream(
            device=device, channels=1, samplerate=rate, dtype="float32", blocksize=BLOCK_FRAMES,
            callback=lambda data, *_: self._chunks.put(data[:, 0].copy()))

    def start(self) -> None:
        """Returns once audio arrives, which on Bluetooth is after the switch to call mode."""
        self._stream.start()
        self._next(FIRST_AUDIO_TIMEOUT_S)

    def _next(self, timeout_s: float) -> np.ndarray:
        try:
            return self._chunks.get(timeout=timeout_s)
        except queue.Empty:
            raise SetupError("The microphone is not delivering audio. Reconnect it and allow "
                             "your terminal under Privacy & Security > Microphone.") from None

    def stream(self, stop: threading.Event) -> Iterator[np.ndarray]:
        while not stop.is_set():
            yield self._resampler.resample_chunk(self._next(STALL_TIMEOUT_S))

    def close(self) -> None:
        self._stream.close()


def open_pair(input_name: str, output_name: str) -> tuple[Microphone, Player]:
    """Both streams are opened before either starts; otherwise PortAudio can silently stop the
    mic. Opening a Bluetooth mic can also change either device's rate, which breaks streams that
    are already open, so both are reopened at the new rates when that happens."""
    for _ in range(REOPEN_ATTEMPTS):
        mic_index = find_device(input_name, "input")
        player_index = find_device(output_name, "output")
        opened_at = [sd.query_devices(i)["default_samplerate"] for i in (mic_index, player_index)]
        mic = Microphone(mic_index)
        player = Player(player_index, start=False)
        try:
            mic.start()
            time.sleep(SETTLE_S)
            if [_live_rate(input_name, "input"), _live_rate(output_name, "output")] == opened_at:
                player.start()
                return mic, player
        except BaseException:
            mic.close()
            player.close()
            raise
        mic.close()
        player.close()
        # PortAudio only notices new rates after a restart.
        sd._terminate()
        sd._initialize()
    raise SetupError("The audio devices keep changing sample rate. Reconnect the glasses, or use "
                     "another microphone with --input.")


def _live_rate(name: str, direction: str) -> float | None:
    wanted = sd.query_devices(find_device(name, direction))["name"]
    return next((d.rate for d in coreaudio.devices() if d.name.strip() == wanted.strip()
                 and (d.inputs if direction == "input" else d.outputs)), None)


def realtime(samples: np.ndarray, chunk_s: float = 0.02) -> Iterator[np.ndarray]:
    """Replay a recording at the speed a microphone would deliver it."""
    size = int(chunk_s * STT_RATE)
    start = time.monotonic()
    for n, offset in enumerate(range(0, len(samples), size), 1):
        delay = start + n * chunk_s - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        yield samples[offset:offset + size]
