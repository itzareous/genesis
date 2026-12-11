import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, TEST } from "./config.js";

/**
 * The Claude plan's usage, from the rate_limit_event messages every session streams (Genesis, employees, the inbox
 * check). Genesis shares one allowance with everything else the owner does with Claude, so it watches it:
 *   - from `employeesPauseAt` % of any window, employees wait (Genesis itself keeps going)
 *   - from `lighterAt` %, Genesis thinks with a lighter model until the window resets
 *   - at `warnAt` %, the owner hears about it once per window
 * Saved in data/usage.json for the dashboard.
 */

const FILE = join(DATA, TEST ? "usage.test.json" : "usage.json");

export interface UsageWindow {
  utilization: number; // 0–1
  resetsAt?: number; // unix seconds
  status?: string; // allowed | allowed_warning | rejected
}

export interface Usage {
  updatedAt: string;
  windows: Record<string, UsageWindow>; // five_hour, seven_day, seven_day_opus…
  /** A request was refused for the limit: nothing goes through until then (unix seconds). */
  limitedUntil?: number;
  /** Windows already warned about, by "<window>@<resetsAt>". */
  warned?: string[];
}

interface UsageConfig {
  warnAt?: number;
  /** From here the crew works one at a time (several at once below it). */
  crewOneAtATimeAt?: number;
  employeesPauseAt?: number;
  lighterAt?: number;
  lighterModel?: string;
}
export const usageConfig = (): Required<UsageConfig> => ({
  warnAt: 80,
  crewOneAtATimeAt: 60,
  employeesPauseAt: 80,
  lighterAt: 90,
  lighterModel: "claude-sonnet-5-5",
  ...((config as unknown as { usage?: UsageConfig }).usage ?? {}),
});

export function readUsage(): Usage {
  try {
    return existsSync(FILE) ? JSON.parse(readFileSync(FILE, "utf8")) : { updatedAt: "", windows: {} };
  } catch {
    return { updatedAt: "", windows: {} };
  }
}

function save(u: Usage) {
  writeFileSync(FILE, JSON.stringify(u, null, 2));
}

type Listener = (u: Usage) => void;
const listeners: Listener[] = [];
/** The engine listens: warn the owner, switch models, tell the dashboard. */
export const onUsage = (fn: Listener) => listeners.push(fn);

/** A rate_limit_event's info (the SDK's SDKRateLimitInfo; unifiedWindows isn't in its types yet). */
export function noteRateLimit(info: any) {
  if (!info) return;
  const u = readUsage();
  const now = Date.now() / 1000;
  // Windows that have reset since we last heard are back to zero.
  for (const [k, w] of Object.entries(u.windows)) if (w.resetsAt && w.resetsAt < now) delete u.windows[k];
  const unified = info.unifiedWindows as Record<string, { utilization?: number; resetsAt?: number; status?: string }> | undefined;
  for (const [k, w] of Object.entries(unified ?? {})) {
    if (typeof w?.utilization === "number") u.windows[k] = { utilization: w.utilization, resetsAt: w.resetsAt, status: w.status };
  }
  if (info.rateLimitType && typeof info.utilization === "number") {
    u.windows[info.rateLimitType] = { utilization: info.utilization, resetsAt: info.resetsAt, status: info.status };
  }
  // Refused: limited until the window resets. Allowed again (a request just went through): not limited any more.
  if (info.status === "rejected") u.limitedUntil = info.resetsAt ?? now + 3600;
  else if (info.status) delete u.limitedUntil;
  u.updatedAt = new Date().toISOString();
  save(u);
  listeners.forEach((fn) => fn(u));
}

/** A turn failed for the usage limit (the error text, possibly with a reset time we can't parse): limited for now. */
export function noteLimited() {
  const u = readUsage();
  const resets = Object.values(u.windows).map((w) => w.resetsAt ?? 0).filter((t) => t > Date.now() / 1000);
  u.limitedUntil = resets.length ? Math.min(...resets) : Math.round(Date.now() / 1000) + 3600;
  u.updatedAt = new Date().toISOString();
  save(u);
  listeners.forEach((fn) => fn(u));
}

/** The busiest window right now: { name, percent, resetsAt }. */
export function busiest(u = readUsage()): { name: string; percent: number; resetsAt?: number } | undefined {
  const now = Date.now() / 1000;
  return Object.entries(u.windows)
    .filter(([, w]) => !w.resetsAt || w.resetsAt > now)
    .map(([name, w]) => ({ name, percent: Math.round(w.utilization * 100), resetsAt: w.resetsAt }))
    .sort((a, b) => b.percent - a.percent)[0];
}

export const isLimited = (u = readUsage()) => Boolean(u.limitedUntil && u.limitedUntil > Date.now() / 1000);

/** Words for a window: "5-hour", "weekly", "weekly Opus". */
export const windowName = (name: string) =>
  ({ five_hour: "5-hour", seven_day: "weekly", seven_day_opus: "weekly Opus", seven_day_sonnet: "weekly Sonnet" })[name] ?? name.replace(/_/g, " ");

/** "3am", or "Thursday 9pm" if it's not today. */
export function resetTime(unix?: number): string {
  if (!unix) return "later";
  const d = new Date(unix * 1000);
  const sameDay = d.toLocaleDateString("en-GB", { timeZone: config.timezone }) === new Date().toLocaleDateString("en-GB", { timeZone: config.timezone });
  const time = d.toLocaleTimeString("en-GB", { timeZone: config.timezone, hour: "numeric", minute: "2-digit", hour12: true }).replace(":00", "").replace(" ", "");
  return sameDay ? time : `${d.toLocaleDateString("en-GB", { timeZone: config.timezone, weekday: "long" })} ${time}`;
}

/** Why employees should wait now (usage), or null. */
export function employeesShouldWait(u = readUsage()): string | null {
  const top = busiest(u);
  if (isLimited(u)) return `Paused: the Claude usage limit is reached until ${resetTime(u.limitedUntil)}.`;
  if (top && top.percent >= usageConfig().employeesPauseAt) {
    return `Paused to save your Claude usage for Genesis: the ${windowName(top.name)} allowance is at ${top.percent}% (resets ${resetTime(top.resetsAt)}).`;
  }
  return null;
}

/** The model Genesis should think with now: its usual one, or the lighter one when usage is high. */
export function modelFor(usual: string, u = readUsage()): string {
  const top = busiest(u);
  return top && top.percent >= usageConfig().lighterAt ? usageConfig().lighterModel : usual;
}

/** The first window past the warning line that hasn't been warned about yet; marks it warned. */
export function takeWarning(u = readUsage()): { name: string; percent: number; resetsAt?: number } | undefined {
  const top = busiest(u);
  if (!top || top.percent < usageConfig().warnAt) return undefined;
  const key = `${top.name}@${top.resetsAt ?? ""}`;
  if (u.warned?.includes(key)) return undefined;
  u.warned = [...(u.warned ?? []), key].slice(-20);
  save(u);
  return top;
}
