#!/usr/bin/env python3
"""Write a repeatable 10 s acoustic test signal. No microphone or playback."""
import argparse
import hashlib
import io
import math
from pathlib import Path
import struct
import wave

RATE = 16000
NOTES = (440, 554, 659, 880, 660, 494, 622, 740, 988, 660)


def sample():
    """Mono PCM at 16 kHz with quiet edges and a 100 ms gap per second."""
    out = io.BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setparams((1, 2, RATE, len(NOTES) * RATE, "NONE", "not compressed"))
        for hz in NOTES:
            block = bytearray(RATE * 2)
            for n in range(9 * RATE // 10):
                gain = min(1, n / 320, (9 * RATE // 10 - n) / 320)
                angle = n * (math.tau * hz / RATE)
                value = round(gain * (3200 * math.sin(angle) + 720 * math.sin(2 * angle)))
                struct.pack_into("<h", block, 2 * n, value)
            wav.writeframesraw(block)
    return out.getvalue()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="a new .wav file")
    args = parser.parse_args()
    if args.output.suffix.lower() != ".wav":
        parser.error("choose a new .wav file")
    result = sample()
    with args.output.open("xb") as target:
        target.write(result)
    print("10 s, 16 kHz, mono, signed PCM16, SHA-256", hashlib.sha256(result).hexdigest())
