import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, paths } from "./config.js";
import { oneShot } from "./days.js";

/**
 * Long-term memory that grows by itself: after each day is summarised, keep the facts worth knowing for good
 * (people and who they are, projects, preferences, routines, ongoing commitments) and retire ones that are now wrong.
 * Facts learned this way are also listed in data/learned.json, so the dashboard can mark them.
 */

const LEARNED = join(DATA, "learned.json");

export interface Learned {
  added: string[];
  retired: string[];
}

const readFacts = () => (existsSync(paths.memory) ? readFileSync(paths.memory, "utf8").split("\n").filter((l) => l.trim()) : []);

function prompt(day: string, summary: string, facts: string[]) {
  return (
    `You keep ${config.owner}'s long-term memory for ${config.name}, their assistant. Below are the facts you already ` +
    `keep, numbered, and the summary of ${day}.\n\n` +
    `Decide what from that day is worth knowing for good, and what it shows is no longer true.\n` +
    `Keep only durable facts: people in ${config.owner}'s life and work and who they are (role, company, relationship), ` +
    `projects and their status, preferences and dislikes, routines, and commitments with a date. Not one-off events, ` +
    `not what was on TV or in a video, not guesses: if the summary says something is unclear, leave it out. ` +
    `Each fact is one short standalone sentence with names, e.g. "Maya is an investor contact at Northwind; she's expecting the pitch deck."\n` +
    `Don't repeat or rephrase a fact already kept. If a kept fact is now wrong or superseded, retire it (and add the new version). ` +
    `At most 6 new facts. It's fine to change nothing.\n\n` +
    `Reply with JSON only, exactly: {"add": ["..."], "retire": [numbers]}\n\n` +
    `Facts kept now:\n${facts.length ? facts.map((f, i) => `${i + 1}. ${f.replace(/^-\s*/, "")}`).join("\n") : "(none)"}\n\n` +
    `Summary of ${day}:\n${summary}`
  );
}

/** Work out what to learn from a day; `apply: false` just reports it (for testing). */
export async function learnFromDay(day: string, summary: string, { apply = true } = {}): Promise<Learned> {
  const facts = readFacts();
  const reply = await oneShot(prompt(day, summary, facts));
  const json = reply.match(/\{[\s\S]*\}/)?.[0];
  if (!json) throw new Error("no JSON in the reply");
  const parsed = JSON.parse(json) as { add?: unknown[]; retire?: unknown[] };
  const added = (parsed.add ?? []).map((f) => String(f).replace(/\s+/g, " ").trim()).filter((f) => f.length > 8).slice(0, 6);
  const retireIdx = new Set((parsed.retire ?? []).map(Number).filter((n) => n >= 1 && n <= facts.length));
  const retired = facts.filter((_, i) => retireIdx.has(i + 1)).map((f) => f.replace(/^-\s*/, ""));
  if (!apply) return { added, retired };

  const kept = facts.filter((_, i) => !retireIdx.has(i + 1));
  const fresh = added.filter((f) => !kept.some((k) => k.toLowerCase().includes(f.toLowerCase().slice(0, 40))));
  writeFileSync(paths.memory, [...kept, ...fresh.map((f) => `- ${f} (${day})`)].join("\n") + "\n");

  const log: { text: string; day: string }[] = existsSync(LEARNED) ? JSON.parse(readFileSync(LEARNED, "utf8")) : [];
  writeFileSync(LEARNED, JSON.stringify([...log, ...fresh.map((text) => ({ text, day }))].slice(-300), null, 2));
  return { added: fresh, retired };
}
