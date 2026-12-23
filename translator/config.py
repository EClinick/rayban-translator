"""Reads config.toml and builds the backend it names."""

from __future__ import annotations

import tomllib
from collections.abc import Callable
from pathlib import Path
from typing import Any

from . import stt, tts
from .chatgpt_auth import ChatGPTAuth
from .interfaces import Backend, SetupError, Translator
from .pipeline import LocalPipeline
from .translate import ChatGPTTranslator

PATH = Path(__file__).resolve().parent.parent / "config.toml"

# Speech-to-speech services that would replace STT, translation and TTS as one unit.
PLANNED_BACKENDS = ("gpt-realtime-translate", "soniox", "gemini-live-translate")


def load(path: Path = PATH) -> dict[str, Any]:
    with path.open("rb") as file:
        return tomllib.load(file)


def _translator(config: dict[str, Any]) -> Translator:
    name = config["pipeline"]["translator"]
    if name != "chatgpt":
        raise SetupError(f"Unknown translator '{name}'. Available: chatgpt.")
    settings = config["translators"]["chatgpt"]
    return ChatGPTTranslator(ChatGPTAuth(), settings["model"], settings["effort"])


def engine_for(config: dict[str, Any], stage: str, language: str) -> str:
    try:
        return config[stage][language]
    except KeyError:
        raise SetupError(f"config.toml has no [{stage}] engine for '{language}'.") from None


def create_backend(config: dict[str, Any], source: str, target: str,
                   run: dict[str, Any] | None = None, stand_in: Callable[[str], str] | None = None,
                   on_text: Callable[[str, str], None] | None = None) -> Backend:
    name = config["backend"]
    if name in PLANNED_BACKENDS:
        raise SetupError(f"Backend '{name}' has a config entry but is not implemented yet. "
                         "It would implement Backend in translator/interfaces.py.")
    if name != "local-pipeline":
        raise SetupError(f"Unknown backend '{name}'. Choose from: local-pipeline, "
                         f"{', '.join(PLANNED_BACKENDS)}.")
    pipeline = config["pipeline"]
    return LocalPipeline(
        source, target,
        stt.create(engine_for(config, "stt", source), source, pipeline["end_silence_s"]),
        tts.create(engine_for(config, "tts", target), target),
        None if stand_in else _translator(config),
        run=run, stand_in=stand_in, log_text=pipeline["log_text"], on_text=on_text)
