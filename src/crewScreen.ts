import { setTimeout as wait } from "node:timers/promises";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { askApp, tellApp } from "./bridge.js";
import { act, failed, genesisScreenAt, screenshot } from "./tools/screen.js";

/**
 * Crew members using apps on the screen. There's one screen, so one member at a time, and only while the owner is
 * away: nobody has touched the mouse or keyboard for AWAY seconds (the app tells its own input apart from theirs), and
 * Genesis hasn't used the screen in the last minute. The moment the owner is back, the member lets go and waits.
 * Its dots show where it's working, with its name. Asking first (once per task) is the crew policy's "screen" action,
 * handled by the member's tools (employees.ts).
 */

const AWAY_S = () => Number(process.env.GENESIS_AWAY_SECONDS ?? 120);
const GENESIS_GAP_MS = 60_000;

let holder: { runId: string; name: string } | undefined;
export const screenHolder = () => holder;

/** How long since the owner last touched the Mac (the app's count; Genesis's own clicks don't count). 0 if unknown. */
async function ownerIdle(): Promise<number> {
  try {
    return Number((await askApp({ t: "ownerIdle" }, 3_000)).seconds) || 0;
  } catch {
    return 0;
  }
}

/** Why the screen isn't free for this run right now, or null if it can take it. */
async function blocked(runId: string): Promise<string | null> {
  if (holder && holder.runId !== runId) return `${holder.name} is using the screen`;
  if (Date.now() - genesisScreenAt < GENESIS_GAP_MS) return "Genesis is using the screen";
  if ((await ownerIdle()) < AWAY_S()) return "the owner is at the Mac";
  return null;
}

/**
 * Wait for the screen (one member, owner away, Genesis not using it), then hold it. Resolves null once held, or why
 * it gave up (stopped). `waiting` is told what it's waiting for, once per change.
 */
export async function takeScreen(run: { id: string }, name: string, signal: AbortSignal, waiting: (why: string | null) => void): Promise<string | null> {
  let said: string | null = null;
  for (;;) {
    if (signal.aborted) return "Stopped.";
    const why = await blocked(run.id);
    if (!why) {
      holder = { runId: run.id, name };
      if (said) waiting(null);
      return null;
    }
    if (holder?.runId === run.id) releaseScreen(run.id); // the owner came back: let go straight away
    if (why !== said) waiting((said = why));
    await wait(3_000, undefined, { signal }).catch(() => undefined);
  }
}

/** Let go of the screen (this run's hold, or any hold with no run given: Stop the Crew). */
export function releaseScreen(runId?: string) {
  if (!holder || (runId && holder.runId !== runId)) return;
  holder = undefined;
  tellApp({ t: "screenFree" });
}

/**
 * The screen tools for one member's run. `before` runs ahead of every action: the permission (asked once per task)
 * and then waiting for the screen; a string means "don't act" and is the tool's answer.
 */
export function memberScreenTools(name: string, before: () => Promise<string | null>, check?: (label: string) => string | null) {
  // The controls from the latest screen_elements, so a press or click can be checked by what it's on (Submit, Apply…).
  let seen: { n: number; label: string; x: number; y: number }[] = [];
  const at = (x: number, y: number) => {
    const near = seen.map((e) => ({ e, d: Math.hypot(e.x - x, e.y - y) })).filter((c) => c.d < 40).sort((a, b) => a.d - b.d)[0];
    return near?.e.label ?? "";
  };
  const guard = async <T>(fn: () => Promise<T>, label = "") => {
    const stop = label && check ? check(label) : null;
    if (stop) return { content: [{ type: "text" as const, text: stop }], isError: true };
    const no = await before();
    return no ? { content: [{ type: "text" as const, text: no }], isError: true } : fn();
  };
  return [
    tool("look", "See the screen right now (main display).", {}, () => guard(() => screenshot("", name).catch(failed))),
    tool(
      "screen_elements",
      "List the controls in an app's window, numbered, with names and positions. Prefer this plus press/set_text over coordinates.",
      { app: z.string().optional().describe("App name, e.g. 'Figma'. It's brought to the front first.") },
      ({ app }) =>
        guard(async () => {
          try {
            const r = await askApp({ t: "elements", member: name, ...(app ? { app } : {}) });
            const list: any[] = r.elements ?? [];
            seen = list.map((e) => ({ n: Number(e.n), label: String(e.label ?? ""), x: Number(e.x), y: Number(e.y) }));
            if (!list.length) return { content: [{ type: "text" as const, text: `No controls found in ${r.app || "the front app"}. Use look and click.` }] };
            return { content: [{ type: "text" as const, text: `${r.app}: ${list.length} controls\n${list.map((e) => `[${e.n}] ${e.role}${e.label ? ` "${e.label}"` : ""} @${e.x},${e.y}`).join("\n")}` }] };
          } catch (err) {
            return failed(err);
          }
        }),
    ),
    tool("press", "Press a control by its number from screen_elements.", { element: z.number().int() }, ({ element }) =>
      guard(() => act({ action: "press", element }, `Pressed [${element}]. `, name), seen.find((e) => e.n === element)?.label)),
    tool("set_text", "Fill a text field by its number from screen_elements, replacing what's there.", { element: z.number().int(), text: z.string() }, ({ element, text }) =>
      guard(() => act({ action: "set_text", element, text }, `Filled [${element}]. `, name))),
    tool("click", "Click at x, y (pixels of the latest look).", { x: z.number(), y: z.number(), double: z.boolean().optional() }, ({ x, y, double }) =>
      guard(() => act({ action: double ? "double_click" : "click", x, y }, `Clicked at ${x},${y}. `, name), at(x, y))),
    tool("type_text", "Type text into whatever is focused (click the field first).", { text: z.string() }, ({ text }) =>
      guard(() => act({ action: "type", text }, "Typed. ", name))),
    tool("press_keys", "Press a key: Return, Escape, Tab, arrows, or a universal shortcut (cmd+c, cmd+v, cmd+a).", { keys: z.string() }, ({ keys }) =>
      guard(() => act({ action: "key", keys }, `Pressed ${keys}. `, name))),
    tool(
      "scroll",
      "Scroll the screen.",
      { direction: z.enum(["up", "down", "left", "right"]), amount: z.number().optional() },
      ({ direction, amount = 500 }) => {
        const d = Math.round(amount);
        const [dx, dy] = direction === "up" ? [0, -d] : direction === "down" ? [0, d] : direction === "left" ? [-d, 0] : [d, 0];
        return guard(() => act({ action: "scroll", dx, dy }, `Scrolled ${direction}. `, name));
      },
    ),
  ];
}

export const MEMBER_SCREEN_TOOLS = ["look", "screen_elements", "press", "set_text", "click", "type_text", "press_keys", "scroll"].map((t) => `mcp__staff__${t}`);
