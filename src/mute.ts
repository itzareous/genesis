import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { config, DATA } from "./config.js";

/**
 * Mute: Genesis says nothing out loud (in a meeting, say). It still hears its name and answers on screen, so
 * "Genesis, unmute" works; what it would bring up by itself goes to Telegram, or waits. A timed mute ends on its own.
 * Kept in data/mute.json, so a restart doesn't unmute it.
 */
interface MuteState {
  on: boolean;
  /** When it ends by itself (ISO); none = until unmuted. */
  until?: string;
}

const FILE = () => join(DATA, "mute.json");
let state: MuteState = load();
let timer: ReturnType<typeof setTimeout> | undefined;
const listeners: ((s: MuteState) => void)[] = [];

function load(): MuteState {
  try {
    const s = JSON.parse(readFileSync(FILE(), "utf8")) as MuteState;
    return s.on ? s : { on: false };
  } catch {
    return { on: false };
  }
}

function save(next: MuteState) {
  state = next;
  try {
    writeFileSync(FILE(), JSON.stringify(state) + "\n");
  } catch (err) {
    process.stderr.write(`mute: couldn't save (${(err as Error).message})\n`);
  }
  arm();
  for (const fn of listeners) fn(state);
}

/** Unmute when a timed mute runs out (checked again whenever asked, in case the Mac slept through the time). */
function arm() {
  if (timer) clearTimeout(timer);
  timer = undefined;
  if (!state.on || !state.until) return;
  const ms = Math.min(Date.parse(state.until) - Date.now(), 2 ** 31 - 1);
  timer = setTimeout(() => isMuted(), Math.max(0, ms) + 50);
  timer.unref?.();
}
arm();

/** Told whenever it's muted or unmuted (including a timed mute running out). */
export const onMuteChange = (fn: (s: MuteState) => void) => listeners.push(fn);

export function isMuted(now = Date.now()): boolean {
  if (state.on && state.until && Date.parse(state.until) <= now) save({ on: false });
  return state.on;
}

export const muteState = (): MuteState => (isMuted(), { ...state });

/** The end of today, in the owner's time zone. */
function endOfDay(now = new Date()): Date {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", { timeZone: config.timezone, hour: "numeric", minute: "numeric", second: "numeric", hourCycle: "h23" })
      .formatToParts(now)
      .map((p) => [p.type, Number(p.value)]),
  ) as Record<string, number>;
  const left = ((23 - parts.hour) * 3600 + (59 - parts.minute) * 60 + (60 - parts.second)) * 1000;
  return new Date(now.getTime() - now.getMilliseconds() + left); // exactly midnight, so it can be recognised later
}

export type MuteFor = { minutes: number } | { until: Date } | "day" | "forever";

/** Mute: for some minutes, until a time, for the rest of the day, or until unmuted. */
export function mute(how: MuteFor = "forever"): string {
  const until =
    how === "forever" ? undefined
    : how === "day" ? endOfDay()
    : "minutes" in how ? new Date(Date.now() + how.minutes * 60_000)
    : how.until;
  if (until && until.getTime() <= Date.now()) return "That time has already passed.";
  save({ on: true, until: until?.toISOString() });
  return `Muted ${muteLabel()}.`;
}

export function unmute(): string {
  if (!state.on) return "I wasn't muted.";
  save({ on: false });
  return "Unmuted.";
}

/** "until 3:40 PM", "for the rest of the day", "until tomorrow 9:00 AM", "until you unmute". */
export function muteLabel(s = state): string {
  if (!s.until) return "until you unmute";
  const at = new Date(s.until);
  const day = (d: Date) => d.toLocaleDateString("en-US", { timeZone: config.timezone });
  const time = at.toLocaleTimeString("en-US", { timeZone: config.timezone, hour: "numeric", minute: "2-digit" });
  if (day(at) === day(new Date())) return `until ${time}`;
  if (at.getTime() === endOfDay().getTime()) return "for the rest of the day";
  return day(at) === day(new Date(Date.now() + 86_400_000)) ? `until tomorrow ${time}` : `until ${at.toLocaleString("en-US", { timeZone: config.timezone, weekday: "short", hour: "numeric", minute: "2-digit" })}`;
}

// ---------- By voice: "Genesis, mute" / "mute for an hour" / "unmute", without a model round trip ----------

const NUMBERS: Record<string, number> = { a: 1, an: 1, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, ten: 10, fifteen: 15, twenty: 20, thirty: 30, forty: 40, "forty-five": 45, ninety: 90 };

/**
 * A plain mute or unmute said to Genesis, or null (anything else, like "mute until my meeting ends", goes to the
 * model, which has the mute_genesis tool and the calendar).
 */
export function parseMute(said: string): { unmute: true } | { mute: MuteFor } | null {
  const t = said.trim().toLowerCase().replace(/^(?:hey\s+)?(?:genesis|jenesis)[,.!\s]*/, "").replace(/[.!,]+$/g, "").replace(/,/g, "").trim()
    .replace(/^(?:please|ok(?:ay)?|can you|could you)\s+/, "").replace(/\s+please$/, "");
  if (/^(?:un-?mute|unmute yourself|you can (?:talk|speak) (?:again|now)|stop being muted)(?: now)?$/.test(t)) return { unmute: true };
  const m = t.match(/^(?:mute(?: yourself)?|go (?:on )?mute|go silent)(?:\s+(.*))?$/);
  if (!m) return null;
  const rest = (m[1] ?? "").trim();
  if (!rest || /^(?:now|until i (?:unmute you|say so|say unmute)|until further notice)$/.test(rest)) return { mute: "forever" };
  if (/^(?:for (?:the )?rest of (?:the day|today)|for today|until tomorrow|for the day)$/.test(rest)) return { mute: "day" };
  if (/^for half an hour$/.test(rest)) return { mute: { minutes: 30 } };
  const n = rest.match(/^for (?:(\d+(?:\.\d+)?)|(a|an|one|two|three|four|five|six|ten|fifteen|twenty|thirty|forty|forty-five|ninety))\s*(minutes?|mins?|hours?|hrs?)$/);
  if (!n) return null;
  const count = n[1] ? Number(n[1]) : NUMBERS[n[2]];
  const minutes = /^h/.test(n[3]) ? count * 60 : count;
  return minutes > 0 && minutes <= 24 * 60 ? { mute: { minutes } } : null;
}
