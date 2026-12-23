"""On-device speech recognition engines."""

from __future__ import annotations

import numpy as np

from . import models
from .interfaces import STT_RATE, SetupError, SpeechToText, Transcript

_VAD_WINDOW = 512


class _PhraseRecognizer:
    """Cuts the stream into phrases with Silero VAD. Subclasses recognize them."""

    # Audio kept from before the detector fires, so first consonants survive.
    PRE_ROLL_S = 0.3

    def __init__(self, language: str, end_silence_s: float, max_phrase_s: float = 8.0):
        import sherpa_onnx

        self.language = language
        self._end_silence = end_silence_s
        self._start = 0.0
        config = sherpa_onnx.VadModelConfig()
        config.silero_vad.model = str(models.fetch("silero_vad.onnx"))
        config.silero_vad.threshold = 0.5
        config.silero_vad.min_silence_duration = end_silence_s
        config.silero_vad.min_speech_duration = 0.1
        config.silero_vad.max_speech_duration = max_phrase_s
        config.sample_rate = STT_RATE
        self._vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=60)
        self._pending = np.zeros(0, dtype=np.float32)
        self._before = np.zeros(0, dtype=np.float32)
        self._speaking = False
        self._consumed = 0
        self._last_text = ""

    def accept(self, samples: np.ndarray) -> list[Transcript]:
        self._pending = np.concatenate([self._pending, samples])
        out: list[Transcript] = []
        while len(self._pending) >= _VAD_WINDOW:
            window, self._pending = self._pending[:_VAD_WINDOW], self._pending[_VAD_WINDOW:]
            self._consumed += _VAD_WINDOW
            self._vad.accept_waveform(window)
            # A finished segment also marks phrases cut for length, where speech never stops.
            finished = not self._vad.empty()
            while not self._vad.empty():
                self._vad.pop()
            speaking = self._vad.is_speech_detected()
            if speaking and not self._speaking:
                self._begin(np.concatenate([self._before, window]))
                self._speaking = True
                self._start = self._position - _VAD_WINDOW / STT_RATE
            elif self._speaking:
                self._feed(window)
                if finished or not speaking:
                    # The detector reports the end only after the silence it waits for.
                    end = self._position - (0 if speaking else self._end_silence)
                    self._emit(self._end(), True, end, out)
                    self._speaking = speaking
                    if speaking:
                        self._begin(np.zeros(0, dtype=np.float32))
                        self._start = self._position
                else:
                    self._emit(self._partial(), False, self._position, out)
            keep = int(self.PRE_ROLL_S * STT_RATE)
            self._before = np.concatenate([self._before, window])[-keep:]
        return out

    def finish(self) -> list[Transcript]:
        out: list[Transcript] = []
        if self._speaking:
            self._feed(self._pending)
            self._emit(self._end(), True, self._position, out)
        self._pending = np.zeros(0, dtype=np.float32)
        self._speaking = False
        return out

    @property
    def _position(self) -> float:
        return self._consumed / STT_RATE

    def _emit(self, text: str | None, final: bool, end: float, out: list[Transcript]) -> None:
        text = (text or "").strip()
        if text and (final or text != self._last_text):
            out.append(Transcript(text, final, self._start, end))
        self._last_text = "" if final else text or self._last_text

    def _begin(self, samples: np.ndarray) -> None:
        raise NotImplementedError

    def _feed(self, samples: np.ndarray) -> None:
        raise NotImplementedError

    def _partial(self) -> str | None:
        raise NotImplementedError

    def _end(self) -> str:
        raise NotImplementedError


class NemotronEnglish(_PhraseRecognizer):
    """NVIDIA Nemotron streaming English, 160 ms chunks, through sherpa-onnx."""

    # The decoder needs this much audio past the last word before it commits to it.
    TAIL_S = 0.25

    def __init__(self, language: str = "en", end_silence_s: float = 0.25, threads: int = 4):
        import sherpa_onnx

        super().__init__(language, end_silence_s)
        folder = models.nemotron_dir()
        self._recognizer = sherpa_onnx.OnlineRecognizer.from_transducer(
            tokens=str(folder / "tokens.txt"),
            encoder=str(folder / "encoder.int8.onnx"),
            decoder=str(folder / "decoder.int8.onnx"),
            joiner=str(folder / "joiner.int8.onnx"),
            num_threads=threads,
        )
        self._stream = None

    def _begin(self, samples: np.ndarray) -> None:
        self._stream = self._recognizer.create_stream()
        self._feed(samples)

    def _feed(self, samples: np.ndarray) -> None:
        self._stream.accept_waveform(STT_RATE, samples)
        while self._recognizer.is_ready(self._stream):
            self._recognizer.decode_stream(self._stream)

    def _partial(self) -> str:
        return self._recognizer.get_result(self._stream)

    def _end(self) -> str:
        self._feed(np.zeros(int(self.TAIL_S * STT_RATE), dtype=np.float32))
        return self._partial()


class _LogMel:
    """NeMo's log-mel front end: 25 ms window, 10 ms hop, 80 Slaney bands, per-band scaling."""

    N_FFT, HOP, WINDOW, BANDS = 512, 160, 400, 80

    def __init__(self) -> None:
        self._window = np.zeros(self.N_FFT)
        pad = (self.N_FFT - self.WINDOW) // 2
        self._window[pad:pad + self.WINDOW] = np.hanning(self.WINDOW)
        freqs = np.linspace(0, STT_RATE / 2, self.N_FFT // 2 + 1)
        step = np.log(6.4) / 27
        top = 15 + np.log(STT_RATE / 2 / 1000) / step
        mels = np.linspace(0, top, self.BANDS + 2)
        edges = np.where(mels < 15, mels * 200 / 3, 1000 * np.exp((mels - 15) * step))
        low, mid, high = edges[:-2, None], edges[1:-1, None], edges[2:, None]
        rising, falling = (freqs - low) / (mid - low), (high - freqs) / (high - mid)
        self._bank = (np.maximum(0, np.minimum(rising, falling)) * 2 / (high - low)).T

    def __call__(self, samples: np.ndarray) -> np.ndarray:
        frames = len(samples) // self.HOP
        emphasized = np.concatenate([samples[:1], samples[1:] - 0.97 * samples[:-1]])
        padded = np.pad(emphasized, self.N_FFT // 2)
        windows = np.lib.stride_tricks.sliding_window_view(padded, self.N_FFT)[::self.HOP][:frames]
        power = np.abs(np.fft.rfft(windows * self._window)) ** 2
        mel = np.log(power @ self._bank + 2**-24).T
        scale = mel.std(axis=1, ddof=1, keepdims=True) + 1e-5
        return ((mel - mel.mean(axis=1, keepdims=True)) / scale).astype(np.float32)


class TyphoonThai(_PhraseRecognizer):
    """Typhoon ASR Edge (33M parameters), re-run on the whole phrase as it grows.

    The streaming variant of this model waits for 0.48-0.96 s of look-ahead. The offline one is
    small enough to decode a phrase in tens of milliseconds, so re-running it is both faster
    and more accurate.
    """

    PARTIAL_EVERY_S = 0.3
    BLANK = 2048
    MAX_TOKENS_PER_FRAME = 10

    def __init__(self, language: str = "th", end_silence_s: float = 0.25, threads: int = 4):
        import onnxruntime
        import sentencepiece

        super().__init__(language, end_silence_s)
        options = onnxruntime.SessionOptions()
        options.intra_op_num_threads = threads
        single = onnxruntime.SessionOptions()
        single.intra_op_num_threads = 1
        cpu = ["CPUExecutionProvider"]
        self._encoder = onnxruntime.InferenceSession(
            str(models.fetch("typhoon/encoder.onnx")), options, providers=cpu)
        self._decoder = onnxruntime.InferenceSession(
            str(models.fetch("typhoon/decoder_joint.onnx")), single, providers=cpu)
        self._tokens = sentencepiece.SentencePieceProcessor(
            model_file=str(models.fetch("typhoon/tokenizer.model")))
        self._mel = _LogMel()
        self._phrase = np.zeros(0, dtype=np.float32)
        self._decoded = 0
        self.transcribe(np.random.default_rng(0).normal(0, 1e-3, STT_RATE).astype(np.float32))

    def _begin(self, samples: np.ndarray) -> None:
        self._phrase, self._decoded = samples, 0

    def _feed(self, samples: np.ndarray) -> None:
        self._phrase = np.concatenate([self._phrase, samples])

    def _partial(self) -> str | None:
        if len(self._phrase) - self._decoded < self.PARTIAL_EVERY_S * STT_RATE:
            return None
        self._decoded = len(self._phrase)
        return self.transcribe(self._phrase)

    def _end(self) -> str:
        return self.transcribe(self._phrase)

    def transcribe(self, samples: np.ndarray) -> str:
        """Greedy TDT decoding of one phrase."""
        if len(samples) < STT_RATE // 10:
            return ""
        mel = self._mel(samples)[None]
        names = [i.name for i in self._encoder.get_inputs()]
        encoded, lengths = self._encoder.run(
            None, {names[0]: mel, names[1]: np.array([mel.shape[2]], dtype=np.int64)})[:2]
        state = [np.zeros((1, 1, 640), dtype=np.float32) for _ in range(2)]
        previous, frame, emitted, tokens = self.BLANK, 0, 0, []
        while frame < int(lengths[0]):
            scores, _, *next_state = self._decoder.run(None, {
                "encoder_outputs": encoded[:, :, frame:frame + 1],
                "targets": np.array([[previous]], dtype=np.int32),
                "target_length": np.array([1], dtype=np.int32),
                "input_states_1": state[0],
                "input_states_2": state[1],
            })
            scores = scores.reshape(-1)
            token = int(scores[:self.BLANK + 1].argmax())
            advance = int(scores[self.BLANK + 1:].argmax())
            if token != self.BLANK:
                tokens.append(token)
                previous, state = token, next_state
                emitted += 1
            if token == self.BLANK or emitted >= self.MAX_TOKENS_PER_FRAME:
                advance = max(advance, 1)
            if advance:
                emitted = 0
            frame += advance
        return self._tokens.decode(tokens)


ENGINES = {"typhoon": TyphoonThai, "nemotron": NemotronEnglish}


def create(engine: str, language: str, end_silence_s: float) -> SpeechToText:
    if engine not in ENGINES:
        raise SetupError(f"Unknown STT engine '{engine}'. Choose from: {', '.join(ENGINES)}.")
    return ENGINES[engine](language=language, end_silence_s=end_silence_s)
