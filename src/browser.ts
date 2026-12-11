import { execFile, spawn, type ChildProcess } from "node:child_process";
import { mkdirSync, readdirSync } from "node:fs";
import { homedir } from "node:os";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { promisify } from "node:util";
import { config, DATA } from "./config.js";
import type { Action } from "./crewPolicy.js";

/**
 * Each crew member's own web browser, in the background: Playwright's Chromium, headless, with a profile of its own
 * (data/employees/<id>/browser) kept between runs, separate from the owner's browsing. It runs through Playwright's MCP
 * server (@playwright/mcp), started for the run and gone with it. "Show browser" opens the same profile visibly so the
 * owner can sign it into a site once; the member is then signed in there too.
 *
 * The browser itself is downloaded once, on first use: the invisible one (~100 MB) for members, the visible one
 * (~150 MB more) only when someone presses Show browser.
 */

const run = promisify(execFile);
const require = createRequire(import.meta.url);
const pkgDir = (name: string) => dirname(require.resolve(`${name}/package.json`));
const MCP_CLI = () => join(pkgDir("@playwright/mcp"), "cli.js");
const PLAYWRIGHT_CLI = () => join(pkgDir("playwright-core"), "cli.js");

export const BROWSER_SERVER = "browser";
const T = (name: string) => `mcp__${BROWSER_SERVER}__${name}`;

/** Looking and moving around: allowed for a member with its own browser (it runs without the gate). */
export const BROWSER_READ = [
  "browser_navigate", "browser_navigate_back", "browser_snapshot", "browser_take_screenshot", "browser_wait_for", "browser_find",
  "browser_tabs", "browser_hover", "browser_resize", "browser_close", "browser_console_messages", "browser_handle_dialog",
].map(T);
/** Doing things on a page: through the gate, which looks at what's being clicked or typed (see browserAction). */
export const BROWSER_ACT = ["browser_click", "browser_type", "browser_fill_form", "browser_select_option", "browser_press_key"].map(T);
/** Never: running code in the page, or handing it files from the Mac. */
const BROWSER_NEVER = new Set(["browser_evaluate", "browser_run_code_unsafe", "browser_file_upload", "browser_drop", "browser_drag"].map(T));

export const isBrowserTool = (toolName: string) => toolName.startsWith(`mcp__${BROWSER_SERVER}__`);

export const profileDir = (memberId: string) => join(DATA, "employees", memberId, "browser");

/** The MCP server for one run: headless, the member's own profile. */
export function browserServer(memberId: string) {
  const profile = profileDir(memberId);
  mkdirSync(profile, { recursive: true });
  return {
    type: "stdio" as const,
    command: process.execPath, // the engine's own Node (bundled in the download)
    args: [MCP_CLI(), "--browser", "chromium", "--headless", "--user-data-dir", profile, "--output-dir", join(profile, "..", "browser-files")],
  };
}

/**
 * What a click or typing on a page amounts to, from the element's name and what's typed: paying, deleting, sending or
 * booking (then the owner's crew policy applies), anything else is just using the site ("browse").
 */
export function browserAction(toolName: string, input: Record<string, unknown>): Action | "browse" | "never" {
  if (BROWSER_NEVER.has(toolName)) return "never";
  const fields = Array.isArray(input.fields) ? (input.fields as Record<string, unknown>[]).map((f) => `${f.name ?? ""} ${f.type ?? ""}`).join(" ") : "";
  const element = String(input.element ?? "").toLowerCase();
  // Pressing Enter in a search or filter box is just searching; in any other box it submits a form (like sending).
  const submits = Boolean(input.submit) && !/\b(search|find|filter|look ?up|query|address|url|go to)\b/.test(element);
  const words = [element, submits ? "submit" : "", fields, Array.isArray(input.values) ? input.values.join(" ") : ""]
    .map((x) => String(x ?? "")).join(" ").toLowerCase();
  if (/\b(pay|payment|buy|purchase|checkout|check out|place (the |your )?order|order now|add (a )?card|card number|cvc|cvv|subscribe|donate|upgrade plan)\b/.test(words)) return "pay";
  if (/\b(delete|remove|trash|erase|close (my |your )?account|cancel (my |your )?(subscription|account|order|booking))\b/.test(words)) return "delete";
  if (/\b(book|reserve|confirm (the |your )?(booking|reservation|appointment))\b/.test(words)) return "book";
  if (/\b(send|post|publish|reply|tweet|comment|share|submit|sign up|register|apply)\b/.test(words)) return "send";
  return "browse";
}

/** Whether Playwright's browser of this kind is downloaded (its cache, or PLAYWRIGHT_BROWSERS_PATH). */
function downloaded(prefix: string): boolean {
  const cache = process.env.PLAYWRIGHT_BROWSERS_PATH ?? join(homedir(), "Library/Caches/ms-playwright");
  try {
    return readdirSync(cache).some((d) => d.startsWith(prefix));
  } catch {
    return false;
  }
}

let installing: Promise<void> | undefined;
/** The invisible browser, downloaded once (the first browsing run waits for it). */
export function ensureBrowser(visible = false): Promise<void> {
  if (downloaded(visible ? "chromium-" : "chromium_headless_shell-")) return Promise.resolve();
  installing ??= run(process.execPath, [PLAYWRIGHT_CLI(), "install", ...(visible ? [] : ["--only-shell"]), "chromium"], { timeout: 20 * 60_000 })
    .then(() => undefined)
    .finally(() => (installing = undefined));
  return installing;
}

/** Visible windows opened with Show browser, by member. */
const shown = new Map<string, ChildProcess>();
export const browserShown = (memberId: string) => shown.has(memberId);

/** Show browser: the member's own profile, visibly, for the owner to sign it into sites. Closing the window is enough. */
export async function showBrowser(memberId: string, busy: boolean): Promise<string> {
  if (busy) return "It's using its browser right now. Try again when it's finished.";
  if (shown.has(memberId)) return "Its browser is already open.";
  await ensureBrowser(true);
  const exe: string = require(pkgDir("playwright-core")).chromium.executablePath();
  // --use-mock-keychain: the same stand-in for the Mac's keychain the background browser uses (Playwright's default),
  // so sign-ins made here are readable there, and macOS never asks for the owner's keychain password.
  const child = spawn(exe, [`--user-data-dir=${profileDir(memberId)}`, "--use-mock-keychain", "--no-first-run", "--no-default-browser-check", "about:blank"], { stdio: "ignore" });
  shown.set(memberId, child);
  child.once("exit", () => shown.delete(memberId));
  return `Its browser is open. Sign it into the sites it needs, then close the window. It stays signed in for its tasks (separate from ${config.owner}'s own browser).`;
}

/** Stop the Crew: close every member browser (the background ones and any shown ones). */
export async function closeBrowsers(): Promise<void> {
  for (const child of shown.values()) child.kill();
  shown.clear();
  // The browsers (--user-data-dir=<profile>) and the servers driving them (--user-data-dir <profile>).
  await run("pkill", ["-f", `user-data-dir[= ]${join(DATA, "employees")}/[^/]+/browser`]).catch(() => undefined);
}
