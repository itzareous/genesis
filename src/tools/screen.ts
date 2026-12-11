import { readFileSync, rmSync } from "node:fs";
import { setTimeout as wait } from "node:timers/promises";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { askApp } from "../bridge.js";

/**
 * Genesis's eyes and hands on the Mac. `look` returns a screenshot of the main display (Genesis's own windows left out);
 * actions use that screenshot's pixel coordinates, and each returns a fresh screenshot so Genesis can check the result.
 */

/**
 * Someone who wants to know Genesis has been looking (Telegram: to send the final screen of a phone request).
 * `jpeg` null means the owner was just sent the current screen (send_screenshot), so no final one is needed unless
 * Genesis looks again after it.
 */
type Watcher = (jpeg: Buffer | null, note: string) => void;
let watcher: Watcher | undefined;
export function watchScreenshots(fn: Watcher | undefined) {
  watcher = fn;
}

/** Genesis looked at the screen (every look and action ends with one). */
export function noteScreenshot(jpeg: Buffer, note: string) {
  watcher?.(jpeg, note.trim());
}

/** Screenshots Genesis chooses to send are spaced out in code, not just by asking nicely: never a stream of them. */
export const SHARE_GAP_MS = 15_000;
let sharedAt = 0;

/** Send the owner this screen (send_screenshot), unless one went out moments ago. What to tell Genesis. */
export async function shareScreen(jpeg: Buffer, caption: string, now = Date.now()): Promise<string> {
  if (!sharer) return "Telegram isn't connected, so there's no phone to send it to.";
  if (now - sharedAt < SHARE_GAP_MS) {
    return "Not sent: you sent one moments ago. Send another only when something new matters (they'll also get the final screen).";
  }
  const ok = await sharer(jpeg, caption);
  if (!ok) return "Couldn't send it to Telegram.";
  sharedAt = now;
  watcher?.(null, "");
  return "Sent to their phone.";
}

/** Where send_screenshot goes: the owner's phone (Telegram), set by the engine. */
let sharer: ((jpeg: Buffer, caption: string) => Promise<boolean>) | undefined;
export function shareScreenshotsWith(fn: typeof sharer) {
  sharer = fn;
}

/** When Genesis itself last used the screen: crew members keep off it for a while after (crewScreen.ts). */
export let genesisScreenAt = 0;

/** A screenshot as a tool result. `member`: a crew member is looking (not Genesis). */
export async function screenshot(note: string, member?: string) {
  if (!member) genesisScreenAt = Date.now();
  const shot = await askApp({ t: "look" });
  const jpeg = readFileSync(shot.path);
  rmSync(shot.path, { force: true });
  noteScreenshot(jpeg, note);
  const data = jpeg.toString("base64");
  return {
    content: [
      { type: "image" as const, data, mimeType: "image/jpeg" },
      { type: "text" as const, text: `${note}Screenshot of the main display, ${shot.width}×${shot.height} pixels. Give x/y for actions in these pixels.` },
    ],
  };
}

export const failed = (err: unknown) => ({ content: [{ type: "text" as const, text: (err as Error).message }], isError: true });

/** Do something on screen, then look. `member`: a crew member's hands (its name shows under the dots). */
export async function act(msg: Record<string, unknown>, note: string, member?: string) {
  try {
    if (!member) genesisScreenAt = Date.now();
    await askApp({ t: "act", ...msg, ...(member ? { member } : {}) });
    await wait(700); // let the screen react before looking again
    return await screenshot(note, member);
  } catch (err) {
    return failed(err);
  }
}

export const lookTool = tool(
  "look",
  "See the owner's screen right now (main display). Use it whenever they refer to what's on screen ('this', 'here', 'this error', 'this page').",
  {},
  async () => {
    try {
      return await screenshot("");
    } catch (err) {
      return failed(err);
    }
  },
);

export const clickTool = tool(
  "click",
  "Click on the screen at x, y (pixels of the latest look screenshot). Genesis's dots fly there and press.",
  {
    x: z.number(),
    y: z.number(),
    button: z.enum(["left", "right"]).optional(),
    double: z.boolean().optional().describe("Double-click."),
  },
  async ({ x, y, button, double }) =>
    act({ action: button === "right" ? "right_click" : double ? "double_click" : "click", x, y }, `Clicked at ${x},${y}. `),
);

export const typeTool = tool(
  "type_text",
  "Type text into whatever is focused (click the field first). Set submit to press Return afterwards.",
  { text: z.string(), submit: z.boolean().optional() },
  async ({ text, submit }) => {
    const typed = await act({ action: "type", text }, "Typed. ");
    if (!submit || (typed as any).isError) return typed;
    return act({ action: "key", keys: "return" }, "Typed and pressed Return. ");
  },
);

export const keysTool = tool(
  "press_keys",
  "Press a key: Return, Escape, Tab, arrows, or a universal shortcut (cmd+c, cmd+v, cmd+a, cmd+l in a browser). " +
    "Not for opening or creating things in an app: press the visible button or menu item instead.",
  { keys: z.string() },
  async ({ keys }) => act({ action: "key", keys }, `Pressed ${keys}. `),
);

export const scrollTool = tool(
  "scroll",
  "Scroll the screen, optionally at a point (pixels of the latest screenshot).",
  {
    direction: z.enum(["up", "down", "left", "right"]),
    amount: z.number().optional().describe("Pixels, default 500."),
    x: z.number().optional(),
    y: z.number().optional(),
  },
  async ({ direction, amount = 500, x, y }) => {
    const d = Math.round(amount);
    const [dx, dy] = direction === "up" ? [0, -d] : direction === "down" ? [0, d] : direction === "left" ? [-d, 0] : [d, 0];
    return act({ action: "scroll", dx, dy, ...(x !== undefined && y !== undefined ? { x, y } : {}) }, `Scrolled ${direction}. `);
  },
);

export const elementsTool = tool(
  "screen_elements",
  "List the controls in the front app's window (or a named app): buttons, links, text fields, tabs, menu items… " +
    "numbered, with names and positions (same pixels as look). Prefer this plus press/set_text over guessing coordinates.",
  {
    app: z.string().optional().describe("App name, e.g. 'Chrome'. It's brought to the front first. Default: the app in front."),
    window: z.string().optional().describe("Part of a window's title, to work in that window (see list_windows)."),
  },
  async ({ app, window }) => {
    try {
      const r = await askApp({ t: "elements", ...(app ? { app } : {}), ...(window ? { window } : {}) });
      const list: any[] = r.elements ?? [];
      if (!list.length) return { content: [{ type: "text" as const, text: `No controls found in ${r.app || "the front app"}. Use look and click instead.` }] };
      const lines = list.map((e) => `[${e.n}] ${e.role}${e.label ? ` "${e.label}"` : ""} @${e.x},${e.y}`);
      return { content: [{ type: "text" as const, text: `${r.app}: ${list.length} controls\n${lines.join("\n")}` }] };
    } catch (err) {
      return failed(err);
    }
  },
);

export const pressTool = tool(
  "press",
  "Press a control by its number from screen_elements (the reliable way to click a button, link, tab or menu item).",
  { element: z.number().int() },
  async ({ element }) => act({ action: "press", element }, `Pressed [${element}]. `),
);

export const setTextTool = tool(
  "set_text",
  "Fill a text field by its number from screen_elements, replacing what's there. Set submit to press Return after.",
  { element: z.number().int(), text: z.string(), submit: z.boolean().optional() },
  async ({ element, text, submit }) => {
    const filled = await act({ action: "set_text", element, text }, `Filled [${element}]. `);
    if (!submit || (filled as any).isError) return filled;
    return act({ action: "key", keys: "return" }, `Filled [${element}] and pressed Return. `);
  },
);

export const screenTextTool = tool(
  "screen_text",
  "Read the words in an app's window, in order: a terminal's output (e.g. what Claude Code is doing or said), " +
    "a web page's text, a document. More reliable than reading a screenshot. Name the app; it's brought to the front.",
  {
    app: z.string().optional().describe("e.g. 'Terminal', 'Chrome'. Default: the app in front."),
    window: z.string().optional().describe("Part of a window's title, to read that window (see list_windows)."),
  },
  async ({ app, window }) => {
    try {
      const r = await askApp({ t: "text", ...(app ? { app } : {}), ...(window ? { window } : {}) });
      return { content: [{ type: "text" as const, text: r.text ? `${r.app}:\n${r.text}` : `No readable text in ${r.app || "that window"}; use look.` }] };
    } catch (err) {
      return failed(err);
    }
  },
);

export const waitTool = tool(
  "wait",
  "Wait while something happens on screen (a page loading, Claude Code working, an export), then check: " +
    "'look' returns a screenshot, 'text' reads an app's window. Call it again to keep waiting.",
  {
    seconds: z.number().min(1).max(120),
    then: z.enum(["look", "text"]).optional(),
    app: z.string().optional().describe("For then='text': which app's window to read."),
    window: z.string().optional().describe("For then='text': part of the window's title."),
  },
  async ({ seconds, then = "look", app, window }) => {
    await wait(seconds * 1000);
    if (then === "text") {
      try {
        const r = await askApp({ t: "text", ...(app ? { app } : {}), ...(window ? { window } : {}) });
        return { content: [{ type: "text" as const, text: `After ${seconds}s, ${r.app}:\n${r.text || "(no readable text)"}` }] };
      } catch (err) {
        return failed(err);
      }
    }
    try {
      return await screenshot(`After ${seconds}s. `);
    } catch (err) {
      return failed(err);
    }
  },
);

export const sendScreenshotTool = tool(
  "send_screenshot",
  "Send the owner a screenshot of the Mac on their phone (Telegram), with a short caption. Use it at moments that " +
    "matter (a page or result has loaded, the task is done, something needs their eyes) or when they ask, never for each step.",
  { caption: z.string().describe("A few words: what they're looking at.") },
  async ({ caption }) => {
    if (!sharer) return { content: [{ type: "text" as const, text: "Telegram isn't connected, so there's no phone to send it to." }] };
    try {
      const shot = await askApp({ t: "look" });
      const jpeg = readFileSync(shot.path);
      rmSync(shot.path, { force: true });
      return { content: [{ type: "text" as const, text: await shareScreen(jpeg, caption) }] };
    } catch (err) {
      return failed(err);
    }
  },
);

export const windowsTool = tool(
  "list_windows",
  "List an app's open windows by title, e.g. to find the right Claude Code session among several Terminal windows.",
  { app: z.string().describe("e.g. 'Terminal'") },
  async ({ app }) => {
    try {
      const r = await askApp({ t: "windows", app });
      const titles: string[] = r.windows ?? [];
      return { content: [{ type: "text" as const, text: titles.length ? `${r.app} windows:\n${titles.map((t) => `- ${t}`).join("\n")}` : `No ${app} windows are open.` }] };
    } catch (err) {
      return failed(err);
    }
  },
);

export const typeIntoTool = tool(
  "type_into",
  "Type into one specific window (named by part of its title), bringing it to the front first, then press Return if submit. " +
    "The reliable way to send a prompt to a Claude Code session in the Terminal. It checks that window really has the keyboard before typing " +
    "and that the words showed up there before pressing Return; it fails rather than typing anywhere else. Line breaks become spaces " +
    "(a line break would send half the prompt). If it fails, the prompt was NOT sent: say so, don't assume it landed.",
  {
    app: z.string().describe("e.g. 'Terminal'"),
    window: z.string().describe("Part of the window's title, from list_windows."),
    text: z.string(),
    submit: z.boolean().optional(),
  },
  async ({ app, window, text, submit }) => {
    try {
      await askApp({ t: "act", action: "type_into", app, window, text, submit: Boolean(submit) });
      return { content: [{ type: "text" as const, text: `Typed into ${app} “${window}”${submit ? " and pressed Return" : ""}.` }] };
    } catch (err) {
      return failed(err);
    }
  },
);

export const screenTools = [windowsTool, typeIntoTool, lookTool, elementsTool, pressTool, setTextTool, screenTextTool, waitTool, sendScreenshotTool, clickTool, typeTool, keysTool, scrollTool];
