"""Downloads speech models once, checks their hashes, and keeps them in the user's cache."""

from __future__ import annotations

import hashlib
import os
import sys
import tarfile
from pathlib import Path

import httpx

from .interfaces import SetupError

CACHE = Path.home() / "Library/Caches/rayban-translator"

_SHERPA = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"
_TYPHOON = ("https://huggingface.co/pythainlp/pythaiasr-typhoon-asr-edge-onnx/resolve/"
            "d88e2cb8c0f21ac3fc017ae02f83668e4c0482d3")
_KOKORO = "https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.1"
_KOKORO_THAI = "https://github.com/awslabs/FastThaiG2P/releases/download/v0.3.0"
NEMOTRON = "sherpa-onnx-nemotron-speech-streaming-en-0.6b-160ms-int8-2026-04-25"

# name: (url, sha256)
FILES = {
    "silero_vad.onnx": (f"{_SHERPA}/silero_vad.onnx", "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6"),
    "typhoon/encoder.onnx": (f"{_TYPHOON}/encoder.onnx", "af56d14459c5583edb01db399a2b316369333e0a5747ee38998b5a53db3c5bf0"),
    "typhoon/decoder_joint.onnx": (f"{_TYPHOON}/decoder_joint.onnx", "a7f2e62746ac01f6c0a20d02502da06dbe91cd2956b82e2ad3fe432b2abe92e2"),
    "typhoon/tokenizer.model": (f"{_TYPHOON}/tokenizer.model", "583a8eff9711bf6aef637d83ee617c5fcf8d56b25cb18f3a9b3f3ed45402f1f9"),
    f"{NEMOTRON}.tar.bz2": (f"{_SHERPA}/{NEMOTRON}.tar.bz2", "0ae73a41cd51599dc7cac9ac083d9d35de53d762ca45923505fde47a3751814b"),
    "kokoro/kokoro-v1.0.onnx": (f"{_KOKORO}/kokoro-v1.0.onnx", "beb0d1848dee9a49da392cc3df26958d46cfa35d321edf434f52949153f0df3a"),
    "kokoro/voices-v1.0.bin": (f"{_KOKORO}/voices-v1.0.bin", "bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d"),
    "kokoro-thai/kokoro_thai.onnx": (f"{_KOKORO_THAI}/kokoro_thai.onnx",
                                     "a41a5ea020919e47df03226aebe72a64833bc666dfd6eeca6744d8c248270038"),
    "kokoro-thai/thai_som.npy": (f"{_KOKORO_THAI}/thai_som.npy",
                                 "bdec2300889bd5db59c81a4f0e1604c78124abf6096d6e84d4db1bbeef122240"),
    "kokoro-thai/config.json": (f"{_KOKORO_THAI}/config.json",
                                "ea8e1a52dd433e27d953255d2bf340fc754ec62a60686d112136c4eee603709f"),
}


def fetch(name: str) -> Path:
    path = CACHE / name
    if path.exists():
        return path
    url, expected = FILES[name]
    path.parent.mkdir(parents=True, exist_ok=True)
    partial = path.with_name(f"{path.name}.{os.getpid()}.part")
    digest, done = hashlib.sha256(), 0
    try:
        with httpx.stream("GET", url, follow_redirects=True, timeout=60) as response:
            response.raise_for_status()
            total = int(response.headers.get("content-length", 0))
            with partial.open("wb") as out:
                for chunk in response.iter_bytes(1 << 20):
                    out.write(chunk)
                    digest.update(chunk)
                    done += len(chunk)
                    if sys.stderr.isatty() and total:
                        print(f"\r  downloading {name}: {100 * done // total}%", end="",
                              file=sys.stderr)
        if sys.stderr.isatty():
            print(file=sys.stderr)
        if digest.hexdigest() != expected:
            raise SetupError(f"{name} does not match its expected checksum; not using it.")
        partial.rename(path)
    except httpx.HTTPError as error:
        raise SetupError(f"Could not download {name}: {error}") from error
    finally:
        partial.unlink(missing_ok=True)
    return path


def nemotron_dir() -> Path:
    target = CACHE / NEMOTRON
    if not (target / "tokens.txt").exists():
        archive = fetch(f"{NEMOTRON}.tar.bz2")
        with tarfile.open(archive) as tar:
            tar.extractall(CACHE, filter="data")
        archive.unlink()
    return target
