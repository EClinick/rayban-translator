#!/usr/bin/env python3
"""Record from the glasses mic, play it back through the glasses, and print measurements.

Default run: 5 s recording, then playback. Other modes:
  --duplex    also play the recording while the mic is open (how a live translator would sound)
  --latency   play chirps through the glasses and time their arrival at the Mac's own mic
  --input / --output  part of a device name, e.g. --input "MacBook" to test the Mac's mic
"""

from __future__ import annotations

import argparse
import math
import sys
import time
import wave
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from translator import coreaudio as ca  # noqa: E402

try:
    import numpy as np
    import sounddevice as sd
except ImportError:
    sys.exit("Missing packages. Run: scripts/setup.sh   then: .venv/bin/python scripts/record_test.py")

OUTPUT_DIR = Path(__file__).resolve().parent.parent / "probe_output"
FIRST_AUDIO_TIMEOUT_S = 8.0
SILENCE_DBFS = -60.0
# Opening a second PortAudio stream with a different block size resizes the device buffer and
# silently stops the first stream. Every stream here uses this one size.
BLOCK_FRAMES = 512


class ProbeError(Exception):
    pass


def refresh_portaudio() -> None:
    """PortAudio only sees device and rate changes after a restart."""
    sd._terminate()
    sd._initialize()


def pick_device(devices: list[ca.Device], wanted: str | None, direction: str) -> ca.Device:
    usable = [d for d in devices if (d.inputs if direction == "input" else d.outputs)]
    if wanted:
        matches = [d for d in usable if wanted.lower() in d.name.lower()]
        label = f"'{wanted}'"
    else:
        matches = [d for d in usable if d.is_glasses]
        label = "Ray-Ban/Meta glasses"
    if not matches:
        names = ", ".join(d.name for d in usable) or "none"
        raise ProbeError(f"No {direction} device matches {label}. Available: {names}.\n"
                         "Run scripts/probe_devices.sh to check the connection.")
    return matches[0]


def portaudio_index(device: ca.Device, direction: str) -> int:
    key = f"max_{direction}_channels"
    for index, info in enumerate(sd.query_devices()):
        if info["name"] == device.name and info[key] > 0:
            return index
    raise ProbeError(f"PortAudio cannot see {device.name}.")


def dbfs(value: float) -> float:
    return 20 * math.log10(value) if value > 0 else -math.inf


def rms(samples: np.ndarray) -> float:
    return float(np.sqrt(np.mean(np.square(samples, dtype=np.float64)))) if len(samples) else 0.0


def speech_level(samples: np.ndarray, rate: int) -> float:
    """RMS of the loudest 20% of 50 ms frames, so pauses do not drag the level down."""
    size = max(1, rate // 20)
    frames = [rms(samples[i:i + size]) for i in range(0, len(samples) - size + 1, size)]
    if not frames:
        return rms(samples)
    loudest = sorted(frames)[-max(1, len(frames) // 5):]
    return float(np.sqrt(np.mean(np.square(loudest))))


def high_band_ratio_db(samples: np.ndarray, rate: int) -> float | None:
    """Energy at 4-7 kHz relative to 0.3-3.4 kHz. Very low means the audio was really 8 kHz."""
    if rate < 14500 or not np.any(samples):
        return None
    power = np.abs(np.fft.rfft(samples * np.hanning(len(samples)))) ** 2
    freqs = np.fft.rfftfreq(len(samples), 1 / rate)
    low = power[(freqs >= 300) & (freqs <= 3400)].sum()
    high = power[(freqs >= 4200) & (freqs <= 7000)].sum()
    return 10 * math.log10(high / low) if low > 0 and high > 0 else None


class Recorder:
    """Opens the mic at the device's own rate and keeps everything it delivers."""

    def __init__(self, device: ca.Device):
        self.device = device
        self.rate = int(round(device.rate))
        self.chunks: list[np.ndarray] = []
        self.arrivals: list[float] = []
        self.overflows = 0
        self.opened_at = 0.0
        self._stream = sd.InputStream(
            device=portaudio_index(device, "input"), channels=1, samplerate=self.rate,
            dtype="float32", blocksize=BLOCK_FRAMES, callback=self._on_audio,
        )

    def _on_audio(self, data, _frames, _time_info, status) -> None:
        self.arrivals.append(time.monotonic())
        self.chunks.append(data[:, 0].copy())
        self.overflows += bool(status.input_overflow)

    def __enter__(self) -> "Recorder":
        self.opened_at = time.monotonic()
        self._stream.start()
        while not self.arrivals:
            if time.monotonic() - self.opened_at > FIRST_AUDIO_TIMEOUT_S:
                self._stream.close()
                raise ProbeError(
                    f"The mic opened but delivered no audio in {FIRST_AUDIO_TIMEOUT_S:.0f} s. "
                    "Reconnect the glasses, keep them on with arms open, and retry.")
            time.sleep(0.01)
        return self

    def __exit__(self, *_exc) -> None:
        self._stream.close()

    @property
    def first_audio_s(self) -> float:
        return self.arrivals[0] - self.opened_at

    def since(self, mark: int) -> np.ndarray:
        chunks = self.chunks[mark:]
        if not chunks or not self._stream.active:
            raise ProbeError("The mic stopped delivering audio while the test was running. "
                             "Reconnect the glasses and retry.")
        return np.concatenate(chunks)

    def measured_rate(self) -> float | None:
        span = self.arrivals[-1] - self.arrivals[0]
        return sum(len(c) for c in self.chunks[1:]) / span if span > 0.5 else None


def save_wav(path: Path, samples: np.ndarray, rate: int) -> None:
    path.parent.mkdir(exist_ok=True)
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(pcm.tobytes())


def play(samples: np.ndarray, rate: int, output: ca.Device) -> None:
    sd.play(samples, rate, device=portaudio_index(output, "output"), blocksize=BLOCK_FRAMES,
            blocking=True)


def countdown(text: str) -> None:
    print(text)
    for n in (3, 2, 1):
        print(f"  {n}...", flush=True)
        time.sleep(1)


def run_record(args: argparse.Namespace) -> int:
    devices = ca.devices()
    mic = pick_device(devices, args.input, "input")
    speaker = pick_device(devices, args.output, "output")
    print(f"Mic:     {mic.name} ({mic.transport}, {mic.rate:.0f} Hz)")
    print(f"Speaker: {speaker.name} ({speaker.transport}, {speaker.rate:.0f} Hz)")
    print("macOS may ask to let your terminal use the microphone. Allow it.\n")
    out_before = ca.nominal_rate(speaker.id)
    recorder = Recorder(mic)
    with recorder:
        # Counting down after the mic opens keeps the permission prompt and the switch to
        # call mode out of the recording.
        countdown(f"Get ready to speak for {args.seconds:g} seconds.")
        print("  Speak now.", flush=True)
        start = len(recorder.chunks)
        time.sleep(args.seconds)
        mic_live_rate = ca.nominal_rate(mic.id)
        out_during = ca.nominal_rate(speaker.id)
        samples = recorder.since(start)
        measured = recorder.measured_rate()
        if args.duplex:
            print("  Playing back with the mic still open (call mode).", flush=True)
            mark = len(recorder.chunks)
            play(samples, recorder.rate, speaker)
            recorder.since(mark)
    print("  Done.\n")

    rate = recorder.rate
    path = OUTPUT_DIR / f"{args.label}.wav"
    save_wav(path, samples, rate)
    peak = float(np.max(np.abs(samples))) if len(samples) else 0.0
    level = dbfs(speech_level(samples, rate))
    band = high_band_ratio_db(samples, rate)

    print("Results")
    print(f"  mic rate while open:     {mic_live_rate or 0:.0f} Hz"
          + (f" ({ca.hfp_codec_guess(mic_live_rate)})"
             if mic_live_rate and mic.transport.startswith("Bluetooth") else ""))
    print(f"  measured delivery rate:  {measured:.0f} samples/s (opened at {rate} Hz)"
          if measured else "  measured delivery rate:  recording too short to measure")
    print(f"  mic open to first audio: {recorder.first_audio_s * 1000:.0f} ms")
    print(f"  speaker rate:            {out_before or 0:.0f} Hz before mic, {out_during or 0:.0f} Hz with mic open")
    print(f"  speech level:            {level:.1f} dBFS, peak {dbfs(peak):.1f} dBFS")
    if band is not None:
        print(f"  4-7 kHz vs speech band:  {band:.1f} dB (about -50 or lower suggests real 8 kHz audio)")
    print(f"  dropped input buffers:   {recorder.overflows}")
    print(f"  saved:                   {path}")

    if peak == 0:
        print("\nFAIL: every sample is zero. Allow the terminal under System Settings > Privacy & "
              "Security > Microphone, restart it, and retry.")
        return 1

    refresh_portaudio()
    print(f"\nPlaying back through {speaker.name}. You should hear it in the glasses.", flush=True)
    play(samples, rate, speaker)
    print(f"  speaker rate after mic closed: {ca.nominal_rate(speaker.id) or 0:.0f} Hz")
    if level < SILENCE_DBFS:
        print("\nWARN: audio arrived but is close to silence. Speak louder or check the input volume.")
        return 1
    print("\nPASS: audio was captured and played. Confirm by ear that it was your voice in the glasses.")
    return 0


def chirp(rate: int) -> np.ndarray:
    t = np.arange(int(rate * 0.12)) / rate
    phase = 2 * np.pi * (600 * t + (2800 - 600) / (2 * 0.12) * t**2)
    return (0.6 * np.sin(phase) * np.hanning(len(t))).astype(np.float32)


def find_chirp(recording: np.ndarray, reference: np.ndarray) -> tuple[int, float]:
    """Matched filter. Returns (sample offset, peak-to-background ratio)."""
    size = len(recording) + len(reference) - 1
    spectrum = np.fft.rfft(recording, size) * np.conj(np.fft.rfft(reference, size))
    score = np.abs(np.fft.irfft(spectrum, size)[: len(recording)])
    index = int(np.argmax(score))
    background = float(np.sqrt(np.mean(score**2)))
    return index, float(score[index]) / background if background else 0.0


def run_latency(args: argparse.Namespace) -> int:
    devices = ca.devices()
    speaker = pick_device(devices, args.output, "output")
    if args.input:
        mic = pick_device(devices, args.input, "input")
    else:
        mic = next((d for d in devices if d.inputs and d.transport == "built-in"), None)
        if mic is None:
            raise ProbeError("No built-in mic found. Name another one with --input.")
    print(f"Chirps: {speaker.name} -> air -> {mic.name}")
    countdown("Put the glasses, arms open and volume up, right next to the Mac's mic. Stay quiet.")
    out_index = portaudio_index(speaker, "output")
    out_rate = int(round(speaker.rate))
    tone = chirp(out_rate)
    delays = []
    # Both streams are opened before either starts; otherwise the first start can stop the mic.
    recorder = Recorder(mic)
    with sd.OutputStream(device=out_index, channels=1, samplerate=out_rate,
                         dtype="float32", blocksize=BLOCK_FRAMES) as out, recorder:
        reference = chirp(recorder.rate)
        # A Bluetooth link needs a moment to start, so the stream stays open throughout.
        out.write(np.zeros((out_rate, 1), dtype=np.float32))
        for n in range(5):
            time.sleep(0.3)
            mark = len(recorder.chunks)
            sent = time.monotonic()
            out.write(tone.reshape(-1, 1))
            time.sleep(1.2)
            window = recorder.since(mark)
            first = recorder.arrivals[mark] - len(recorder.chunks[mark]) / recorder.rate
            index, quality = find_chirp(window, reference)
            delay_ms = (first + index / recorder.rate - sent) * 1000
            heard = quality > 8
            print(f"  chirp {n + 1}: " + (f"{delay_ms:.0f} ms" if heard else "not heard"))
            if heard:
                delays.append(delay_ms)
    if len(delays) < 3:
        print("\nFAIL: too few chirps were heard. Raise the volume or move the glasses closer.")
        return 1
    print(f"\nPlayback latency, median: {np.median(delays):.0f} ms "
          "(includes Mac buffering; subtract the same test\n"
          "run with --output \"MacBook\" to isolate Bluetooth)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--input", help="part of the input device name (default: the glasses)")
    parser.add_argument("--output", help="part of the output device name (default: the glasses)")
    parser.add_argument("--seconds", type=float, default=5.0)
    parser.add_argument("--label", default="wearer", help="file name for the saved recording")
    parser.add_argument("--duplex", action="store_true")
    parser.add_argument("--latency", action="store_true")
    args = parser.parse_args()
    if not 1 <= args.seconds <= 60:
        parser.error("--seconds must be between 1 and 60")
    if Path(args.label).name != args.label:
        parser.error("--label must be a plain name")
    try:
        return run_latency(args) if args.latency else run_record(args)
    except ProbeError as error:
        print(f"\nFAIL: {error}")
        return 1
    except sd.PortAudioError as error:
        print(f"\nFAIL: audio error: {error}\nReconnect the glasses and retry.")
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
