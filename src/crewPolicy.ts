/**
 * What crew members may do without asking: the owner's policy (Settings → Crew, genesis.config.json →
 * crew.permissions), with optional overrides per member (data/employees.json → permissions). Enforced in code by
 * the crew gate (employees.ts employeeGate), not by telling the model.
 *
 *   allow  without asking: done straight away, and logged on the run
 *   ask    held as a request, done exactly as written only after the owner's yes
 *   never  refused
 *
 * Deleting and paying are locked to "ask": whatever a settings file says, they're never done without a yes, and
 * never refused outright either (the owner decides each one).
 */
import { existsSync, realpathSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, isAbsolute, join, relative, resolve } from "node:path";
import { config } from "./config.js";

export type Verdict = "allow" | "ask" | "never";
export const ACTIONS = ["drafts", "files", "apps", "screen", "send", "book", "delete", "pay"] as const;
export type Action = (typeof ACTIONS)[number];
export type Policy = Record<Action, Verdict>;

export const DEFAULT_POLICY: Policy = { drafts: "allow", files: "allow", apps: "allow", screen: "ask", send: "ask", book: "ask", delete: "ask", pay: "ask" };
/** Always "ask", whatever is saved. */
export const LOCKED: readonly Action[] = ["delete", "pay"];

export const ACTION_WORDS: Record<Action, string> = {
  drafts: "write drafts (emails, messages)",
  files: "create and edit files in the crew's project folder",
  apps: "open apps",
  screen: "use apps on the screen (asked once per task; only while the owner is away from the Mac)",
  send: "send (email, messages, sharing)",
  book: "book (calendar)",
  delete: "delete anything",
  pay: "pay or buy anything",
};

const VERDICTS = new Set<Verdict>(["allow", "ask", "never"]);

/** Valid values only (anything else falls back to the default), with the locked actions forced to "ask". */
export function normalizePolicy(...layers: (Record<string, unknown> | undefined)[]): Policy {
  const out: Policy = { ...DEFAULT_POLICY };
  for (const layer of layers) {
    for (const a of ACTIONS) {
      const v = layer?.[a];
      if (typeof v === "string" && VERDICTS.has(v as Verdict)) out[a] = v as Verdict;
    }
  }
  for (const a of LOCKED) out[a] = "ask";
  return out;
}

interface CrewConfig {
  projectsFolder?: string;
  permissions?: Record<string, unknown>;
}
const crewConfig = (): CrewConfig => (config as unknown as { crew?: CrewConfig }).crew ?? {};

/** The owner's policy, with a member's own overrides on top. */
export function policyFor(member?: { permissions?: Record<string, unknown> }): Policy {
  return normalizePolicy(crewConfig().permissions, member?.permissions);
}

/** The folder crew members may create and edit files in (Settings; ~/Genesis Projects by default). */
export function projectsFolder(): string {
  const raw = crewConfig().projectsFolder?.trim() || "~/Genesis Projects";
  return resolve(raw.replace(/^~(?=$|\/)/, homedir()));
}

/** A member's own working folder inside it. */
export function memberFolder(name: string): string {
  return join(projectsFolder(), name.replace(/[/\\:]+/g, "-").replace(/^\.+/, "").trim() || "member");
}

/**
 * Is this path inside the projects folder (or the given one, e.g. a project's own), for real? Absolute paths only; ".." can't climb out, and symlinks are
 * followed (the nearest part of the path that exists is resolved), so a link inside pointing outside doesn't count.
 */
export function insideProjects(path: unknown, folder = projectsFolder()): boolean {
  if (typeof path !== "string" || !isAbsolute(path)) return false;
  const root = existsSync(folder) ? realpathSync(folder) : folder;
  let p = resolve(path);
  let rest = "";
  while (!existsSync(p)) {
    const up = dirname(p);
    if (up === p) break;
    rest = join(p.slice(up.length + 1), rest);
    p = up;
  }
  const real = join(existsSync(p) ? realpathSync(p) : p, rest);
  const rel = relative(root, real);
  return rel !== "" && !rel.startsWith("..") && !isAbsolute(rel);
}

/** Tools that change files on the Mac. */
export const FILE_TOOLS = new Set(["Write", "Edit", "MultiEdit", "NotebookEdit"]);
export const OPEN_APP = "mcp__staff__open_app";

/**
 * Which kind of action a tool call is. Connector tools (mcp__claude_ai_…) are judged by their name, strictest
 * first: paying, then deleting, then drafts, sending and booking. "other" is any other change in the owner's name
 * (labels, new issues…): always asked. "read" only looks (get_, list_, search_…). "local" is anything else (refused
 * unless it's one of the member's tools).
 */
export function classify(toolName: string): Action | "read" | "other" | "local" {
  if (FILE_TOOLS.has(toolName)) return "files";
  if (toolName === OPEN_APP) return "apps";
  if (!toolName.startsWith("mcp__claude_ai_")) return "local";
  const t = toolName.replace(/^mcp__claude_ai_/, "").toLowerCase();
  // Looking, not changing: get_, list_, search_… (refused unless the member was given it).
  const [service = "", ...rest] = t.split("__");
  const verb = (rest.pop() ?? "").replace(new RegExp(`^${service.replace(/\W/g, "")}_`), ""); // slack_read_channel → read_channel
  if (/^(get|list|search|read|query|fetch|download|find|suggest|lookup|describe|view)/.test(verb)) return "read";
  if (/(^|_)(pay|pays|payment|payments|purchase|buy|checkout|charge|refund|payout|transfer_funds|send_money|place_order|create_order|subscribe|tip)(_|$)/.test(t)) return "pay";
  if (/(delete|trash|remove|destroy|purge|erase|cancel|unshare|revoke|destructive)/.test(t)) return "delete";
  if (/draft/.test(t)) return "drafts";
  if (/(send|reply|forward|share|post|publish|comment|invite|reaction|schedule_message)/.test(t)) return "send";
  if (/(calendar__(create|update)_event|respond_to_event|book|reserve|appointment)/.test(t)) return "book";
  return "other";
}

/** What this member may do, in words, for its instructions. */
export function describePolicy(p: Policy, can: { files: boolean; apps: boolean; screen?: boolean }): string {
  const by = (v: Verdict) =>
    ACTIONS.filter((a) => p[a] === v && (a !== "files" || can.files) && (a !== "apps" || can.apps) && (a !== "screen" || can.screen)).map((a) => ACTION_WORDS[a]);
  const allow = by("allow");
  const ask = by("ask");
  const never = by("never");
  return [
    allow.length ? `Without asking, you may: ${allow.join("; ")}.` : "",
    `Held for ${config.owner}'s yes (call the tool once as normal; it's done exactly as written only if they approve): ${[...ask, "anything else done in their name"].join("; ")}.`,
    never.length ? `Not allowed at all: ${never.join("; ")}.` : "",
  ].filter(Boolean).join("\n");
}
