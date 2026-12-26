# Kokoro vs NeuTTS benchmark

Both read the same `sentences.txt` one sentence at a time, after a warm-up call, and save one WAV per sentence.

```bash
# Kokoro, the way Read Aloud calls it (use a release build; debug slows FluidAudio's text processing)
swift build -c release --product TestTTSBench
.build/release/TestTTSBench scripts/tts-bench/sentences.txt /tmp/tts

# NeuTTS Mini 1 (gated: accept the terms on Hugging Face, then `hf auth login`)
python3 -m venv /tmp/neutts-venv && /tmp/neutts-venv/bin/pip install neutts soundfile
cd scripts/tts-bench && NEUTTS_TELEMETRY=0 /tmp/neutts-venv/bin/python -I neutts_bench.py /tmp/tts off   # or: auto (Neural Engine)
```

`NEUTTS_TELEMETRY=0` turns off neutts's anonymous usage counts, which are on by default.
