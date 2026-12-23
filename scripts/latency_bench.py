#!/usr/bin/env python3
"""Time each stage with synthetic clips that scripts/setup.sh generates.

  stt        speech end to final text, replaying clips at real-time speed
  translate  first token and full text; skipped when not signed in with ChatGPT
  tts        text to first sound, and time to synthesize the whole clip
  pipeline   all stages joined, one JSON line per utterance in logs/. When not signed in, a
             prepared translation stands in and no end-to-end figure is given.
  all        everything above (default)
"""

import argparse
import difflib
import json
import statistics
import sys
import time
import wave
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

import numpy as np  # noqa: E402

from latency_report import p90  # noqa: E402
from translator import audio, config, stt, tts  # noqa: E402
from translator.chatgpt_auth import ChatGPTAuth  # noqa: E402
from translator.interfaces import STT_RATE, SetupError  # noqa: E402
from translator.timing import LatencyLog  # noqa: E402
from translator.translate import ChatGPTTranslator, TranslationError  # noqa: E402

ASSETS = ROOT / "scripts/assets"
CLIPS = json.loads((ASSETS / "clips.json").read_text(encoding="utf-8"))
SKIP = ("  SKIPPED: not signed in with ChatGPT. Run .venv/bin/python scripts/chatgpt_login.py, "
        "then run this again.")


def read_clip(clip: dict) -> np.ndarray:
    path = ASSETS / clip["file"]
    if not path.exists():
        raise SetupError(f"Test clip {clip['file']} is missing. Run scripts/make_test_wavs.sh.")
    with wave.open(str(path)) as wav:
        if (wav.getframerate(), wav.getnchannels(), wav.getsampwidth()) != (STT_RATE, 1, 2):
            raise SetupError(f"{clip['file']} must be 16 kHz mono 16-bit.")
        return np.frombuffer(wav.readframes(wav.getnframes()), "<i2").astype(np.float32) / 32768


def silence(seconds: float) -> np.ndarray:
    return np.zeros(int(seconds * STT_RATE), dtype=np.float32)


def row(label: str, values: list) -> None:
    if values:
        print(f"    {label:<34} n={len(values):<3} median {statistics.median(values):>6.0f} ms   "
              f"p90 {p90(values):>6.0f} ms")


def clips_for(language: str) -> list:
    return [c for c in CLIPS if c["language"] == language]


def engines(args, settings: dict, stage: str, language: str) -> list:
    if not args.all_engines:
        return [config.engine_for(settings, stage, language)]
    if stage == "stt":
        return {"th": ["typhoon"], "en": ["nemotron"]}[language]
    return {"th": ["apple", "kokoro-thai"], "en": ["apple", "kokoro"]}[language]


def bench_stt(args, settings: dict) -> None:
    print("\nSTT (synthetic clips, real-time replay)")
    for language in args.languages:
        for name in engines(args, settings, "stt", language):
            engine = stt.create(name, language, settings["pipeline"]["end_silence_s"])
            first, final, exact, total = [], [], 0, 0
            print(f"  {name} ({language})")
            for round_number in range(args.runs):
                for clip in clips_for(language):
                    samples = read_clip(clip)
                    loud = np.flatnonzero(np.abs(samples) > 0.01) / STT_RATE
                    stream = np.concatenate([silence(0.3), samples, silence(1)])
                    started, heard, spoken = time.monotonic(), None, []
                    for chunk in audio.realtime(stream):
                        for result in engine.accept(chunk):
                            now = time.monotonic() - started
                            heard = heard or now
                            if result.is_final:
                                spoken.append(result.text)
                                finished = now
                    engine.finish()
                    if not spoken:
                        print(f"    {clip['file']}: nothing recognized")
                        continue
                    first.append((heard - 0.3 - loud[0]) * 1000)
                    final.append((finished - 0.3 - loud[-1]) * 1000)
                    text = "".join(spoken) if language == "th" else " ".join(spoken)
                    total += 1
                    exact += plain(text) == plain(clip["text"])
                    if round_number == 0:
                        print(f"    {clip['file']}: {text}")
            row("speech start -> first partial", first)
            row("speech end -> final text", final)
            print(f"    exact matches: {exact}/{total} (spacing and punctuation ignored)")


def plain(text: str) -> str:
    text = text.lower().replace("เย็นๆ", "เย็นเย็น")
    return "".join(c for c in text if c.isalnum() or "\u0e00" <= c <= "\u0e7f")


def bench_translate(args, settings: dict) -> None:
    print("\nTranslation (Responses API on your ChatGPT plan)")
    auth = ChatGPTAuth()
    if not auth.signed_in:
        print(SKIP)
        return
    chosen = settings["translators"]["chatgpt"]
    translator = ChatGPTTranslator(auth, chosen["model"], chosen["effort"])
    names = [translator.model]
    if args.models:
        names = ([m["slug"] for m in translator.catalog()] if args.models == "all"
                 else args.models.split(","))
    failures = [name for name in names
                if not bench_model(args, ChatGPTTranslator(auth, name, chosen["effort"]))]
    if failures:
        raise SetupError(f"No complete result for: {', '.join(failures)}.")


def bench_model(args, translator: ChatGPTTranslator) -> bool:
    print(f"  {translator.model}, reasoning effort {translator.effort or 'model default'}")
    for language in args.languages:
        target = "en" if language == "th" else "th"
        first, full, tokens = [], [], []
        for round_number in range(args.runs):
            for clip in clips_for(language):
                started, heard, pieces = time.monotonic(), None, []
                try:
                    for piece in translator.translate(clip["text"], language, target):
                        heard = heard or time.monotonic()
                        pieces.append(piece)
                except TranslationError as error:
                    print(f"    FAILED: {error}")
                    return False
                first.append((heard - started) * 1000)
                full.append((time.monotonic() - started) * 1000)
                usage = translator.last_usage()
                tokens.append(usage.input_tokens + usage.output_tokens)
                if round_number == 0:
                    print(f"    {clip['file']}: {''.join(pieces)}")
        row(f"{language}->{target} first token", first)
        row(f"{language}->{target} full translation", full)
        print(f"    tokens: {sum(tokens)} total, {statistics.mean(tokens):.0f} per phrase")
    return True


def bench_tts(args, settings: dict) -> None:
    print("\nTTS (first sound = time to first audio plus any silence at its start)")
    for language in args.languages:
        texts = [c["translation"] for c in CLIPS if c["language"] != language]
        for name in engines(args, settings, "tts", language):
            engine = tts.create(name, language)
            first, whole = [], []
            for _ in range(args.runs):
                for text in texts:
                    started, sound, length = time.monotonic(), None, 0
                    for samples in engine.stream(text):
                        audible = np.flatnonzero(np.abs(samples) > audio.AUDIBLE)
                        if sound is None and len(audible):
                            sound = (time.monotonic() - started
                                     + (length + audible[0]) / engine.sample_rate)
                        length += len(samples)
                    first.append(sound * 1000)
                    whole.append((time.monotonic() - started) * 1000)
            print(f"  {name} ({language}) {getattr(engine, 'voice', '')}")
            row("text -> first sound", first)
            row("text -> whole clip synthesized", whole)


def bench_pipeline(args, settings: dict) -> None:
    print("\nPipeline (synthetic clips, real-time replay)")
    signed_in = ChatGPTAuth().signed_in
    if not signed_in:
        print(SKIP.replace("SKIPPED", "Translation SKIPPED") +
              "\n  Timing the local stages with prepared translations instead.")
    output = args.output or settings["audio"]["output"]
    device = audio.find_device(output, "output")
    player = audio.Player(device)
    log = LatencyLog()
    for language in args.languages:
        target = "en" if language == "th" else "th"
        clips = clips_for(language)

        def prepared(text: str, clips=clips) -> str:
            return max(clips, key=lambda c: difflib.SequenceMatcher(None, c["text"], text)
                       .ratio())["translation"]

        backend = config.create_backend(
            settings, language, target,
            run={"kind": "synthetic-wav", "output": output},
            stand_in=None if signed_in else prepared)
        # The gaps are long enough for each translation to finish playing before the next phrase.
        stream = np.concatenate([part for _ in range(args.runs) for clip in clips
                                 for part in (read_clip(clip), silence(5.5))])
        print(f"  {language} -> {target}: {len(stream) / STT_RATE:.0f} s of audio", flush=True)
        backend.run(audio.realtime(stream), player, log)
        player.drain()
    player.close()
    print(f"  Log: {log.path}\n  Summary: .venv/bin/python scripts/latency_report.py")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("stage", nargs="?", default="all",
                        choices=["stt", "translate", "tts", "pipeline", "all"])
    parser.add_argument("--runs", type=int, default=2, help="times to repeat the five clips")
    parser.add_argument("--languages", nargs="+", default=["th", "en"], choices=["th", "en"])
    parser.add_argument("--all-engines", action="store_true",
                        help="bench every engine, not just the ones in config.toml")
    parser.add_argument("--models", help='comma-separated model names, or "all"')
    parser.add_argument("--output", help='output device for the pipeline, e.g. "MacBook"')
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be at least 1")
    stages = {"stt": bench_stt, "translate": bench_translate, "tts": bench_tts,
              "pipeline": bench_pipeline}
    failed = False
    try:
        settings = config.load()
        for name, bench in stages.items():
            if args.stage in (name, "all"):
                try:
                    bench(args, settings)
                except SetupError as error:
                    print(f"  FAILED: {error}")
                    failed = True
    except KeyboardInterrupt:
        return 130
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
