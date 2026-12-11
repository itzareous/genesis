import { paths } from "./config.js";
import { tailLines } from "./util.js";
import { clockOf, dayOf } from "./tools/day.js";

/** What Genesis has said lately (data/history.jsonl), so it doesn't repeat itself. */
export interface Said {
  at: string;
  kind: string;
  prompt: string;
  reply: string;
}

export function recentHistory(limit = 80): Said[] {
  // Only the end of the file: it's append-only and grows forever.
  return tailLines(paths.history)
    .slice(-limit)
    .flatMap((line) => {
      try {
        return [JSON.parse(line) as Said];
      } catch {
        return [];
      }
    });
}

/** When anything last happened between Genesis and the owner. */
export function lastActivity(): number | undefined {
  const last = recentHistory(1)[0];
  return last ? Date.parse(last.at) : undefined;
}

/** Start-up greetings and briefings from the last `hours`, oldest first. */
export function recentGreetings(hours = 24, max = 3): Said[] {
  const since = Date.now() - hours * 3_600_000;
  return recentHistory()
    .filter((s) => s.kind === "briefing" && Date.parse(s.at) >= since)
    .slice(-max);
}

/** A note for the model: the greetings it already gave, with when. */
export function greetingMemory(greetings: Said[]): string {
  if (!greetings.length) return "";
  const today = dayOf(new Date());
  const lines = greetings.map((g) => `${dayOf(new Date(g.at)) === today ? "today" : "yesterday"} ${clockOf(g.at)}: "${g.reply}"`);
  return `\n[What you said at recent start-ups. Don't repeat any of it unless it has changed meaningfully, and don't reuse the same opening:\n${lines.join("\n")}]`;
}

export const hoursSince = (ms: number | undefined) => (ms === undefined ? Infinity : (Date.now() - ms) / 3_600_000);

