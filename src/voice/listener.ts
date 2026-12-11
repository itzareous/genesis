import { execFile, spawn, type ChildProcess } from "node:child_process";
import { promisify } from "node:util";
import { existsSync, rmSync, openAsBlob } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { config, paths } from "../config.js";

const WHISPER_URL = `http://127.0.0.1:${config.voice.whisperPort}`;
let server: ChildProcess | undefined;
let ready: Promise<void> | undefined;

async function reachable(): Promise<boolean> {
  try {
    await fetch(WHISPER_URL, { signal: AbortSignal.timeout(500) });
    return true;
  } catch {
    return false;
  }
}

/** A command on the PATH (as the engine was started with it). */
const onPath = (cmd: string) => (process.env.PATH ?? "").split(":").some((dir) => dir && existsSync(join(dir, cmd)));

/**
 * Voice notes need whisper.cpp's server, ffmpeg and a Whisper model on this Mac (Homebrew `whisper-cpp` and `ffmpeg`).
 * The download doesn't include them: without them, voice notes are declined politely and typed messages still work.
 */
export const canTranscribe = () => onPath("whisper-server") && onPath("ffmpeg") && existsSync(paths.whisperModel);

/**
 * Keep whisper.cpp's server resident so the model loads once (about 1.6s per
 * utterance instead of about 10s with a cold whisper-cli).
 */
export function startWhisper(): Promise<void> {
  ready ??= (async () => {
    if (await reachable()) return; // already running (e.g. another Genesis process)
    if (!existsSync(paths.whisperModel)) {
      throw new Error(`Whisper model missing at ${paths.whisperModel} (see README)`);
    }
    server = spawn(
      "whisper-server",
      ["-m", paths.whisperModel, "--host", "127.0.0.1", "--port", String(config.voice.whisperPort), "-l", config.voice.language],
      { stdio: "ignore" },
    );
    process.once("exit", () => server?.kill());
    for (let i = 0; i < 120; i++) {
      if (await reachable()) return;
      await wait(250);
    }
    throw new Error("whisper-server did not start within 30s");
  })();
  return ready;
}

export async function transcribe(wav: string): Promise<string> {
  await startWhisper();
  const form = new FormData();
  form.append("file", await openAsBlob(wav), "input.wav");
  form.append("response_format", "json");
  form.append("temperature", "0");
  form.append("prompt", `${config.name}, ${config.owner}.`); // bias Whisper towards the names it will hear
  const res = await fetch(`${WHISPER_URL}/inference`, { method: "POST", body: form });
  if (!res.ok) throw new Error(`whisper-server ${res.status}: ${await res.text()}`);
  const { text = "" } = (await res.json()) as { text?: string };
  return clean(text);
}

const clean = (text: string) =>
  text
    .replace(/\[[^\]]*\]/g, "") // Whisper's sound labels: [BLANK_AUDIO], [SOBBING], [Music]...
    .replace(/\([^)]*\)/g, "") // ...and (laughs), (silence)
    .replace(/\s+/g, " ")
    .replace(/^[-–—,.\s]+/, "") // a leading dash or comma it sometimes adds
    .trim();

/** Words heard, not counting the names in Whisper's prompt: in noise it can echo just those back (", Sam."). */
const names = new Set(`${config.name} ${config.owner}`.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []);
const words = (text: string) => (text.toLowerCase().match(/[\p{L}\p{N}]+/gu) ?? []).filter((w) => !names.has(w)).length;

/**
 * Whisper heard (almost) nothing: no words at all (the quick English model gives "." or "," for a whole voice note
 * when the voice competes with other talk or noise) or far fewer than anyone says in that long.
 */
export const heardLittle = (text: string, seconds: number) => words(text) === 0 || (seconds >= 10 && words(text) < seconds / 8);

/**
 * A recorded message (a Telegram voice note): the quick English model first, then, if it heard (almost) nothing, the
 * large multilingual one (an accent, a noisy room, a quiet phone or another language; about 10s more). "" when
 * neither heard any words.
 */
export async function transcribeNote(wav: string, seconds: number): Promise<{ text: string; model: string }> {
  const quick = await transcribe(wav);
  if (!heardLittle(quick, seconds) || !existsSync(paths.whisperLargeModel) || !onPath("whisper-cli")) {
    return { text: words(quick) ? quick : "", model: "small" };
  }
  const { stdout } = await promisify(execFile)(
    "whisper-cli",
    ["-m", paths.whisperLargeModel, "-l", "auto", "-nt", "-np", "--prompt", `${config.name}, ${config.owner}.`, "-f", wav],
    { timeout: 180_000, maxBuffer: 4 << 20 },
  );
  const large = clean(stdout);
  // Whichever heard more.
  const best = words(large) >= words(quick) ? large : quick;
  return { text: words(best) ? best : "", model: best === large ? "large" : "small" };
}

/** Push-to-talk: start() opens the mic, stop() closes it and returns the transcript. */
export class Listener {
  private rec?: ChildProcess;

  start() {
    rmSync(paths.recording, { force: true });
    this.rec = spawn(
      "ffmpeg",
      [
        "-hide_banner", "-loglevel", "error",
        "-f", "avfoundation", "-i", `:${config.voice.micDevice}`,
        "-ac", "1", "-ar", "16000", "-y", paths.recording,
      ],
      { stdio: ["pipe", "ignore", "pipe"] },
    );
    let err = "";
    this.rec.stderr?.on("data", (d) => (err += d));
    this.rec.on("exit", (code) => {
      if (code && code !== 255) process.stderr.write(`\n[mic] ffmpeg exited ${code}: ${err.trim()}\n`);
    });
  }

  async stop(): Promise<string> {
    const rec = this.rec;
    this.rec = undefined;
    if (!rec) return "";
    await new Promise<void>((resolve) => {
      rec.once("exit", () => resolve());
      rec.stdin?.write("q"); // ffmpeg finalises the WAV header on 'q'
      setTimeout(() => rec.kill("SIGINT"), 1500);
    });
    if (!existsSync(paths.recording)) return "";
    return transcribe(paths.recording);
  }
}
