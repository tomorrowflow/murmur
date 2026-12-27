import sys, time, json, soundfile as sf
from neutts import NeuTTSMini

out = sys.argv[1]
engine = sys.argv[2] if len(sys.argv) > 2 else "auto"   # "auto" or "off" (CPU only)
sentences = [l.strip() for l in open("sentences.txt") if l.strip()]

t = time.perf_counter()
tts = NeuTTSMini() if engine == "auto" else NeuTTSMini(neural_engine="off")
load = time.perf_counter() - t
tts.infer("Warm up.", speaker="amelia")

rows = []
for i, s in enumerate(sentences):
    t = time.perf_counter()
    wav = tts.infer(s, speaker="amelia")
    synth = time.perf_counter() - t
    dur = len(wav) / tts.sample_rate
    t = time.perf_counter()
    first = None
    for chunk in tts.infer_stream(s, speaker="amelia"):
        if first is None:
            first = time.perf_counter() - t
    sf.write(f"{out}/neutts-{engine}-{i+1}.wav", wav, tts.sample_rate)
    rows.append({"i": i + 1, "synth": synth, "audio": dur, "first_stream": first})
print(json.dumps({"engine": f"neutts-{engine}", "load": load, "sr": tts.sample_rate, "rows": rows}))
