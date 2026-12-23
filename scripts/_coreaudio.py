"""Read-only CoreAudio HAL queries through ctypes (standard library only).

PortAudio caches device properties when it initialises, so it cannot show the
glasses' output dropping from A2DP to HFP while a stream is open. These
functions ask CoreAudio each time.
"""

from __future__ import annotations

import ctypes
import re
import struct
import sys
from dataclasses import dataclass

if sys.platform != "darwin":
    raise SystemExit("These probe scripts only run on macOS.")

# Names seen in the wild: "RB Meta 01AB", "Ray-Ban Meta", "Oakley Meta HSTN".
GLASSES_RE = re.compile(r"ray-?\s?ban|\brb\s*meta\b|\bmeta\b|oakley", re.IGNORECASE)

_ca = ctypes.CDLL("/System/Library/Frameworks/CoreAudio.framework/CoreAudio")
_cf = ctypes.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")


def _fourcc(code: str) -> int:
    return struct.unpack(">I", code.encode("ascii"))[0]


class _Address(ctypes.Structure):
    _fields_ = [
        ("selector", ctypes.c_uint32),
        ("scope", ctypes.c_uint32),
        ("element", ctypes.c_uint32),
    ]


class _ValueRange(ctypes.Structure):
    _fields_ = [("minimum", ctypes.c_double), ("maximum", ctypes.c_double)]


_ca.AudioObjectGetPropertyDataSize.argtypes = [
    ctypes.c_uint32, ctypes.POINTER(_Address), ctypes.c_uint32, ctypes.c_void_p,
    ctypes.POINTER(ctypes.c_uint32),
]
_ca.AudioObjectGetPropertyData.argtypes = [
    ctypes.c_uint32, ctypes.POINTER(_Address), ctypes.c_uint32, ctypes.c_void_p,
    ctypes.POINTER(ctypes.c_uint32), ctypes.c_void_p,
]
_cf.CFStringGetCString.argtypes = [
    ctypes.c_void_p, ctypes.c_char_p, ctypes.c_long, ctypes.c_uint32,
]
_cf.CFStringGetCString.restype = ctypes.c_bool
_cf.CFRelease.argtypes = [ctypes.c_void_p]

_SYSTEM_OBJECT = 1
_UTF8 = 0x08000100
_GLOBAL, _INPUT, _OUTPUT = "glob", "inpt", "outp"

_TRANSPORTS = {
    "bltn": "built-in", "blue": "Bluetooth", "blea": "Bluetooth LE", "usb ": "USB",
    "virt": "virtual", "grup": "aggregate", "hdmi": "HDMI", "dprt": "DisplayPort",
    "airp": "AirPlay", "thun": "Thunderbolt", "pci ": "PCI",
}


def _get(obj: int, selector: str, scope: str = _GLOBAL) -> bytes | None:
    address = _Address(_fourcc(selector), _fourcc(scope), 0)
    size = ctypes.c_uint32(0)
    if _ca.AudioObjectGetPropertyDataSize(obj, ctypes.byref(address), 0, None, ctypes.byref(size)):
        return None
    if size.value == 0:
        return b""
    buffer = ctypes.create_string_buffer(size.value)
    if _ca.AudioObjectGetPropertyData(
        obj, ctypes.byref(address), 0, None, ctypes.byref(size), buffer
    ):
        return None
    return buffer.raw[: size.value]


def _get_u32(obj: int, selector: str, scope: str = _GLOBAL) -> int | None:
    raw = _get(obj, selector, scope)
    return struct.unpack("=I", raw)[0] if raw and len(raw) == 4 else None


def _get_string(obj: int, selector: str) -> str:
    raw = _get(obj, selector)
    if not raw or len(raw) != ctypes.sizeof(ctypes.c_void_p):
        return ""
    ref = ctypes.c_void_p.from_buffer_copy(raw).value
    if not ref:
        return ""
    out = ctypes.create_string_buffer(1024)
    ok = _cf.CFStringGetCString(ref, out, len(out), _UTF8)
    _cf.CFRelease(ref)
    return out.value.decode("utf-8", "replace") if ok else ""


def _channels(obj: int, scope: str) -> int:
    """Sum channels over an AudioBufferList: u32 count, padding, then 16-byte AudioBuffers."""
    raw = _get(obj, "slay", scope)
    if not raw or len(raw) < 8:
        return 0
    count = struct.unpack_from("=I", raw, 0)[0]
    return sum(struct.unpack_from("=I", raw, 8 + 16 * i)[0] for i in range(count))


@dataclass
class Device:
    id: int
    name: str
    uid: str
    transport: str
    inputs: int
    outputs: int
    rate: float
    available_rates: list[str]
    default_input: bool
    default_output: bool

    @property
    def is_glasses(self) -> bool:
        return bool(GLASSES_RE.search(self.name))


def nominal_rate(device_id: int) -> float | None:
    raw = _get(device_id, "nsrt")
    return struct.unpack("=d", raw)[0] if raw and len(raw) == 8 else None


def _available_rates(device_id: int) -> list[str]:
    raw = _get(device_id, "nsr#") or b""
    size = ctypes.sizeof(_ValueRange)
    rates = []
    for offset in range(0, len(raw) - size + 1, size):
        value = _ValueRange.from_buffer_copy(raw, offset)
        if value.minimum == value.maximum:
            rates.append(f"{value.minimum:.0f}")
        else:
            rates.append(f"{value.minimum:.0f}-{value.maximum:.0f}")
    return rates


def devices() -> list[Device]:
    raw = _get(_SYSTEM_OBJECT, "dev#") or b""
    default_in = _get_u32(_SYSTEM_OBJECT, "dIn ")
    default_out = _get_u32(_SYSTEM_OBJECT, "dOut")
    result = []
    for (device_id,) in struct.iter_unpack("=I", raw):
        transport_raw = _get_u32(device_id, "tran") or 0
        code = struct.pack(">I", transport_raw).decode("latin-1")
        result.append(
            Device(
                id=device_id,
                name=_get_string(device_id, "lnam"),
                uid=_get_string(device_id, "uid "),
                transport=_TRANSPORTS.get(code, code.strip("\0 ") or "unknown"),
                inputs=_channels(device_id, _INPUT),
                outputs=_channels(device_id, _OUTPUT),
                rate=nominal_rate(device_id) or 0.0,
                available_rates=_available_rates(device_id),
                default_input=device_id == default_in,
                default_output=device_id == default_out,
            )
        )
    return result


def hfp_codec_guess(rate: float) -> str:
    return {
        8000: "narrowband, consistent with CVSD",
        16000: "wideband, consistent with mSBC",
        24000: "super-wideband, consistent with AAC-ELD (seen on AirPods)",
    }.get(round(rate), "not a classic HFP rate; macOS may be resampling")
