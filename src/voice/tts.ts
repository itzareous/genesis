import { spawn, type ChildProcess } from "node:child_process";
import { existsSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { config, DATA, HOME, ROOT, refreshConfig } from "../config.js";
import { problem } from "../health.js";

/** Neural voice (tts/server.py, Kokoro on the Mac's GPU), kept resident so each sentence renders in a few hundred ms. */
const tts = config.voice.tts; // model and port are fixed at launch; voice and speed are read live
const URL_BASE = `http://127.0.0.1:${tts?.port ?? 8179}`;
/** The voice's Python environment: tts/.venv in the repo, or in Application Support once the app has downloaded it. */
const PYTHON = join(HOME, "tts/.venv/bin/python");
let server: ChildProcess | undefined;
let ready: Promise<boolean> | undefined;
let up = false; // the server answered: until then, don't make speech wait for it

export const neuralVoice = () => config.voice.tts?.engine === "kokoro";

async function reachable(): Promise<boolean> {
  try {
    return (await fetch(URL_BASE, { signal: AbortSignal.timeout(400) })).ok;
  } catch {
    return false;
  }
}

/** Start the voice server (once). Resolves false if it can't, and Genesis falls back to macOS `say`. */
export function startVoice(): Promise<boolean> {
  ready ??= (async (): Promise<boolean> => {
    if (!neuralVoice()) return false;
    if (await reachable()) return true;
    if (!existsSync(PYTHON)) return false;
    server = spawn(PYTHON, [join(ROOT, "tts/server.py"), "--model", tts!.model, "--voice", tts!.voice, "--port", String(tts!.port), "--speaker-model", join(ROOT, "models/speaker-campplus-en.onnx")], {
      stdio: "ignore",
    });
    process.once("exit", () => server?.kill());
    for (let i = 0; i < 240; i++) {
      if (await reachable()) return true;
      if (server.exitCode !== null) return false;
      await wait(250);
    }
    return false;
  })().then((ok) => (up = ok));
  return ready;
}

/** Render one sentence to a temporary WAV; null means "use `say` for this one". */
export async function render(text: string): Promise<string | null> {
  refreshConfig();
  if (!neuralVoice() || !up) return null;
  try {
    const res = await fetch(`${URL_BASE}/speak`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ text, voice: config.voice.tts!.voice, speed: config.voice.tts!.speed }),
      signal: AbortSignal.timeout(10_000),
    });
    if (!res.ok) return null; // one bad sentence: say it with `say`
    const file = join(DATA, `tts-${randomUUID().slice(0, 8)}.wav`);
    writeFileSync(file, Buffer.from(await res.arrayBuffer()));
    return file;
  } catch {
    // The server stopped answering (crashed or got killed): speak with `say` for now and bring it back.
    if (!(await reachable())) restartVoice();
    return null;
  }
}

/** The app finished downloading the voice: try again now (until then Genesis speaks with the Mac's voice). */
export function voiceInstalled() {
  if (up) return;
  ready = undefined;
  startVoice().then((ok) => process.stderr.write(`voice server ${ok ? "started after download" : "still unavailable after download"}\n`));
}

/** Forget the dead server and start a fresh one in the background. */
function restartVoice() {
  if (!up) return; // already restarting
  up = false;
  ready = undefined;
  server?.kill();
  server = undefined;
  problem("voice", "Genesis's voice server stopped; using the Mac's voice while it restarts");
  startVoice().then((ok) => {
    process.stderr.write(`voice server ${ok ? "restarted" : "couldn't restart"}\n`);
    problem("voice", ok ? "Voice server restarted" : "The voice server couldn't restart; Genesis is using the Mac's voice", undefined, ok);
  });
}
