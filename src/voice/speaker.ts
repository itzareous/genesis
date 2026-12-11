import { spawn, type ChildProcess } from "node:child_process";
import { rmSync } from "node:fs";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { config, currency, DATA } from "../config.js";
import { render } from "./tts.js";

/**
 * Plays one audio file and resolves when it has finished (or was stopped).
 * The Mac app plays it itself (echo cancellation, mouth movement); the terminal uses afplay.
 */
export interface Player {
  play(file: string, text: string): Promise<void>;
  stop(): void;
}

export const afplay = (): Player => {
  let proc: ChildProcess | undefined;
  return {
    play: (file) =>
      new Promise((resolve) => {
        proc = spawn("afplay", [file], { stdio: "ignore" });
        proc.on("exit", () => resolve());
        proc.on("error", () => resolve());
      }),
    stop: () => proc?.kill(),
  };
};

/** macOS `say` into a file, for when the neural voice isn't available. */
function sayToFile(text: string): Promise<string | null> {
  const file = join(DATA, `tts-${randomUUID().slice(0, 8)}.aiff`);
  return new Promise((resolve) => {
    const p = spawn("say", ["-v", config.voice.speak, "-r", String(config.voice.rate), "-o", file, text], { stdio: "ignore" });
    p.on("exit", (code) => resolve(code === 0 ? file : null));
    p.on("error", () => resolve(null));
  });
}

interface Line {
  text: string;
  /** The rendered sentence (neural voice), started as soon as the sentence is complete; null = use `say`. */
  audio: Promise<string | null>;
}

/**
 * Turn streamed model text into spoken sentences, played one at a time.
 * Each sentence is rendered by the neural voice the moment it's complete, so the next one is usually ready
 * before the current one finishes; anything that can't be rendered is spoken with macOS `say`.
 */
export class Speaker {
  private buffer = "";
  private queue: Line[] = [];
  private talking = false;
  /** Where audio goes: the app (set by the engine) or afplay. */
  player: Player = afplay();
  private generation = 0; // bumped by stop(): late renders from before it are dropped
  private idleWaiters: (() => void)[] = [];
  enabled = true;
  /** Muted (mute.ts): nothing is spoken, whatever `enabled` says. */
  muted?: () => boolean;
  /** Called with true when speech starts and false when the queue drains. */
  onSpeakingChange?: (speaking: boolean) => void;

  /** Feed streamed text; whole sentences are queued for speech as soon as they complete. */
  push(delta: string) {
    if (!this.enabled || this.muted?.()) return;
    this.buffer += delta;
    const re = /^([\s\S]*?[.!?…:](?=\s)|[\s\S]*?\n)/;
    let m: RegExpMatchArray | null;
    while ((m = this.buffer.match(re))) {
      this.enqueue(m[1]);
      this.buffer = this.buffer.slice(m[1].length);
    }
  }

  /** Speak whatever is left in the buffer. */
  flush() {
    if (this.buffer.trim()) this.enqueue(this.buffer);
    this.buffer = "";
  }

  /** `evenMuted`: Settings' voice preview, which the owner asked to hear. */
  say(text: string, evenMuted = false) {
    if (!this.enabled || (!evenMuted && this.muted?.())) return;
    this.enqueue(text);
  }

  /** Stop talking immediately and drop anything queued. */
  stop() {
    this.generation++;
    for (const line of this.queue) line.audio.then((f) => f && rmSync(f, { force: true }));
    this.queue = [];
    this.buffer = "";
    this.player.stop();
    this.finished();
  }

  get speaking() {
    return this.talking;
  }

  /** Resolves when everything queued has been spoken. */
  idle(): Promise<void> {
    if (!this.talking) return Promise.resolve();
    return new Promise((r) => this.idleWaiters.push(r));
  }

  private enqueue(raw: string) {
    const text = speakable(raw);
    if (!text) return;
    this.queue.push({ text, audio: render(text) });
    if (!this.talking) {
      this.talking = true;
      this.onSpeakingChange?.(true);
      this.next();
    }
  }

  private async next() {
    const line = this.queue.shift();
    if (!line) return this.finished();
    const gen = this.generation;
    const file = (await line.audio) ?? (await sayToFile(line.text));
    if (gen !== this.generation) {
      if (file) rmSync(file, { force: true });
      return;
    }
    if (file) {
      await this.player.play(file, line.text);
      rmSync(file, { force: true });
    }
    if (gen === this.generation) this.next();
  }

  private finished() {
    if (!this.talking) return;
    this.talking = false;
    this.onSpeakingChange?.(false);
    this.idleWaiters.splice(0).forEach((r) => r());
  }
}

/** The currency symbol to say as a word ("₹250" → "rupees 250"). The voice already reads $, £, € and ¥ itself. */
function spokenCurrency(): RegExp {
  const { symbol } = currency();
  if (!symbol || ["$", "£", "€", "¥"].includes(symbol) || /^[A-Za-z]+$/.test(symbol)) return /(?!)/g;
  return new RegExp(`${symbol.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\s?`, "g");
}

/** Strip markdown and other things that sound wrong when read aloud. */
export function speakable(s: string): string {
  return s
    .replace(/```[\s\S]*?```/g, " ")
    .replace(/`([^`]*)`/g, "$1")
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/https?:\/\/\S+/g, "")
    .replace(/^\s*[-*•]\s+/gm, "")
    .replace(/^\s*#+\s*/gm, "")
    .replace(/[*_~>|]/g, "")
    .replace(spokenCurrency(), `${currency().name} `)
    .replace(/\s+/g, " ")
    .trim();
}
