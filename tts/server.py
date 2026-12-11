"""Genesis's voice: a small resident TTS server (mlx-audio on Apple Silicon), so each sentence is quick to render.
It also fingerprints voices (speaker embeddings, sherpa-onnx), so Genesis can tell the owner from everyone else.

POST /speak {"text": "...", "voice": "bf_emma", "speed": 1.0}  ->  audio/wav
POST /embed  <16 kHz mono 16-bit PCM bytes>                      ->  {"embedding": [...]}
GET  /                                                         ->  "ok" once the model is loaded

Run: tts/.venv/bin/python tts/server.py --model mlx-community/Kokoro-82M-bf16 --port 8179
"""

import argparse
import io
import json
import threading
import time
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np
from mlx_audio.tts.utils import load

parser = argparse.ArgumentParser()
parser.add_argument("--model", default="mlx-community/Kokoro-82M-bf16")
parser.add_argument("--voice", default="bf_emma")
parser.add_argument("--port", type=int, default=8179)
parser.add_argument("--speaker-model", default="models/speaker-campplus-en.onnx")
args = parser.parse_args()

model = load(args.model)
lock = threading.Lock()  # one render at a time on the GPU


def lang_for(voice: str) -> str:
    # Kokoro voice names start with their accent: a = American, b = British.
    return voice[0] if voice[:1] in ("a", "b") else "a"


def render(text: str, voice: str, speed: float) -> bytes:
    with lock:
        chunks = [np.array(r.audio).reshape(-1) for r in model.generate(text=text, voice=voice, speed=speed, lang_code=lang_for(voice))]
    audio = np.concatenate(chunks) if chunks else np.zeros(1, dtype=np.float32)
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
    out = io.BytesIO()
    with wave.open(out, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(model.sample_rate)
        w.writeframes(pcm)
    return out.getvalue()


render("Ready.", args.voice, 1.0)  # warm up: the first render compiles

_speaker = None


def embed(pcm: bytes) -> list[float]:
    """A voice fingerprint for a clip (loaded on first use; CPU, a few ms per sentence)."""
    global _speaker
    import sherpa_onnx

    if _speaker is None:
        _speaker = sherpa_onnx.SpeakerEmbeddingExtractor(
            sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=args.speaker_model, num_threads=2)
        )
    samples = np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768
    stream = _speaker.create_stream()
    stream.accept_waveform(16000, samples)
    stream.input_finished()
    return list(map(float, _speaker.compute(stream)))


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a):  # quiet
        pass

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok")

    def do_POST(self):
        if self.path == "/embed":
            try:
                body = json.dumps({"embedding": embed(self.rfile.read(int(self.headers.get("Content-Length", 0))))}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            except Exception as e:
                self.send_error(500, str(e)[:200])
            return
        if self.path != "/speak":
            self.send_error(404)
            return
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
            t0 = time.perf_counter()
            wav = render(str(body.get("text", "")), str(body.get("voice") or args.voice), float(body.get("speed") or 1.0))
            self.send_response(200)
            self.send_header("Content-Type", "audio/wav")
            self.send_header("Content-Length", str(len(wav)))
            self.send_header("X-Render-Ms", str(round((time.perf_counter() - t0) * 1000)))
            self.end_headers()
            self.wfile.write(wav)
        except Exception as e:  # keep serving; the engine falls back to `say`
            self.send_error(500, str(e)[:200])


ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
