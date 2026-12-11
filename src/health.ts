import { appendFileSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA, TEST } from "./config.js";
import { tailLines } from "./util.js";

/**
 * Evidence for when something goes wrong, kept across restarts (the logs used to be wiped at every start):
 *   data/problems.jsonl  one line per thing worth knowing about, in plain words (newest last, capped)
 *   data/health.json     how things stand right now, rewritten every minute
 * The dashboard's Health page reads both. The app writes engine crashes to problems.jsonl too.
 */

const PROBLEMS = join(DATA, TEST ? "problems.test.jsonl" : "problems.jsonl");
const HEALTH = join(DATA, TEST ? "health.test.json" : "health.json");
const KEEP = 500;

export type Source = "genesis" | "employee" | "telegram" | "voice" | "usage" | "engine" | "systems";

export interface Problem {
  at: string;
  source: Source;
  summary: string;
  detail?: string;
  /** Something that was wrong is fine again (Telegram back, voice restarted). */
  resolved?: boolean;
}

/** Note something that went wrong (or came right again). */
export function problem(source: Source, summary: string, detail?: string, resolved = false) {
  const entry: Problem = { at: new Date().toISOString(), source, summary, ...(detail ? { detail: detail.slice(0, 2000) } : {}), ...(resolved ? { resolved } : {}) };
  try {
    appendFileSync(PROBLEMS, JSON.stringify(entry) + "\n");
    // Keep the file from growing forever: once it's well past the cap, keep the newest KEEP lines.
    const lines = tailLines(PROBLEMS, 2 * 1024 * 1024);
    if (lines.length > KEEP * 1.5) writeFileSync(PROBLEMS, lines.slice(-KEEP).join("\n") + "\n");
  } catch {
    // never let the evidence log break the thing it's recording
  }
  process.stderr.write(`[problem] ${source}: ${summary}${resolved ? " (resolved)" : ""}\n`);
}

export function recentProblems(limit = 50): Problem[] {
  return tailLines(PROBLEMS)
    .slice(-limit)
    .flatMap((l) => {
      try {
        return [JSON.parse(l) as Problem];
      } catch {
        return [];
      }
    });
}

/** How things stand now (merged into data/health.json; each part updates its own section). */
const state: Record<string, unknown> = existsSync(HEALTH)
  ? (() => {
      try {
        return JSON.parse(readFileSync(HEALTH, "utf8"));
      } catch {
        return {};
      }
    })()
  : {};

export function report(section: string, value: unknown) {
  state[section] = value;
  state.updatedAt = new Date().toISOString();
  try {
    writeFileSync(HEALTH, JSON.stringify(state, null, 2));
  } catch {
    // best effort
  }
}

/**
 * Something that's either working or not (Telegram reachable, say): notes the moment it breaks and the moment it
 * comes back, with how long it was down, instead of one line per failed attempt.
 */
export class Outage {
  private since?: number;
  private lastError = "";
  constructor(
    private source: Source,
    private what: string,
  ) {}

  failed(error: string) {
    this.lastError = error;
    if (this.since) return;
    this.since = Date.now();
    problem(this.source, `${this.what} isn't reachable`, error);
  }

  ok() {
    if (!this.since) return;
    const minutes = Math.max(1, Math.round((Date.now() - this.since) / 60_000));
    problem(this.source, `${this.what} is reachable again (down ${minutes} min)`, this.lastError, true);
    this.since = undefined;
  }

  get down() {
    return this.since;
  }
}
