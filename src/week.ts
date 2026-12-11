import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, paths } from "./config.js";
import { oneShot } from "./days.js";
import { dayOf, summaryPath } from "./tools/day.js";

/**
 * Sunday review: the week's day summaries, what was asked of Genesis, and what it learned, turned into one short
 * written review (data/weeks/<day>.md). Today isn't summarised yet, so the days are the six before it plus today's
 * conversations with Genesis.
 */

const instructions = (range: string) =>
  `You are ${config.name}, ${config.owner}'s personal assistant. Below is what you have on ${config.owner}'s week (${range}): ` +
  `end-of-day summaries (written from what the Mac's microphone heard, so some gaps and mishearings), what ${config.owner} ` +
  `asked you, and what you learned about them.\n\n` +
  `Write ${config.owner}'s weekly review in markdown, under 350 words, in plain words, using only these sections and skipping empty ones:\n` +
  `## The week in brief\n3 or 4 sentences.\n` +
  `## Wins\nWhat got done or went well.\n` +
  `## Still open\nCommitments and to-dos from the week that aren't clearly done, as a checkbox list (- [ ] ...), with who they're owed to.\n` +
  `## People\nWho came up, and anything owed to or expected from them.\n` +
  `## Patterns\nOne or two honest observations: where the time went, what kept coming up, late nights if they show.\n` +
  `## Next week\nThree suggested focuses, most important first.\n\n` +
  `Use only this material and don't invent anything. Speak to ${config.owner} as "you". Reply with the review only.`;

interface Turn {
  at: string;
  kind: string;
  channel?: string;
  prompt: string;
  reply: string;
}

/** The days of the week ending today, oldest first (YYYY-MM-DD). */
export function weekDays(today = dayOf(new Date())): string[] {
  const end = new Date(`${today}T12:00:00Z`);
  return Array.from({ length: 7 }, (_, i) => new Date(end.getTime() - (6 - i) * 86_400_000).toISOString().slice(0, 10));
}

const title = (day: string) =>
  new Date(`${day}T12:00:00`).toLocaleDateString("en-GB", { weekday: "long", day: "numeric", month: "long" });

/** Everything the review is written from; empty if there's nothing to go on. */
export function weekMaterial(today = dayOf(new Date())): string {
  const days = weekDays(today);
  const parts: string[] = [];

  const summaries = days.filter((d) => existsSync(summaryPath(d))).map((d) => readFileSync(summaryPath(d), "utf8").trim());
  if (summaries.length) parts.push(`# Day summaries\n\n${summaries.join("\n\n")}`);

  // What was asked of Genesis (chats, not briefings or alerts), one short line each.
  const turns: Turn[] = existsSync(paths.history)
    ? readFileSync(paths.history, "utf8").split("\n").filter(Boolean).flatMap((l) => {
        try {
          return [JSON.parse(l) as Turn];
        } catch {
          return [];
        }
      })
    : [];
  const asked = turns
    .filter((t) => t.kind === "chat" && days.includes(dayOf(new Date(t.at))))
    .map((t) => {
      const when = new Date(t.at).toLocaleString("en-GB", { timeZone: config.timezone, weekday: "short", hour: "2-digit", minute: "2-digit" });
      return `- ${when} (${t.channel ?? "voice"}): ${t.prompt.replace(/\s+/g, " ").slice(0, 140)} → ${t.reply.replace(/\s+/g, " ").slice(0, 120)}`;
    });
  if (asked.length) parts.push(`# Asked of ${config.name} (${asked.length})\n\n${asked.slice(-150).join("\n")}`);

  const learnedFile = join(DATA, "learned.json");
  const learned: { text: string; day: string }[] = existsSync(learnedFile) ? JSON.parse(readFileSync(learnedFile, "utf8")) : [];
  const fresh = learned.filter((f) => days.includes(f.day)).map((f) => `- ${f.text}`);
  if (fresh.length) parts.push(`# Learned this week\n\n${fresh.join("\n")}`);

  return parts.join("\n\n---\n\n");
}

/** Write this week's review and save it. null if there was nothing to review. */
export async function writeWeeklyReview(today = dayOf(new Date())): Promise<string | null> {
  const material = weekMaterial(today);
  if (!material) return null;
  const days = weekDays(today);
  const range = `${title(days[0])} to ${title(days[6])}`;
  const review = await oneShot(`${instructions(range)}\n\n---\n${material}`);
  mkdirSync(paths.weeks, { recursive: true });
  writeFileSync(join(paths.weeks, `${today}.md`), `# Week to ${title(today)}\n\n${review}\n`);
  return review;
}

/** The newest saved review, if any. */
export function latestReview(): { day: string; text: string } | null {
  if (!existsSync(paths.weeks)) return null;
  const day = readdirSync(paths.weeks).filter((f) => /^\d{4}-\d{2}-\d{2}\.md$/.test(f)).sort().pop()?.slice(0, 10);
  return day ? { day, text: readFileSync(join(paths.weeks, `${day}.md`), "utf8") } : null;
}
