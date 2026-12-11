"""Render one Genesis line with several local TTS engines; time them and save the clips to tts/samples/."""
import sys, time
import numpy as np
from mlx_audio.tts.utils import load
from mlx_audio.audio_io import write

TEXT = "Morning, Sam. Drizzle's due this afternoon, so grab an umbrella if you're heading out. Your first meeting is at eleven."
CANDIDATES = [
    ("kokoro", "mlx-community/Kokoro-82M-bf16", [("af_heart", {"voice": "af_heart", "lang_code": "a"}),
                                                  ("bf_emma", {"voice": "bf_emma", "lang_code": "b"}),
                                                  ("am_michael", {"voice": "am_michael", "lang_code": "a"}),
                                                  ("bm_george", {"voice": "bm_george", "lang_code": "b"})]),
    ("soprano", "mlx-community/Soprano-1.1-80M-bf16", [("default", {})]),
    ("pocket", "mlx-community/pocket-tts", [("default", {})]),
    ("kitten", "mlx-community/kitten-tts-mini-0.8", [("default", {})]),
    ("chatterbox-turbo", "mlx-community/chatterbox-turbo-4bit", [("default", {})]),
]
only = sys.argv[1:]

def render(model, text, kw):
    t0 = time.perf_counter(); first = None; chunks = []
    for r in model.generate(text=text, **kw):
        if first is None: first = time.perf_counter() - t0
        chunks.append(np.array(r.audio).reshape(-1))
    return first, time.perf_counter() - t0, np.concatenate(chunks)

for name, repo, voices in CANDIDATES:
    if only and name not in only: continue
    try:
        t0 = time.perf_counter(); model = load(repo); load_s = time.perf_counter() - t0
        sr = model.sample_rate
        for label, kw in voices:
            render(model, "Hi there.", kw)  # warm up (first call compiles)
            first, total, audio = render(model, TEXT, kw)
            secs = len(audio) / sr
            write(f"tts/samples/{name}-{label}.wav", audio, sr)
            print(f"{name:17} {label:11} load {load_s:5.1f}s | first audio {first*1000:6.0f} ms | {total:4.2f}s for {secs:4.1f}s of speech (RTF {total/secs:.2f})", flush=True)
    except Exception as e:
        print(f"{name:17} FAILED: {type(e).__name__}: {str(e)[:160]}", flush=True)
