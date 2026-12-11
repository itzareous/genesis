import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { config, paths } from "./config.js";
import { dayOf } from "./tools/day.js";
import { readReminders, writeReminders, type Reminder } from "./tools/reminders.js";

/** Seconds since the last keyboard or mouse input: Genesis doesn't talk to an empty room. */
export function idleSeconds(): number {
  if (process.env.GENESIS_IDLE_SECONDS) return Number(process.env.GENESIS_IDLE_SECONDS); // tests: someone's at the Mac
  try {
    const out = execFileSync("ioreg", ["-c", "IOHIDSystem", "-d", "4"], { encoding: "utf8" });
    const m = out.match(/"HIDIdleTime" = (\d+)/);
    return m ? Number(m[1]) / 1e9 : 0;
  } catch {
    return 0;
  }
}

/** Reminders whose time has come; they're marked done as they're handed out. */
export function takeDueReminders(): Reminder[] {
  const list = readReminders();
  const due = list.filter((r) => !r.done && Date.parse(r.at) <= Date.now());
  if (!due.length) return [];
  for (const r of due) r.done = true;
  writeReminders(list);
  return due;
}

interface State {
  lastBriefing?: string; // YYYY-MM-DD
  lastReview?: string; // YYYY-MM-DD
}

const readState = (): State => {
  try {
    return existsSync(paths.proactive) ? JSON.parse(readFileSync(paths.proactive, "utf8")) : {};
  } catch {
    return {};
  }
};

export function markBriefed() {
  writeFileSync(paths.proactive, JSON.stringify({ ...readState(), lastBriefing: dayOf(new Date()) }, null, 2));
}

/** The daily briefing time has passed and today hasn't had one (start-up counts as one). */
export function briefingDue(): boolean {
  const time = config.briefing?.time;
  if (!time) return false;
  const now = new Date();
  const clock = now.toLocaleTimeString("en-GB", { timeZone: config.timezone, hour: "2-digit", minute: "2-digit" });
  return clock >= time && readState().lastBriefing !== dayOf(now);
}

/** The weekly review's day and time have come and this week hasn't had one. */
export function reviewDue(now = new Date()): boolean {
  const review = config.review;
  if (process.env.GENESIS_REVIEW_NOW === "1") return readState().lastReview !== dayOf(now); // tests
  if (!review) return false;
  const weekday = now.toLocaleDateString("en-GB", { timeZone: config.timezone, weekday: "long" });
  const clock = now.toLocaleTimeString("en-GB", { timeZone: config.timezone, hour: "2-digit", minute: "2-digit" });
  return weekday.toLowerCase() === review.day.toLowerCase() && clock >= review.time && readState().lastReview !== dayOf(now);
}

export function markReviewed() {
  writeFileSync(paths.proactive, JSON.stringify({ ...readState(), lastReview: dayOf(new Date()) }, null, 2));
}
