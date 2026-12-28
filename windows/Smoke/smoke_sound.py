"""Listens to what the PC plays and prints how loud each test tone is, a few times a second.

It runs on its own, because the sound library and pywinauto each want to set up COM in their own way.
"""

import json
import sys
import time

import numpy
import soundcard

RATE, SAMPLES = 48000, 12000
tones = [int(tone) for tone in sys.argv[1:]]
speaker = soundcard.default_speaker()
turn = numpy.exp(-2j * numpy.pi * numpy.outer(tones, numpy.arange(SAMPLES)) / RATE) * numpy.hanning(SAMPLES)
with soundcard.get_microphone(speaker.id, include_loopback=True).recorder(samplerate=RATE, channels=2) as recorder:
    while True:
        heard = recorder.record(numframes=SAMPLES)[:, 0]
        levels = numpy.abs(turn @ heard) * 4 / SAMPLES
        print(json.dumps({"at": time.time(), "levels": [round(float(level), 5) for level in levels]}), flush=True)
