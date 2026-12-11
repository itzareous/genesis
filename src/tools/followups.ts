// Genesis's promises to come back to the owner, as tools: set one whenever it says "I'll let you know when…",
// list them, cancel them. The checks and the telling happen in the background (followups.ts, core.ts).
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { activeFollowUps, addFollowUp, cancelFollowUps, describeWatch, readFollowUps, type FollowUp, type Watch } from "../followups.js";
import { clockOf } from "./day.js";
import { currentTrigger } from "./employees.js";

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

const common = {
  promise: z.string().min(3).describe("What you told them you'd do, e.g. 'let you know when Claude Code finishes the login fix'."),
  tell: z.string().min(3).describe("What to tell them when it's met, e.g. 'that the fix is done and whether the tests passed'."),
  everyMinutes: z.number().min(0.3).max(60).optional().describe("How often to look. Defaults: Claude Code 0.75, crew 1, web 2, check_back once."),
  forMinutes: z.number().min(1).max(10080).optional().describe("Give up (and tell them) after this long. Default 180; for check_back, when to look (default 30)."),
};

const describe = (f: FollowUp) =>
  `[${f.id}] ${f.promise} — watching ${describeWatch(f.watch)}${f.last ? `; last look ${clockOf(f.last.at)}: ${f.last.state}` : "; not looked yet"}; gives up at ${clockOf(f.deadline)}`;

function made(f: FollowUp) {
  return text(`Follow-up set [${f.id}]: watching ${describeWatch(f.watch)} every ${f.everySeconds < 90 ? `${f.everySeconds}s` : `${Math.round(f.everySeconds / 60)} min`}, until ${clockOf(f.deadline)}. You'll be woken to tell them when it's done.`);
}

const from = (): "telegram" | "mac" => (currentTrigger() === "telegram" ? "telegram" : "mac");

export const followUpTool = tool(
  "follow_up",
  "Keep a promise to come back: whenever you tell the owner you'll let them know, check back or report when something finishes, set this in the same turn, or you'll never come back to it. " +
    "Watch one of: claude_code (a Claude Code session in a Terminal window, by part of its title from list_windows: done when it stops working, or when it asks for permission), " +
    "crew (a crew run id from delegate/crew_reports, or a member's next run), url (a site coming back up, going down, or showing or losing some text), " +
    "or check_back (nothing to watch from here: you're woken at the time to look with your own tools). For a shell command, use follow_up_command. " +
    "You're woken with the result when it's met, times out or can't be checked, and you tell them then (out loud at the Mac, Telegram when they're away).",
  {
    ...common,
    watch: z.enum(["claude_code", "crew", "url", "check_back"]),
    window: z.string().optional().describe("claude_code: part of the Terminal window's title."),
    app: z.string().optional().describe("claude_code: the app, if not Terminal (e.g. 'iTerm2', 'Ghostty')."),
    runId: z.string().optional().describe("crew: the run id."),
    member: z.string().optional().describe("crew: a member's name, to watch their next run instead."),
    url: z.string().optional().describe("url: the address."),
    until: z.enum(["up", "down", "contains", "gone"]).optional().describe("url: up (answers again, the default), down, contains text, or gone (text no longer there)."),
    textOnPage: z.string().optional().describe("url: the text for contains/gone."),
  },
  async (a) => {
    let watch: Watch;
    if (a.watch === "claude_code") {
      if (!a.window?.trim()) return text("Name the window: part of its title from list_windows.");
      watch = { kind: "claude_code", window: a.window.trim(), ...(a.app?.trim() ? { app: a.app.trim() } : {}) };
    } else if (a.watch === "crew") {
      if (!a.runId?.trim() && !a.member?.trim()) return text("Give the run id (crew_reports) or the member's name.");
      watch = { kind: "crew", ...(a.runId?.trim() ? { runId: a.runId.trim() } : { member: a.member!.trim() }) };
    } else if (a.watch === "url") {
      if (!a.url || !/^https?:\/\//i.test(a.url.trim())) return text("Give the full web address, starting with https://.");
      const until = a.until ?? "up";
      if ((until === "contains" || until === "gone") && !a.textOnPage?.trim()) return text("Give the text to look for (textOnPage).");
      watch = { kind: "url", url: a.url.trim(), until, ...(a.textOnPage?.trim() ? { text: a.textOnPage.trim() } : {}) };
    } else watch = { kind: "check_back" };
    return made(addFollowUp({ promise: a.promise, tell: a.tell, watch, everyMinutes: a.everyMinutes, forMinutes: a.forMinutes, from: from() }));
  },
);

export const followUpCommandTool = tool(
  "follow_up_command",
  "A follow-up that runs one shell command on the Mac every few minutes to see if something's done (a build, a deploy, a download, a server coming back): " +
    "until it succeeds (exits 0), its output contains some text, or its output changes. Read-only commands only (status checks, curl, gh run view, ls, ping -c 1). The owner approves it once, when it's set.",
  {
    ...common,
    command: z.string().min(2).describe("Run with zsh; at most 60 seconds each time."),
    until: z.enum(["succeeds", "contains", "changes"]),
    text: z.string().optional().describe("For contains: the text."),
  },
  async (a) => {
    if (a.until === "contains" && !a.text?.trim()) return text("Give the text to look for.");
    return made(addFollowUp({ promise: a.promise, tell: a.tell, watch: { kind: "command", command: a.command.trim(), until: a.until, ...(a.text?.trim() ? { text: a.text.trim() } : {}) },
      everyMinutes: a.everyMinutes, forMinutes: a.forMinutes, from: from() }));
  },
);

export const followUpsTool = tool("follow_ups", "List the follow-ups you're keeping (promises to come back), and ones that ended today.", {}, async () => {
  const active = activeFollowUps();
  const today = new Date().toDateString();
  const ended = readFollowUps().filter((f) => f.endedAt && new Date(f.endedAt).toDateString() === today).slice(-6);
  return text([
    active.length ? `Watching:\n${active.map(describe).join("\n")}` : "No follow-ups being kept.",
    ended.length ? `Ended today:\n${ended.map((f) => `[${f.id}] ${f.promise}: ${f.status}${f.outcome ? ` (${f.outcome})` : ""}`).join("\n")}` : "",
  ].filter(Boolean).join("\n\n"));
});

export const cancelFollowUpTool = tool(
  "cancel_follow_up",
  "Stop keeping follow-ups: by id, by words in the promise, or 'all'.",
  { match: z.string().min(2) },
  async ({ match }) => {
    const hit = cancelFollowUps(match);
    return text(hit.length ? `Cancelled: ${hit.map((f) => f.promise).join("; ")}` : "No matching follow-up.");
  },
);

export const followUpTools = [followUpTool, followUpCommandTool, followUpsTool, cancelFollowUpTool];
