# Clip and Anker D3200 comparison procedure

> See sections 4 and 9 of the [audio quality test standard](audio_quality_standard.md) for the corpus and comparison method.

## Preparation (5 min)

- [ ] Copy `corpus/test_combined.wav` to the phone. The 19-minute file contains four distance segments.
- [ ] Fully charge Clip and install the test firmware.
- [ ] Fully charge the Anker recorder.
- [ ] Bring a tape measure.

## Select the Clip mode in a BLE or UDP terminal

```
AT+MODE=merge     → Enhanced (DSP + AGC)
AT+MODE=stereo    → Normal (no DSP in this test configuration)
AT+RECORD         → Start recording
AT+STOP           → Stop recording
```

---

## Test procedure

> Play `test_combined.wav` once per run. Its four segments cover 0.5 m, 1 m, 2 m and 3 m.
> Each segment contains about 4.7 minutes of Chinese, English and digits. Move the recorders during the 8 seconds of silence between segments.
> **Keep both recorders running continuously across all four distances.**

### Quiet room (about 40 min)

**Round 1.** Record on Clip in Enhanced mode and on the Anker at the same time for about 19 minutes.
1. Position both devices 0.5 m from the speaker and start recording.
2. Play `test_combined.wav`.
3. At the end of segment 1 (about 4:43), move to 1 m within 8 seconds.
4. At the end of segment 2 (about 9:31), move to 2 m within 8 seconds.
5. At the end of segment 3 (about 14:19), move to 3 m within 8 seconds.
6. Stop both recorders after playback ends.

**Round 2.** Select Normal mode with `AT+MODE=stereo`. Repeat the same steps with both recorders running for about 19 minutes.

### Meeting room (about 40 min)

Move to the meeting room and repeat rounds 1 and 2.

---

## Estimated time

| Task | Time |
|------|------|
| Preparation | 5 min |
| Two quiet-room runs (about 19 min each) | 40 min |
| Change rooms | 5 min |
| Two meeting-room runs (about 19 min each) | 40 min |
| Export | 10 min |
| **Total** | **About 1.5 hours** |

---

## File names

Export the recordings under `results/` using the following layout.

```
results/
  quiet/
    clip_enhanced.ogg    ← One continuous recording
    clip_normal.ogg
    anker.ogg
  meeting/
    clip_enhanced.ogg
    clip_normal.ogg
    anker.ogg
```

---

## Analyze the recordings

```bash
cd applications/clip/tests/audio_test

# Split by distance using the timestamps in distances.json
python tools/audio_test_runner.py split

# Compare basic audio parameters
python tools/audio_test_runner.py analyze --report

# Evaluate speech recognition (optional, requires Whisper)
python tools/audio_test_runner.py wer
```

The split command creates the following files for each distance.
```
results/quiet/0.5m/clip_enhanced_zh.wav  clip_enhanced_en.wav  clip_enhanced_digits.wav
results/quiet/1m/   ...
results/quiet/2m/   ...
results/quiet/3m/   ...
```
