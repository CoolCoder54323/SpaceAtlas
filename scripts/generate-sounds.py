#!/usr/bin/env python3
"""Render Space Atlas's original synthesized cues as mono, 44.1 kHz PCM WAV."""
import math
from pathlib import Path
import random
import struct
import wave

RATE = 44_100
OUTPUT = Path(__file__).resolve().parents[1] / "Sources/SpaceAtlas/Resources/Sounds"


def smooth(value):
    value = min(1.0, max(0.0, value))
    return value * value * (3.0 - 2.0 * value)


def note(time, start, frequency, decay, color=0.17):
    elapsed = time - start
    if elapsed <= 0:
        return 0.0
    phase = math.tau * frequency * elapsed
    fundamental = math.sin(phase)
    overtone = math.sin(2.01 * phase) * color * math.exp(-3 * elapsed / decay)
    return smooth(elapsed / 0.022) * math.exp(-elapsed / decay) * (fundamental + overtone)


def motif(*notes):
    return lambda time: sum(weight * note(time, start, hz, decay)
                            for start, hz, decay, weight in notes)


def swell(time, center, start_hz, end_hz, breath):
    rate = (end_hz - start_hz) / (2 * center)
    phase = math.tau * (start_hz * time + rate * time * time / 2)
    envelope = math.exp(-0.5 * ((time - center) / (center * 0.30)) ** 2)
    return envelope * (0.54 * math.sin(phase) + 0.12 * math.sin(1.5 * phase) + breath)


def sweep(center, start_hz, end_hz, seed):
    rng = random.Random(seed)
    low = body = 0.0

    def sample(time):
        nonlocal low, body
        low += 0.21 * (rng.uniform(-1, 1) - low)
        body += 0.025 * (low - body)
        return swell(time, center, start_hz, end_hz, (low - body) * 1.0)

    return sample


def render(name, duration, sample, peak=0.65):
    samples = []
    for index in range(round(RATE * duration)):
        time = index / RATE
        fade = smooth(time / 0.024) * smooth((duration - time) / 0.065)
        samples.append(fade * sample(time))
    scale = 32767 * peak / max(map(abs, samples))
    pcm = struct.pack(f"<{len(samples)}h", *(round(value * scale) for value in samples))
    with wave.open(str(OUTPUT / f"{name}.wav"), "wb") as file:
        file.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        file.writeframes(pcm)


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    render("distant-star-sparkle", 1.10,
           motif((0.16, 440.00, 0.26, 0.35), (0.29, 659.25, 0.29, 0.65),
                 (0.43, 880.00, 0.24, 1.00), (0.53, 1108.73, 0.16, 0.25)))
    render("airy-sweep", 1.40, sweep(0.52, 115, 410, 1))
    render("glassy-shimmer", 0.76,
           motif((0.02, 523.25, 0.17, 0.60), (0.10, 783.99, 0.22, 1.00),
                 (0.19, 1046.50, 0.15, 0.40)))
    render("warm-piano-bell", 0.58, motif((0, 329.63, 0.22, 1), (0.04, 659.25, 0.14, 0.28)))
    render("celebration", 1.10,
           motif((0, 392.00, 0.25, 0.75), (0.11, 493.88, 0.26, 0.80),
                 (0.22, 587.33, 0.28, 0.85), (0.36, 783.99, 0.32, 1.00)))
    for index, frequency in enumerate((380, 395, 410, 387, 402), start=1):
        render(f"tap_{index:02}", 0.15, motif((0, frequency, 0.037, 1)), 0.12)
    render("transition_up", 0.37, sweep(0.105, 280, 560, 2))
    render("transition_down", 0.37, sweep(0.105, 490, 245, 3))
    render("swipe_01", 0.31, sweep(0.093, 310, 390, 4), 0.43)
    render("button", 0.37, motif((0, 700, 0.115, 1)))
    render("glockenspiel-success-chime", 0.76,
           motif((0, 523.25, 0.19, 0.70), (0.087, 659.25, 0.22, 0.85),
                 (0.174, 783.99, 0.26, 1.00)))
    render("two-tone-hint-chime", 0.45, motif((0, 440.00, 0.14, 1), (0.10, 587.33, 0.15, 0.85)))
    render("disabled", 0.31, motif((0, 392.00, 0.10, 0.65), (0.07, 293.66, 0.10, 1)))
    render("caution", 0.51, motif((0, 349.23, 0.13, 1), (0.17, 349.23, 0.11, 0.82)))
    render("space-swoosh", 0.61, sweep(0.21, 185, 520, 5))
    render("toggle_on", 0.35, motif((0, 440.00, 0.10, 0.58), (0.055, 659.25, 0.11, 1)))
    render("soft-ui-tap", 0.32, motif((0, 250, 0.095, 1)))
    render("toggle_off", 0.35, motif((0, 587.33, 0.10, 0.58), (0.055, 392.00, 0.11, 1)))
    render("fast-cloth-swish", 0.36, sweep(0.10, 530, 230, 6))


if __name__ == "__main__":
    main()
