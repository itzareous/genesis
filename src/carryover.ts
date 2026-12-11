import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, TEST } from "./config.js";
import { oneShot } from "./days.js";
import { recentHistory } from "./recent.js";
import { clockOf, dayOf } from "./tools/day.js";

/**
 * Genesis starts a fresh conversation each day (and after a long quiet spell) so the session doesn't grow forever
 * or carry stale facts. What's worth keeping goes across as a short note: open threads, promises, what the owner
 * is in the middle of. Not states (booked, sent, up, down): those get checked live (persona).
 */

const FILE = join(DATA, TEST ? "carryover.test.json" : "carryover.json");
const FRESH_HOURS = 36;

const instructions = () =>
  `You are ${config.name}, ${config.owner}'s assistant, about to start a fresh conversation. Below are your recent exchanges with ${config.owner} ` +
  `(times are local). Write a short carry-over note for yourself, under 150 words, as a few "- " bullets, covering only:\n` +
  `- threads still open (something ${config.owner} is in the middle of, a question left unanswered)\n` +
  `- promises: what you said you'd do or follow up on, and what ${config.owner} said they'd do, with when\n` +
  `- what ${config.owner} has been working on or worried about lately, in a line\n` +
  `Leave out anything finished, small talk, tests, and any current state (that something is booked, sent, waiting, running, up or down): ` +
  `that goes stale and gets checked live. If nothing is worth carrying over, reply with exactly: (nothing)`;

/** Summarise recent exchanges (since `sinceMs`, at most a day and 80 turns) into the carry-over note. */
export async function writeCarryOver(sinceMs = Date.now() - 24 * 3_600_000): Promise<string> {
  const since = Math.max(sinceMs, Date.now() - 24 * 3_600_000);
  const turns = recentHistory(400).filter((t) => Date.parse(t.at) >= since && t.kind !== "briefing").slice(-80);
  if (!turns.length) return "";
  const today = dayOf(new Date());
  const lines = turns.map((t) => {
    const when = `${dayOf(new Date(t.at)) === today ? "" : "yesterday "}${clockOf(t.at)}`;
    return `${when} ${t.kind === "alert" ? `[${t.prompt}]` : `${config.owner}: ${t.prompt.replace(/\s+/g, " ").slice(0, 300)}`}\n${config.name}: ${t.reply.replace(/\s+/g, " ").slice(0, 400)}`;
  });
  const note = (await oneShot(`${instructions()}\n\n---\n${lines.join("\n\n")}`, "claude-haiku-5-5")).trim();
  const text = /^\(nothing\)$/i.test(note) ? "" : note;
  writeFileSync(FILE, JSON.stringify({ at: new Date().toISOString(), text }, null, 2));
  return text;
}

/** The latest carry-over note, if it's recent. */
export function readCarryOver(): string {
  try {
    if (!existsSync(FILE)) return "";
    const { at, text } = JSON.parse(readFileSync(FILE, "utf8"));
    return Date.now() - Date.parse(at) < FRESH_HOURS * 3_600_000 ? String(text ?? "") : "";
  } catch {
    return "";
  }
}
