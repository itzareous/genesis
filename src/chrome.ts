// The owner's own Google Chrome and its profiles (each with its own logins), for crew members that browse on the
// screen: they open pages in the profile picked for them, already signed in where the owner is.
//
// macOS's App Data protection can stop Genesis reading Chrome's own folder (EPERM on "Local State") unless Genesis has
// Full Disk Access. Opening Chrome in a profile doesn't need that file, so it never depends on it: the profile list is
// read when macOS allows and kept in data/chrome-profiles.json for when it doesn't.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { DATA, config } from "./config.js";

const LOCAL_STATE = join(homedir(), "Library/Application Support/Google/Chrome/Local State");
const CACHE = join(DATA, "chrome-profiles.json");
const CHROME_APP = "/Applications/Google Chrome.app";

export interface ChromeProfile { dir: string; name: string; account?: string }

/** Why the live list couldn't be read: "blocked" (macOS privacy), "missing" (no Chrome), or ok. */
export type ChromeAccess = "ok" | "blocked" | "missing";
let access: ChromeAccess = "ok";
export const chromeAccess = () => access;

export const BLOCKED_HELP =
  `macOS isn't letting Genesis read Chrome's list of profiles (its App Data protection). To fix it for good: System Settings → ` +
  `Privacy & Security → Full Disk Access → turn on Genesis (then quit and reopen Genesis).`;

/** Profiles from Chrome's Local State, written to the cache; or null if it can't be read. */
function readLive(): ChromeProfile[] | null {
  try {
    const cache = JSON.parse(readFileSync(LOCAL_STATE, "utf8"))?.profile?.info_cache ?? {};
    const list = Object.entries<any>(cache)
      .map(([dir, v]) => ({ dir, name: String(v?.name ?? dir), ...(v?.gaia_name ? { account: String(v.gaia_name) } : {}) }))
      .sort((a, b) => a.name.localeCompare(b.name));
    access = "ok";
    try {
      mkdirSync(DATA, { recursive: true });
      writeFileSync(CACHE, JSON.stringify({ at: new Date().toISOString(), profiles: list }, null, 2));
    } catch {}
    return list;
  } catch (err) {
    const code = (err as NodeJS.ErrnoException).code;
    access = code === "EPERM" || code === "EACCES" ? "blocked" : existsSync(CHROME_APP) ? "blocked" : "missing";
    if (access === "blocked" && code !== "EPERM" && code !== "EACCES") process.stderr.write(`chrome profiles: ${(err as Error).message}\n`);
    return null;
  }
}

function readCache(): ChromeProfile[] {
  try {
    return JSON.parse(readFileSync(CACHE, "utf8")).profiles ?? [];
  } catch {
    return [];
  }
}

/** Chrome's profiles: folder ("Profile 16") and the name Chrome shows ("Work"); the saved list when macOS blocks it. */
export function chromeProfiles(): ChromeProfile[] {
  return readLive() ?? readCache();
}

/** A profile by its folder or by the name Chrome shows (exact first, then the only one that contains it). */
export function findChromeProfile(want: string): ChromeProfile | undefined {
  const all = chromeProfiles();
  const w = want.trim().toLowerCase();
  const exact = all.find((p) => p.dir.toLowerCase() === w || p.name.toLowerCase() === w);
  if (exact) return exact;
  const near = all.filter((p) => p.name.toLowerCase().includes(w));
  return near.length === 1 ? near[0] : undefined;
}

export const chromeProfileName = (dir?: string) => (dir ? chromeProfiles().find((p) => p.dir === dir)?.name ?? dir : undefined);

/** Why no profile could be found, for the owner. */
export function noProfileHelp(want?: string): string {
  const all = chromeProfiles();
  if (all.length) return `${want ? `“${want}” isn't one of the Chrome profiles. ` : "Which Chrome profile? "}${config.owner}'s profiles: ${all.map((p) => p.name).join(", ")}.`;
  if (access === "missing") return "Google Chrome isn't installed in Applications.";
  return BLOCKED_HELP;
}

/**
 * Open a page in a new window of the owner's Chrome, in that profile (Chrome comes to the front). Chrome reads its own
 * profiles, so this works even when Genesis can't; it refuses only a folder Chrome's list shows doesn't exist (Chrome
 * would make a new, signed-out profile with that name).
 */
export async function openInChrome(dir: string, url: string): Promise<string> {
  if (!/^https?:\/\//i.test(url)) return "Only web addresses (https://…).";
  if (!/^(Default|Profile \d+|[\w .-]{1,60})$/.test(dir)) return `“${dir}” isn't a Chrome profile folder.`;
  const live = readLive();
  if (live && !live.some((p) => p.dir === dir)) return `Chrome has no profile “${dir}” any more. Ask ${config.owner} to pick one on your Crew card.`;
  if (!live && access === "missing") return "Google Chrome isn't installed in Applications.";
  try {
    await promisify(execFile)("open", ["-na", "Google Chrome", "--args", `--profile-directory=${dir}`, "--new-window", url], { timeout: 15_000 });
    return `Opened ${url} in Chrome (${chromeProfileName(dir)}). Give it a moment to load, then look.`;
  } catch (err) {
    return `Couldn't open Chrome: ${(err as Error).message.slice(0, 200)}`;
  }
}
