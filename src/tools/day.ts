import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config, paths } from "../config.js";

/** One finished sentence the Mac heard, as the app writes it to data/days/YYYY-MM-DD.jsonl. */
export interface Heard {
  at: string;
  end?: string;
  text: string;
  to?: "genesis";
  /** Who said it, when the voiceprint could tell. */
  by?: "you" | "other";
}

/** A calendar date (YYYY-MM-DD) in Genesis's timezone. */
export function dayOf(date: Date): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone: config.timezone }).format(date);
}

/** "HH:MM" in Genesis's timezone. */
export function clockOf(iso: string): string {
  return new Date(iso).toLocaleTimeString("en-GB", { timeZone: config.timezone, hour: "2-digit", minute: "2-digit" });
}

export const transcriptPath = (day: string) => join(paths.days, `${day}.jsonl`);
export const summaryPath = (day: string) => join(paths.days, `${day}.md`);

export function readTranscript(day: string): Heard[] {
  if (!existsSync(transcriptPath(day))) return [];
  return readFileSync(transcriptPath(day), "utf8")
    .split("\n")
    .filter(Boolean)
    .flatMap((line) => {
      try {
        return [JSON.parse(line) as Heard];
      } catch {
        return [];
      }
    });
}

export const formatLine = (h: Heard) =>
  `${clockOf(h.at)}${h.by === "you" ? ` ${config.owner}:` : h.by === "other" ? " someone else:" : ""}${h.to ? " (to you)" : ""} ${h.text}`;

function resolveDay(when?: string): string {
  const w = (when ?? "today").trim().toLowerCase();
  if (w === "today") return dayOf(new Date());
  if (w === "yesterday") return dayOf(new Date(Date.now() - 86_400_000));
  return w;
}

const words = (s: string) =>
  s.toLowerCase().replace(/[^\p{L}\p{N}\s']/gu, " ").split(/\s+/).filter((w) => w.length > 2).map((w) => w.replace(/(?:'s|s)$/, ""));

export const recallTool = tool(
  "recall",
  "Search what was said around the owner today (the Mac keeps a running transcript of everything it hears, " +
    "including conversations not addressed to you, and sometimes TV or video audio). Lines say who spoke when the owner's " +
    "voiceprint could tell (the owner's name, or 'someone else'). Use it for questions like " +
    "'earlier when I was talking about X, what did I say?'. Lines marked (to you) were said to you. " +
    "For past days only the end-of-day summary remains, and this returns it.",
  {
    query: z.string().optional().describe("Keywords to look for, e.g. 'pricing launch'. Omit to get everything in the time window."),
    day: z.string().optional().describe("'today' (default), 'yesterday' or YYYY-MM-DD."),
    from: z.string().optional().describe("Start time HH:MM (24h, local), e.g. '09:00'."),
    to: z.string().optional().describe("End time HH:MM (24h, local), e.g. '12:30'."),
  },
  async ({ query, day, from, to }) => {
    const date = resolveDay(day);
    const heard = readTranscript(date);
    if (!heard.length) {
      const summary = existsSync(summaryPath(date)) ? readFileSync(summaryPath(date), "utf8") : "";
      const text = summary
        ? `The transcript for ${date} has been summarised and deleted. Summary:\n\n${summary}`
        : `Nothing was heard on ${date}.`;
      return { content: [{ type: "text" as const, text }] };
    }

    const inWindow = heard
      .map((h, i) => ({ h, i }))
      .filter(({ h }) => (!from || clockOf(h.at) >= from) && (!to || clockOf(h.at) <= to));

    let picked: number[];
    if (query) {
      const want = new Set(words(query));
      const scored = inWindow
        .map(({ h, i }) => ({ i, score: words(h.text).filter((w) => want.has(w)).length }))
        .filter((x) => x.score > 0)
        .sort((a, b) => b.score - a.score)
        .slice(0, 15);
      // Each hit with a line of context either side, back in time order.
      picked = [...new Set(scored.flatMap(({ i }) => [i - 1, i, i + 1]))]
        .filter((i) => i >= 0 && i < heard.length)
        .sort((a, b) => a - b);
    } else {
      picked = inWindow.map(({ i }) => i).slice(-80);
    }

    const lines: string[] = [];
    let last = -2;
    for (const i of picked) {
      if (i !== last + 1 && lines.length) lines.push("…");
      lines.push(formatLine(heard[i]));
      last = i;
    }
    const header = `${date}: ${heard.length} lines heard${from || to ? `, window ${from ?? "start"}–${to ?? "now"}` : ""}.`;
    const body = lines.length ? lines.join("\n") : query ? `No lines mention "${query}".` : "Nothing in that window.";
    return { content: [{ type: "text" as const, text: `${header}\n${body}` }] };
  },
);
