// Follow-ups: Genesis's promises to come back ("I'll let you know when Claude Code is done", "…when the site is back").
// Each says what to watch, how often to look, and what to tell the owner. A background loop (core.ts) checks the due
// ones; when one is met, times out or can't be checked any more, Genesis is woken with the result and tells the owner
// (out loud at the Mac, Telegram when they're away). Kept in data/followups.json, so they survive a restart.
// Every check only reads: a window's text, a crew run's status, a web address, or (approved by the owner when it was
// set) one command.
import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { promisify } from "node:util";
import { askApp } from "./bridge.js";
import { DATA } from "./config.js";
import { listRuns, type Run } from "./employees.js";

export type Watch =
  /** A Claude Code session in a Terminal window: done when it stops working (or asks for something). */
  | { kind: "claude_code"; window: string; app?: string }
  /** A crew run (by id), or the next run of a crew member: done when it ends. */
  | { kind: "crew"; runId?: string; member?: string }
  /** A web address: up (answers), down, contains or loses some text. */
  | { kind: "url"; url: string; until: "up" | "down" | "contains" | "gone"; text?: string }
  /** A shell command, approved when set: until it succeeds, its output contains some text, or its output changes. */
  | { kind: "command"; command: string; until: "succeeds" | "contains" | "changes"; text?: string }
  /** Nothing to watch from here: at the time, Genesis checks with its own tools. */
  | { kind: "check_back" };

export type FollowUpStatus = "watching" | "telling" | "done" | "timed out" | "failed" | "cancelled";

export interface FollowUp {
  id: string;
  /** What Genesis told the owner it would do: "let you know when the build finishes". */
  promise: string;
  /** What to tell them when it's met (Genesis words it then, with what it found). */
  tell: string;
  watch: Watch;
  everySeconds: number;
  createdAt: string;
  /** Give up (and say so) after this. */
  deadline: string;
  nextAt: string;
  status: FollowUpStatus;
  checks: number;
  /** Consecutive checks that couldn't be made (window gone, app not answering, network): 3 and it fails. */
  misses: number;
  /** Seen working at least once (Claude Code, a crew run): an idle look after that means it finished. */
  sawWorking?: boolean;
  /** Idle looks in a row (Claude Code): two, so a pause between steps doesn't count as finished. */
  idleStreak?: number;
  /** For until "changes": the first output. */
  baseline?: string;
  last?: { at: string; state: string; detail?: string };
  /** What happened, for Genesis to tell (and for the dashboard). */
  outcome?: string;
  /** Where it was promised: the phone or the Mac. */
  from: "telegram" | "mac";
  endedAt?: string;
}

const FILE = join(DATA, "followups.json");
const run = promisify(execFile);

export function readFollowUps(): FollowUp[] {
  try {
    return existsSync(FILE) ? JSON.parse(readFileSync(FILE, "utf8")) : [];
  } catch {
    return [];
  }
}

/** Ended ones are kept two days (the dashboard shows them), then dropped. */
function writeFollowUps(list: FollowUp[]) {
  const cutoff = Date.now() - 2 * 86_400_000;
  writeFileSync(FILE, JSON.stringify(list.filter((f) => !f.endedAt || Date.parse(f.endedAt) > cutoff), null, 2));
  listeners.forEach((fn) => fn());
}

const listeners: (() => void)[] = [];
/** The dashboard reloads its list when one changes. */
export const onFollowUpsChange = (fn: () => void) => listeners.push(fn);

/** How often each kind is looked at by default, and the quickest allowed (seconds). */
const EVERY: Record<Watch["kind"], [number, number]> = {
  claude_code: [45, 20], crew: [60, 30], url: [120, 30], command: [120, 30], check_back: [600, 120],
};

export function describeWatch(w: Watch): string {
  switch (w.kind) {
    case "claude_code": return `Claude Code in ${w.app ?? "Terminal"} “${w.window}”`;
    case "crew": return w.runId ? `crew run ${w.runId}` : `${w.member}'s next crew run`;
    case "url": return `${w.url} (until ${w.until}${w.text ? ` “${w.text}”` : ""})`;
    case "command": return `\`${w.command}\` (until it ${w.until === "succeeds" ? "succeeds" : w.until === "changes" ? "changes" : `shows “${w.text}”`})`;
    case "check_back": return "a look with my own tools";
  }
}

export function addFollowUp(input: { promise: string; tell: string; watch: Watch; everyMinutes?: number; forMinutes?: number; firstInMinutes?: number; from: "telegram" | "mac" }): FollowUp {
  const [usual, quickest] = EVERY[input.watch.kind];
  const every = Math.max(quickest, Math.round((input.everyMinutes ?? usual / 60) * 60));
  const now = Date.now();
  const forMin = Math.min(Math.max(input.forMinutes ?? (input.watch.kind === "check_back" ? 30 : 180), 1), 7 * 24 * 60);
  const first = input.firstInMinutes !== undefined ? Math.max(0, input.firstInMinutes) * 60_000 : input.watch.kind === "check_back" ? forMin * 60_000 : every * 1000;
  const f: FollowUp = {
    id: randomUUID().slice(0, 8), promise: input.promise.trim(), tell: input.tell.trim(), watch: input.watch, everySeconds: every,
    createdAt: new Date(now).toISOString(),
    // A check-back happens once, at its time; the deadline is a little after it.
    deadline: new Date(now + (input.watch.kind === "check_back" ? first + 10 * 60_000 : forMin * 60_000)).toISOString(),
    nextAt: new Date(now + first).toISOString(), status: "watching", checks: 0, misses: 0, from: input.from,
  };
  writeFollowUps([...readFollowUps(), f]);
  return f;
}

export function cancelFollowUps(match: string): FollowUp[] {
  const list = readFollowUps();
  const m = match.trim().toLowerCase();
  const hit = list.filter((f) => (f.status === "watching" || f.status === "telling")
    && (f.id === match.trim() || m === "all" || f.promise.toLowerCase().includes(m) || describeWatch(f.watch).toLowerCase().includes(m)));
  const at = new Date().toISOString();
  for (const f of hit) Object.assign(f, { status: "cancelled", endedAt: at, outcome: "Cancelled." });
  if (hit.length) writeFollowUps(list);
  return hit;
}

export const activeFollowUps = () => readFollowUps().filter((f) => f.status === "watching" || f.status === "telling");

// ---------- One look ----------

type Look = { met: boolean; state: string; detail?: string; miss?: string; needsYou?: boolean };

/** Claude Code is working while its status line offers "esc to interrupt"; it needs the owner when it asks to go ahead. */
export function claudeState(text: string): "working" | "needs you" | "idle" {
  // Only the bottom of the window (its status line, a question box): the conversation above may quote these words.
  const lines = text.split("\n").filter((l) => l.trim());
  const status = lines.slice(-6).join("\n");
  if (/esc to interrupt/i.test(status)) return "working";
  if (/Do you want to (proceed|make this edit|create|run|allow)|❯\s*1\.\s*Yes|Would you like to proceed|\(y\/n\)/i.test(lines.slice(-25).join("\n"))) return "needs you";
  return "idle";
}

const ENDED: Run["status"][] = ["done", "failed", "interrupted", "over_budget"];

async function look(f: FollowUp): Promise<Look> {
  const w = f.watch;
  switch (w.kind) {
    case "claude_code": {
      let text: string;
      try {
        const r = await askApp({ t: "text", app: w.app ?? "Terminal", window: w.window, quiet: true }, 15_000);
        text = String(r.text ?? "");
      } catch (err) {
        return { met: false, state: "unreadable", miss: (err as Error).message };
      }
      const state = claudeState(text);
      const detail = text.slice(-1500);
      if (state === "working") return { met: false, state, detail };
      if (state === "needs you") return { met: true, state, detail, needsYou: true };
      // Idle: finished, once it's been seen working (or has stayed idle a few looks: it may have been quick).
      const streak = (f.idleStreak ?? 0) + 1;
      return { met: (f.sawWorking && streak >= 2) || streak >= 3, state, detail };
    }
    case "crew": {
      const runs = listRuns(undefined, 300);
      const r = w.runId
        ? runs.find((x) => x.id === w.runId)
        : runs.filter((x) => (x.employee.toLowerCase() === (w.member ?? "").toLowerCase() || x.employeeId === w.member) && x.queuedAt >= new Date(Date.parse(f.createdAt) - 120_000).toISOString()).at(-1);
      if (!r) return w.runId ? { met: false, state: "not found", miss: `No crew run ${w.runId}.` } : { met: false, state: "not started yet" };
      const detail = [r.summary, r.report?.slice(0, 1500)].filter(Boolean).join("\n");
      if (r.status === "needs_approval") return { met: true, state: `${r.employee}: needs your yes`, detail, needsYou: true };
      return { met: ENDED.includes(r.status), state: `${r.employee}: ${r.status}`, detail };
    }
    case "url": {
      let status = 0;
      let body = "";
      let error = "";
      try {
        const res = await fetch(w.url, { redirect: "follow", signal: AbortSignal.timeout(20_000), headers: { "User-Agent": "Mozilla/5.0 (Macintosh) Genesis follow-up" } });
        status = res.status;
        if (w.until === "contains" || w.until === "gone") body = (await res.text()).slice(0, 2_000_000);
      } catch (err) {
        error = (err as Error).message;
      }
      const up = !error && status > 0 && status < 400;
      const has = !!w.text && body.toLowerCase().includes(w.text.toLowerCase());
      const state = error ? `unreachable (${error})` : `HTTP ${status}`;
      const met = w.until === "up" ? up : w.until === "down" ? !up : w.until === "contains" ? up && has : up && !has;
      return { met, state };
    }
    case "command": {
      let out = "";
      let ok = false;
      try {
        const r = await run("/bin/zsh", ["-lc", w.command], { timeout: 60_000, maxBuffer: 4 * 1024 * 1024 });
        out = `${r.stdout}${r.stderr}`;
        ok = true;
      } catch (err: any) {
        out = `${err.stdout ?? ""}${err.stderr ?? ""}${err.killed ? "\n(timed out after 60s)" : ""}`;
      }
      const detail = out.trim().slice(-1500);
      if (w.until === "succeeds") return { met: ok, state: ok ? "succeeded" : "not yet (it failed)", detail };
      if (w.until === "contains") return { met: !!w.text && out.toLowerCase().includes(w.text.toLowerCase()), state: "ran", detail };
      if (f.baseline === undefined) return { met: false, state: "first look", detail };
      return { met: out.trim() !== f.baseline, state: out.trim() === f.baseline ? "unchanged" : "changed", detail };
    }
    case "check_back":
      return { met: true, state: "time to check" };
  }
}

/**
 * Look at every follow-up that's due. Ones that are met, time out or fail are marked "telling", with their outcome,
 * and handed to `tell` (Genesis says it); `tell` resolves false when it can't reach the owner yet (kept for later).
 */
let busy = false;
export async function checkFollowUps(tell: (f: FollowUp) => Promise<boolean>, log: (line: string) => void = () => {}) {
  if (busy) return;
  busy = true;
  try {
    const now = Date.now();
    for (const due of readFollowUps().filter((f) => f.status === "watching" && Date.parse(f.nextAt) <= now)) {
      const l = await look(due).catch((err): Look => ({ met: false, state: "error", miss: (err as Error).message }));
      // Read again: the owner may have cancelled it while we looked.
      const list = readFollowUps();
      const f = list.find((x) => x.id === due.id);
      if (!f || f.status !== "watching") continue;
      const at = new Date().toISOString();
      f.checks++;
      f.last = { at, state: l.state, detail: l.detail };
      f.misses = l.miss ? f.misses + 1 : 0;
      if (l.state === "working" || /: (running|queued)$/.test(l.state)) f.sawWorking = true;
      f.idleStreak = l.state === "idle" ? (f.idleStreak ?? 0) + 1 : 0;
      if (f.watch.kind === "command" && f.watch.until === "changes" && f.baseline === undefined) f.baseline = (l.detail ?? "").trim();
      if (l.met) {
        f.status = "telling";
        f.outcome = l.needsYou ? `It needs you: ${l.state}.` : `Done: ${l.state}.`;
      } else if (f.misses >= 3) {
        f.status = "telling";
        f.outcome = `Couldn't check any more: ${l.miss}`;
      } else if (Date.parse(f.deadline) <= Date.now()) {
        f.status = "telling";
        f.outcome = `Not done by the time limit (last seen: ${l.state}).`;
      } else {
        f.nextAt = new Date(Date.now() + f.everySeconds * 1000).toISOString();
      }
      writeFollowUps(list);
      if (f.status === "telling") log(`follow-up ${f.id} (${f.promise.slice(0, 50)}): ${f.outcome}`);
    }
    // Tell what's ready, one at a time (it waits for a quiet moment); kept if the owner can't be reached yet.
    for (const f of readFollowUps().filter((x) => x.status === "telling")) {
      if (!(await tell(f).catch(() => false))) continue;
      const list = readFollowUps();
      const x = list.find((y) => y.id === f.id);
      if (!x || x.status !== "telling") continue;
      x.status = /^Done|^It needs/.test(x.outcome ?? "") ? "done" : /^Not done/.test(x.outcome ?? "") ? "timed out" : "failed";
      x.endedAt = new Date().toISOString();
      writeFollowUps(list);
    }
  } finally {
    busy = false;
  }
}

/** The note that wakes Genesis to keep its promise. */
export function followUpNote(f: FollowUp, owner: string): string {
  const mins = Math.round((Date.now() - Date.parse(f.createdAt)) / 60_000);
  const lines = [
    `[follow-up ${f.id}: ${mins} minutes ago you promised ${owner}: “${f.promise}”. You were watching ${describeWatch(f.watch)}.`,
    f.watch.kind === "check_back"
      ? `It's time: check it now with your tools, then tell ${owner} what you found (${f.tell}). If it still isn't done, say so in a line and set another follow_up if it's worth waiting for.`
      : `${f.outcome} Tell ${owner} now: ${f.tell}. Say what happened in a sentence or two, from what you saw below; if it needs them, say what it's waiting for. If it timed out or couldn't be checked, say so plainly and offer to look.`,
    f.last?.detail ? `What it showed last:\n${f.last.detail}` : "",
    `]`,
  ];
  return lines.filter(Boolean).join("\n");
}
