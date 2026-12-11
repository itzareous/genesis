import { copyFileSync, existsSync, readFileSync, mkdirSync, statSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { EffortLevel } from "@anthropic-ai/claude-agent-sdk";

/** Where the engine's code lives: the repo, or Genesis.app/Contents/Resources/engine in the download. */
export const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..");
/** Where this user's settings and data live: the repo when run from source, ~/Library/Application Support/Genesis in
 *  the download (the app passes it as GENESIS_HOME). */
export const HOME = process.env.GENESIS_HOME ? resolve(process.env.GENESIS_HOME) : ROOT;
export const DATA = join(HOME, "data");
/** Test engines (scripts/*-flow.ts): a fresh, unsaved conversation, their own history file, no Telegram polling. */
export const TEST = process.env.GENESIS_TEST === "1";
mkdirSync(DATA, { recursive: true });

export interface GenesisConfig {
  /** The assistant's name (and the default wake word). */
  name: string;
  /** The user's name. A new install starts blank and fills it in on the Settings page. */
  owner: string;
  timezone: string;
  /** For the weather; not set until the user picks a city in Settings. */
  location?: { name: string; lat: number; lon: number };
  /** The user's money: how amounts are written and said. */
  currency?: Currency;
  bootSequence: boolean;
  /** A spoken briefing each morning at this local time (HH:MM), when Genesis has been running since the day before. */
  briefing?: { time: string };
  /** A written review of the week, on this weekday at this local time (HH:MM). */
  review?: { day: string; time: string };
  model: string;
  effort: EffortLevel;
  voice: {
    speak: string;
    rate: number;
    micDevice: string;
    whisperModel: string;
    /** Larger multilingual Whisper, for voice notes the quick model hears (almost) nothing in. Used when it's there. */
    whisperLargeModel?: string;
    language: string;
    whisperPort: number;
    wakeWords: string[];
    followUpSeconds: number;
    /** Neural voice; without it (or if it fails) Genesis speaks with macOS `say` using `speak` and `rate`. */
    tts?: { engine: "kokoro" | "say"; model: string; voice: string; speed: number; port: number };
  };
}

export interface Currency {
  code: string; // ISO 4217, e.g. "EUR"
  symbol: string; // e.g. "€"
  name: string; // how it's said, e.g. "euros"
}

/** Each user's own settings (not in the public repo). A new install starts from the example: a blank Genesis. */
const CONFIG_FILE = join(HOME, "genesis.config.json");
const EXAMPLE_FILE = join(ROOT, "genesis.config.example.json");
if (!existsSync(CONFIG_FILE) && existsSync(EXAMPLE_FILE)) copyFileSync(EXAMPLE_FILE, CONFIG_FILE);

/** What a blank setting means: the assistant is "Genesis", the time zone is the Mac's, and the user is "the owner"
 *  until they give their name (in memory only: nothing is written back). */
function withDefaults(c: GenesisConfig): GenesisConfig {
  if (!c.name?.trim()) c.name = "Genesis";
  if (!c.owner?.trim()) c.owner = "the owner";
  if (!c.timezone?.trim()) c.timezone = Intl.DateTimeFormat().resolvedOptions().timeZone;
  return c;
}

let configStamp = statSync(CONFIG_FILE).mtimeMs;
export const config: GenesisConfig = withDefaults(JSON.parse(readFileSync(CONFIG_FILE, "utf8")));

/** Pick up edits from the dashboard's Settings (voice, speed, location) without restarting. Cheap: checks mtime. */
export function refreshConfig() {
  try {
    const stamp = statSync(CONFIG_FILE).mtimeMs;
    if (stamp === configStamp) return;
    configStamp = stamp;
    Object.assign(config, withDefaults(JSON.parse(readFileSync(CONFIG_FILE, "utf8"))));
  } catch {
    // a half-written file: keep the previous settings
  }
}

/** The user's currency (Settings); US dollars until one is set (the app sets the Mac's own on first launch). */
export function currency(): Currency {
  const c = config.currency;
  if (c?.code) return { code: c.code, symbol: c.symbol || c.code, name: c.name || c.code };
  return { code: "USD", symbol: "$", name: "US dollars" };
}

/** "euros (€, EUR)" for prompts. */
export const currencyText = () => {
  const c = currency();
  return `${c.name} (${c.symbol}, ${c.code})`;
};

// A test engine works on a copy of memory, so a "remember" in a test never lands in the real one.
if (TEST && existsSync(join(DATA, "memory.md"))) copyFileSync(join(DATA, "memory.md"), join(DATA, "memory.test.md"));
const own = (name: string, ext: string) => join(DATA, TEST ? `${name}.test.${ext}` : `${name}.${ext}`);

export const paths = {
  state: join(DATA, "state.json"),
  memory: own("memory", "md"),
  /** The user's own notes on who their assistant is and how it should behave (Settings → About you). */
  persona: join(DATA, "persona.md"),
  history: join(DATA, TEST ? "history.test.jsonl" : "history.jsonl"),
  days: join(DATA, "days"),
  reminders: own("reminders", "json"),
  proactive: own("proactive", "json"),
  weeks: join(DATA, "weeks"),
  watch: own("watch", "json"),
  recording: join(DATA, "input.wav"),
  whisperModel: resolve(HOME, config.voice.whisperModel),
  whisperLargeModel: resolve(HOME, config.voice.whisperLargeModel ?? "models/ggml-large-v3-turbo-q5_0.bin"),
};
