#!/usr/bin/env python3
"""Generate Henka's original UI sound cues.

Every cue is synthesized from scratch in this script (no samples, no third-party audio),
dedicated to the public domain under CC0-1.0. The resulting short Ogg Vorbis files live in
flutter_app/android/app/src/main/res/raw/ and are played through Android SoundPool.

Usage: python3 scripts/generate_sounds.py
Requires: ffmpeg with libvorbis.
"""
from __future__ import annotations

import math
import shutil
import struct
import subprocess
import tempfile
import wave
from pathlib import Path

RATE = 32000
ROOT = Path(__file__).resolve().parents[1]
RAW_DIR = ROOT / "flutter_app" / "android" / "app" / "src" / "main" / "res" / "raw"


def envelope(t: float, duration: float, attack: float = 0.006, release: float = 0.03) -> float:
    if t < 0 or t > duration:
        return 0.0
    a = min(1.0, t / attack) if attack > 0 else 1.0
    r = min(1.0, (duration - t) / release) if release > 0 else 1.0
    return max(0.0, a * r)


def cue_tap(duration: float = 0.055) -> list[float]:
    out = []
    for i in range(int(RATE * duration)):
        t = i / RATE
        env = envelope(t, duration, 0.002, 0.045)
        # Soft, rounded tick: two short partials with fast exponential decay.
        value = 0.60 * math.sin(2 * math.pi * 1180 * t) * math.exp(-t * 95)
        value += 0.24 * math.sin(2 * math.pi * 2140 * t) * math.exp(-t * 140)
        value += 0.12 * math.sin(2 * math.pi * 590 * t) * math.exp(-t * 70)
        out.append(value * env)
    return out


def cue_select(duration: float = 0.085) -> list[float]:
    out = []
    for i in range(int(RATE * duration)):
        t = i / RATE
        env = envelope(t, duration, 0.004, 0.04)
        value = 0.55 * math.sin(2 * math.pi * 880 * t) * math.exp(-t * 38)
        value += 0.30 * math.sin(2 * math.pi * 1320 * t) * math.exp(-t * 46)
        out.append(value * env)
    return out


def _note(freq: float, start: float, length: float, amp: float, total: list[float], decay: float = 5.0, harmonic: float = 0.18) -> None:
    base = int(RATE * start)
    count = int(RATE * length)
    for j in range(count):
        t = j / RATE
        if base + j >= len(total):
            break
        env = envelope(t, length, 0.012, 0.07)
        tone = math.sin(2 * math.pi * freq * t)
        tone += harmonic * math.sin(2 * math.pi * freq * 2 * t) * math.exp(-t * 12)
        total[base + j] += amp * tone * env * math.exp(-t * decay)


def cue_start(duration: float = 0.26) -> list[float]:
    out = [0.0] * int(RATE * duration)
    _note(523.25, 0.0, 0.15, 0.50, out, decay=4.0)
    _note(783.99, 0.095, 0.16, 0.46, out, decay=5.0)
    return out


def cue_complete(duration: float = 0.46) -> list[float]:
    out = [0.0] * int(RATE * duration)
    _note(659.25, 0.0, 0.26, 0.42, out, decay=3.0)
    _note(880.00, 0.085, 0.28, 0.42, out, decay=3.2)
    _note(1318.51, 0.17, 0.29, 0.38, out, decay=3.4)
    _note(1760.00, 0.17, 0.24, 0.12, out, decay=7.0)
    return out


def cue_saved(duration: float = 0.30) -> list[float]:
    out = [0.0] * int(RATE * duration)
    _note(783.99, 0.0, 0.14, 0.46, out, decay=5.0)
    _note(1046.50, 0.075, 0.22, 0.48, out, decay=4.0)
    return out


def cue_error(duration: float = 0.34) -> list[float]:
    out = [0.0] * int(RATE * duration)
    _note(392.00, 0.0, 0.17, 0.46, out, decay=3.4, harmonic=0.10)
    _note(311.13, 0.115, 0.22, 0.48, out, decay=3.8, harmonic=0.10)
    return out


CUES = {
    "henka_tap": cue_tap,
    "henka_select": cue_select,
    "henka_start": cue_start,
    "henka_complete": cue_complete,
    "henka_saved": cue_saved,
    "henka_error": cue_error,
}


def write_wav(path: Path, samples: list[float]) -> None:
    peak = max(1e-9, max(abs(s) for s in samples))
    # Keep a consistent, deliberately quiet headroom (about -7 dBFS peak).
    gain = 0.46 / peak
    with wave.open(str(path), "wb") as wav:
        wav.setnchannels(1)
        wav.setsampwidth(2)
        wav.setframerate(RATE)
        frames = bytearray()
        for s in samples:
            v = int(max(-1.0, min(1.0, s * gain)) * 32767)
            frames += struct.pack("<h", v)
        wav.writeframes(bytes(frames))


def main() -> None:
    if shutil.which("ffmpeg") is None:
        raise SystemExit("ffmpeg is required to encode Ogg Vorbis cues")
    RAW_DIR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="henka-sounds-") as tmp:
        tmp_path = Path(tmp)
        for name, make in CUES.items():
            wav_path = tmp_path / f"{name}.wav"
            ogg_path = RAW_DIR / f"{name}.ogg"
            write_wav(wav_path, make())
            subprocess.run(
                [
                    "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                    "-i", str(wav_path),
                    "-ac", "1", "-ar", "32000",
                    "-c:a", "libvorbis", "-q:a", "1",
                    "-map_metadata", "-1", str(ogg_path),
                ],
                check=True,
            )
            print(f"{ogg_path.relative_to(ROOT)}  {ogg_path.stat().st_size} bytes")


if __name__ == "__main__":
    main()
