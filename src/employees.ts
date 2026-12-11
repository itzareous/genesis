import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync, appendFileSync } from "node:fs";
import { ABOUT_KIND_IDS, aboutText, addAbout } from "./career/about.js";
import { COMPANY_STATUSES, companiesText, companyKey, readCompanies, saveCompany, savePeople, type CompanyStatus } from "./career/companies.js";
import { hasProfile } from "./career/store.js";
import { resumesForWriting } from "./career/resumes.js";
import { bioText } from "./career/bio.js";
import { dirname, isAbsolute, join, resolve } from "node:path";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { lookup } from "node:dns/promises";
import { randomUUID } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { createSdkMcpServer, query, tool, type CanUseTool, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { currencyText, config, DATA, HOME, refreshConfig } from "./config.js";
import { readMemory } from "./tools/memory.js";
import { macStatusTool, systemStatusTool, weatherTool } from "./tools/system.js";
import { describeTool, failureText, quietSdkWarnings } from "./util.js";
import { classify, describePolicy, FILE_TOOLS, insideProjects, LOCKED, memberFolder, OPEN_APP, policyFor, projectsFolder, type Action, type Verdict } from "./crewPolicy.js";
import { playbookText, teach } from "./playbook.js";
import { busiest, employeesShouldWait, isLimited, noteRateLimit, readUsage, resetTime, usageConfig } from "./usage.js";
import { keepAwake } from "./awake.js";
import { chromeProfileName, openInChrome } from "./chrome.js";
import { MEMBER_SCREEN_TOOLS, memberScreenTools, releaseScreen, takeScreen } from "./crewScreen.js";
import { BROWSER_ACT, BROWSER_READ, BROWSER_SERVER, browserAction, browserServer, browserShown, closeBrowsers, ensureBrowser, isBrowserTool } from "./browser.js";

quietSdkWarnings();

/**
 * The crew ("employees" in the code): named AI helpers the owner sets up (role, instructions, what they may use, an optional schedule).
 * Each run is its own throwaway session, separate from Genesis's conversation, on a cheap model by default.
 * Employees can read and research. Nothing they do goes out in the owner's name without the owner's yes, and
 * "Always" answers given to Genesis never apply to them: they have their own gate (employeeGate).
 *
 *   data/employees.json                         the employees
 *   data/employees/<id>/notes.md                each one's own notes, kept between runs
 *   data/employees/<id>/playbook.json           how the owner likes its work (src/playbook.ts)
 *   data/employees/<id>/runs/<run id>.json      each run: task, status, report, tools, usage
 */

export const EMPLOYEES_FILE = join(DATA, "employees.json");
const DIR = join(DATA, "employees");

// ---------- What an employee may use ----------

const connector = (names: string[]) => names.map((t) => `mcp__claude_ai_${t}`);

/** Capability groups the owner ticks per employee. `tools` run without asking (all read-only); `gated` tools exist
 *  for the member but every call goes through its gate and the permission policy (crewPolicy.ts). */
export const CAPABILITIES = {
  web: { label: "Search and read the web", tools: ["WebSearch", "WebFetch"] },
  gmail: {
    label: "Read your email",
    tools: connector(["Gmail__search_threads", "Gmail__get_thread", "Gmail__get_message", "Gmail__list_labels", "Gmail__list_drafts", "Gmail__get_draft"]),
  },
  calendar: {
    label: "Read your calendar",
    tools: connector(["Google_Calendar__list_events", "Google_Calendar__list_calendars", "Google_Calendar__get_event", "Google_Calendar__search_events", "Google_Calendar__suggest_time"]),
  },
  drive: {
    label: "Read your Google Drive",
    tools: connector(["Google_Drive__search_files", "Google_Drive__read_file_content", "Google_Drive__get_file_metadata", "Google_Drive__list_recent_files"]),
  },
  files: { label: "Read files on this Mac", tools: ["Read", "Glob", "Grep"] },
  system: {
    label: "Check your systems (the ones you watch in Settings, and this Mac)",
    tools: ["mcp__staff__system_status", "mcp__staff__mac_status", "mcp__staff__weather"],
  },
  // Not an allowed tool: the gate lets create_file through only as a private doc in the owner's own Drive (privateDoc).
  docs: { label: "Save reports as Google Docs (private, in your Drive)", tools: [] },
  make: { label: "Create and edit files in its project folder", tools: [], gated: ["Write", "Edit"] },
  apps: { label: "Open apps", tools: [], gated: [OPEN_APP] },
  browser: { label: "Use its own web browser (in the background)", tools: BROWSER_READ, gated: BROWSER_ACT },
  // Its system prompt carries the Career page's profile (systemPrompt).
  resume: { label: "Know your resume (from the Career page)", tools: [] },
  // Its record of what it has seen and done (its ledger_ tools, staffServer), so a scheduled member never repeats itself.
  ledger: { label: "Keep a record of what it has seen and done (so it never repeats)", tools: ["mcp__staff__ledger_check", "mcp__staff__ledger_record", "mcp__staff__ledger_list"] },
  // The Career page's Companies list (career/companies.ts): adds companies, how to apply and who to reach.
  companies: { label: "Research companies for your job search (just funded, new in YC; who to contact)", tools: ["mcp__staff__companies_check", "mcp__staff__company_save", "mcp__staff__company_people", "mcp__staff__companies_list"] },
  // Suggestions for the Career page's map of the owner (career/about.ts); the owner keeps or drops each.
  about: { label: "Suggest things for your map (strengths, skills, how you work)", tools: ["mcp__staff__about_suggest"] },
  // The permission (asked once per task) and waiting for the screen are in its tools (staffServer → crewScreen.ts).
  screen: { label: "Use apps on the screen (click and type, while you're away)", tools: MEMBER_SCREEN_TOOLS },
} as const;
export type Capability = keyof typeof CAPABILITIES;
const BUILT_IN = ["Read", "Glob", "Grep", "WebSearch", "WebFetch", "Write", "Edit"];
/** In a project, every member may read, create and edit files in that project's folder (and only there). */
const PROJECT_TOOLS = ["Read", "Glob", "Grep", "Write", "Edit"];
const gatedTools = (employee: Employee, run?: Run): string[] => [
  ...new Set([
    ...employee.capabilities.flatMap((c) => {
      const cap = CAPABILITIES[c] as { gated?: readonly string[] } | undefined;
      return cap?.gated ? [...cap.gated] : [];
    }),
    ...(run?.projectFolder ? PROJECT_TOOLS : []),
  ]),
];
/** claude.ai connectors (Gmail, Calendar, Drive) load only for members who use them: the others start sooner. */
const CONNECTOR_CAPABILITIES: Capability[] = ["gmail", "calendar", "drive", "docs"];
export const needsConnectors = (employee: Employee) => employee.capabilities.some((c) => CONNECTOR_CAPABILITIES.includes(c));

// ---------- The data ----------

export interface Schedule {
  kind: "manual" | "daily" | "weekly" | "every";
  time?: string; // HH:MM local, for daily and weekly
  times?: string[]; // several times a day (HH:MM local), for daily and weekly; overrides time
  days?: string[]; // weekday names, for weekly
  minutes?: number; // for every
}

export interface Employee {
  id: string;
  name: string;
  role: string;
  icon?: string; // SF Symbol name for the dashboard
  instructions: string;
  model?: string;
  capabilities: Capability[];
  schedule?: Schedule;
  notify?: "always" | "important" | "never";
  limits?: { maxTurns?: number; maxMinutes?: number; runsPerDay?: number };
  /** This member's own permissions, over the owner's policy (Settings). Deleting and paying always ask. */
  permissions?: Partial<Record<Action, Verdict>>;
  /** How it browses: "own" (its own background browser), or "screen" (the owner's Chrome on screen, in chromeProfile). */
  browsing?: "own" | "screen";
  /** The owner's Chrome profile folder for screen browsing (e.g. "Profile 16"). */
  chromeProfile?: string;
  /** Places the owner wants checked every run (sites, feeds, searches), edited on the Crew and Career pages. */
  sources?: string[];
  enabled?: boolean;
  created: string;
}

/** Browses in the owner's own Chrome on the screen (needs the screen capability and a profile). */
export const browsesOnScreen = (e: Employee) => e.browsing === "screen" && e.capabilities.includes("screen") && Boolean(e.chromeProfile);
/** Can prepare forms for the owner's yes (request_submit): it browses, one way or the other. */
const browses = (e: Employee) => e.capabilities.includes("browser") || browsesOnScreen(e);

export interface Proposal {
  id: string;
  tool: string;
  input: Record<string, unknown>;
  detail: string;
  /** The same as a plain yes/no question ("Send this email to sam@example.com: “Hi”?"), for the dashboard, phone and voice. */
  question?: string;
  status: "pending" | "approved" | "declined" | "done" | "failed";
  result?: string;
  decidedAt?: string;
}

export interface Handoff {
  done: string;
  next: string;
  decisions: string;
  /** A question it can't go on without; the project waits for the owner's answer. */
  question?: string;
}

export interface CrewAction {
  at: string;
  tool: string;
  kind: Action | "other";
  outcome: "done" | "held" | "refused";
  detail: string;
}

export type RunStatus = "queued" | "running" | "done" | "failed" | "needs_approval" | "interrupted" | "over_budget";

export interface Run {
  id: string;
  employeeId: string;
  employee: string;
  task: string;
  trigger: "schedule" | "dashboard" | "voice" | "chat" | "telegram" | "test" | "project";
  status: RunStatus;
  queuedAt: string;
  startedAt?: string;
  endedAt?: string;
  summary?: string;
  needsOwner?: boolean;
  report?: string;
  tools: string[];
  denied: string[];
  proposals: Proposal[];
  /** A project step (projects.ts): the project, the step, its folder, and the brief (goal, plan, hand-offs so far). */
  projectId?: string;
  stepId?: string;
  projectFolder?: string;
  brief?: string;
  /** Its hand-off note for the next member (projects only). */
  handoff?: Handoff;
  /** Everything it did, or tried, that changes something: what the policy said and what happened. */
  actions?: CrewAction[];
  docs?: string[]; // titles of Google Docs it saved (private, in the owner's Drive)
  attempt?: number; // 2, 3: another go after a run was cut off (sleep, a restart) or failed for a passing reason (no network)
  /** The run this one picks up from (it was cut off); it's told to check what's already done and carry on. */
  resumeOf?: string;
  /** The run this one is another go at, after a passing failure (no network): a project step follows it on. */
  retryOf?: string;
  /** The owner said yes to this task using the screen (asked once per task). */
  screenApproved?: boolean;
  /** The owner said yes to submitting this one form (request_submit): this run may submit it, and nothing else. */
  submitGrant?: { key: string; title: string; url: string };
  /** What a member is waiting for before it can use the screen ("the owner is at the Mac"), while it waits. */
  screenWaiting?: string;
  /** Cut off, and another go is coming once the Mac is awake and online (a project keeps the step as working). */
  willRetry?: boolean;
  retryable?: boolean; // it failed for a passing reason, not because of the work itself
  model?: string;
  turns?: number;
  costUsd?: number; // as the SDK reports it; on a subscription it measures usage, not money spent
  tokens?: { input: number; output: number };
  error?: string;
  notified?: boolean;
  note?: string; // added later, e.g. "the cause is fixed since": shown with the run wherever it appears
}

export const DEFAULT_MODEL = "claude-haiku-5-5";
export const DEFAULT_LIMITS = { maxTurns: 20, maxMinutes: 10, runsPerDay: 6 };

export function readEmployees(): Employee[] {
  try {
    return existsSync(EMPLOYEES_FILE) ? JSON.parse(readFileSync(EMPLOYEES_FILE, "utf8")) : [];
  } catch {
    return [];
  }
}

export function writeEmployees(list: Employee[]) {
  writeFileSync(EMPLOYEES_FILE, JSON.stringify(list, null, 2) + "\n");
}

const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "").slice(0, 32) || "employee";

export function addEmployee(e: Omit<Employee, "id" | "created">): Employee {
  const list = readEmployees();
  let id = slug(e.name);
  while (list.some((x) => x.id === id)) id = `${slug(e.name)}-${randomUUID().slice(0, 4)}`;
  const employee: Employee = { enabled: true, notify: "important", schedule: { kind: "manual" }, ...e, id, created: new Date().toISOString() };
  writeEmployees([...list, employee]);
  return employee;
}

export function removeEmployee(id: string) {
  writeEmployees(readEmployees().filter((e) => e.id !== id));
  rmSync(join(DIR, id), { recursive: true, force: true });
  const state = readScheduleState();
  if (id in state) {
    delete state[id];
    writeScheduleState(state);
  }
}

/** By id, or by name the way people say it ("the research analyst", "analyst"). */
export function findEmployee(nameOrId: string): Employee | undefined {
  const list = readEmployees();
  const want = nameOrId.toLowerCase().replace(/^(the|my|our)\s+/, "").trim();
  return (
    list.find((e) => e.id === want || e.name.toLowerCase() === want) ??
    list.find((e) => e.name.toLowerCase().includes(want) || want.includes(e.name.toLowerCase())) ??
    list.find((e) => e.role.toLowerCase().includes(want))
  );
}

const runsDir = (employeeId: string) => join(DIR, employeeId, "runs");
const notesFile = (employeeId: string) => join(DIR, employeeId, "notes.md");

export function saveRun(run: Run) {
  mkdirSync(runsDir(run.employeeId), { recursive: true });
  writeFileSync(join(runsDir(run.employeeId), `${run.id}.json`), JSON.stringify(run, null, 2));
}

export function readRun(employeeId: string, runId: string): Run | undefined {
  try {
    return JSON.parse(readFileSync(join(runsDir(employeeId), `${runId}.json`), "utf8"));
  } catch {
    return undefined;
  }
}

/**
 * Runs, newest first: one employee's, or everyone's. Run ids start with their date (20261123-…), so only the newest
 * `limit` files per employee are read, and `since` ("20261123") skips older ones without opening them.
 */
export function listRuns(employeeId?: string, limit = 50, since = ""): Run[] {
  const ids = employeeId ? [employeeId] : existsSync(DIR) ? readdirSync(DIR) : [];
  const runs: Run[] = [];
  for (const id of ids) {
    if (!existsSync(runsDir(id))) continue;
    const names = readdirSync(runsDir(id)).filter((f) => f.endsWith(".json") && f >= since).sort().reverse().slice(0, limit);
    for (const f of names) {
      const run = readRun(id, f.slice(0, -5));
      if (run) runs.push(run);
    }
  }
  return runs.sort((a, b) => b.queuedAt.localeCompare(a.queuedAt)).slice(0, limit);
}

/** A sortable run id: 20261123-143005-ab12. */
export function newRunId(now = new Date()): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}${p(now.getMonth() + 1)}${p(now.getDate())}-${p(now.getHours())}${p(now.getMinutes())}${p(now.getSeconds())}-${randomUUID().slice(0, 4)}`;
}

export function newRun(employee: Employee, task: string, trigger: Run["trigger"]): Run {
  return {
    id: newRunId(),
    employeeId: employee.id,
    employee: employee.name,
    task,
    trigger,
    status: "queued",
    queuedAt: new Date().toISOString(),
    tools: [],
    denied: [],
    proposals: [],
  };
}

// ---------- Running one task ----------

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

/** The request to use the screen for a task (held for the owner's yes; a yes starts the task again with the screen). */
export const SCREEN_GRANT = "crew_screen";
/** How long a run waits for the owner to step away before it gives up (that time isn't counted against its limit). */
const MAX_SCREEN_WAIT = 6 * 3600_000;
/** A form ready to submit (an application), held for the owner's yes; on yes the member is started again to submit it. */
export const SUBMIT_GRANT = "crew_submit";

// ---------- A member's ledger: what it has seen and done, kept between runs ----------

export interface LedgerEntry { title: string; status: string; details?: string; firstSeen: string; updated: string }
const ledgerFile = (employeeId: string) => join(DIR, employeeId, "ledger.json");
export function readLedger(employeeId: string): Record<string, LedgerEntry> {
  try {
    return existsSync(ledgerFile(employeeId)) ? JSON.parse(readFileSync(ledgerFile(employeeId), "utf8")) : {};
  } catch {
    return {};
  }
}
/** Add or update one entry (its key: a stable id or the item's URL). */
export function recordLedger(employeeId: string, key: string, change: { title?: string; status: string; details?: string }) {
  const ledger = readLedger(employeeId);
  const now = new Date().toISOString();
  const k = key.trim();
  const before = ledger[k];
  ledger[k] = { title: change.title?.trim() || before?.title || k, status: change.status, details: change.details?.trim() || before?.details, firstSeen: before?.firstSeen ?? now, updated: now };
  mkdirSync(join(DIR, employeeId), { recursive: true });
  writeFileSync(ledgerFile(employeeId), JSON.stringify(ledger, null, 2));
}
/** Statuses that mean "asked already": a form isn't put to the owner twice. */
const ASKED = ["awaiting yes", "approved", "applied", "declined"];

/** The employee's own tools: its notes, the read-only system checks, opening apps, and the screen, by capability. */
function staffServer(employee: Employee, run?: Run, signal?: AbortSignal) {
  const note = tool(
    "note",
    "Save a short note for your future runs (what you've already reported, threads you're following, where work stands). One note per call. Not for preferences: how the owner likes things is kept for you separately.",
    { note: z.string().min(3) },
    async ({ note }) => {
      mkdirSync(join(DIR, employee.id), { recursive: true });
      appendFileSync(notesFile(employee.id), `- ${note.replace(/\s+/g, " ").trim()} (${new Date().toISOString().slice(0, 10)})\n`);
      return text("Noted.");
    },
  );
  const system = employee.capabilities.includes("system") ? [systemStatusTool, macStatusTool, weatherTool] : [];
  const apps = employee.capabilities.includes("apps")
    ? [tool("open_app", "Open an app on the Mac by its name (e.g. \"Figma\", \"Notes\"). It opens in the background.", { app: z.string().min(1).max(80) },
        async ({ app }) => text(await openApp(app)))]
    : [];
  // On the screen, pressing Submit, Apply or Pay is checked by the control's name, like in its own browser.
  const screenCheck = (label: string): string | null => {
    const l = label.toLowerCase();
    if (/\b(pay|buy|purchase|checkout|place order|subscribe|donate|delete|erase)\b/.test(l)) {
      return `Not on the screen: “${label}” would pay or delete something. Say in your report what you'd do.`;
    }
    if (/\b(submit|apply(?!\s+(filters?|changes|sort))|send|post|publish|sign up|register|start (the |your )?(interview|assessment))\b/.test(l) && !run?.submitGrant) {
      return `Don't press “${label}” yourself. ${browses(employee) ? "If it's a form you've prepared, call request_submit for it, leave it unsubmitted and carry on." : `Say in your report what you'd send and why.`}`;
    }
    return null;
  };
  const screen = run && employee.capabilities.includes("screen") ? memberScreenTools(employee.name, () => screenGate(employee, run, signal), screenCheck) : [];
  const chrome = run && browsesOnScreen(employee)
    ? [tool("open_chrome", `Open a web page in a new window of ${config.owner}'s Google Chrome, in their “${chromeProfileName(employee.chromeProfile)}” profile (signed in where they are). Then use the screen tools on it.`,
        { url: z.string().url() },
        async ({ url }) => {
          const no = await screenGate(employee, run, signal);
          return text(no ?? (await openInChrome(employee.chromeProfile!, url)));
        })]
    : [];
  const ledger = employee.capabilities.includes("ledger")
    ? [
        tool("ledger_check", "Look up items (by key: their id or URL) in your record of what you've seen and done. New ones come back as \"new\".",
          { keys: z.array(z.string().min(1)).min(1).max(200) },
          async ({ keys }) => {
            const l = readLedger(employee.id);
            return text(keys.map((k) => `${k}: ${l[k.trim()] ? `${l[k.trim()].status} (${l[k.trim()].title}, ${l[k.trim()].updated.slice(0, 10)})` : "new"}`).join("\n"));
          }),
        tool("ledger_record", "Add an item to your record, or change its status: seen, skipped (with why), preparing, applied… Record everything you look at, so no later run repeats it.",
          { key: z.string().min(1), title: z.string().min(1), status: z.string().min(2).max(40), details: z.string().max(600).optional() },
          async ({ key, title, status, details }) => {
            recordLedger(employee.id, key, { title, status, details });
            return text(`Recorded ${title}: ${status}.`);
          }),
        tool("ledger_list", "Your record, newest first (optionally only one status).",
          { status: z.string().optional(), limit: z.number().int().min(1).max(300).optional() },
          async ({ status, limit }) => {
            const rows = Object.entries(readLedger(employee.id)).filter(([, e]) => !status || e.status === status)
              .sort((a, b) => b[1].updated.localeCompare(a[1].updated)).slice(0, limit ?? 100);
            return text(rows.length ? rows.map(([k, e]) => `${e.updated.slice(0, 10)} ${e.status}: ${e.title} (${k})`).join("\n") : "Nothing recorded yet.");
          }),
      ]
    : [];
  // Ready to submit a form (an application): ask the owner, one request per form, instead of submitting.
  const submit = run && browses(employee) && !run.submitGrant
    ? [tool("request_submit",
        `Ask ${config.owner} for a yes before submitting a form you've prepared (an application, a sign-up): one call per form, then leave it unsubmitted. ` +
          `If they say yes you're started again to submit exactly that one. Say what it is, what it pays and why it's a good fit.`,
        { key: z.string().min(1).describe("A stable id for it: its id or URL (the same key you use in your record)"), title: z.string().min(3), pay: z.string().min(1),
          why: z.string().min(10).describe("Why it fits, in one or two sentences"), url: z.string().url() },
        async ({ key, title, pay, why, url }) => {
          const before = readLedger(employee.id)[key.trim()];
          if (before && ASKED.includes(before.status)) return text(`Already ${before.status} (${before.updated.slice(0, 10)}): don't ask again.`);
          if (run.proposals.some((p) => p.tool === SUBMIT_GRANT && (p.input as { key?: string }).key === key)) return text("Already asked in this run.");
          if (run.proposals.length >= MAX_PROPOSALS) return text("You've asked for as much as one run may. Leave the rest for your next run (don't record them as asked).");
          const input = { key: key.trim(), title, pay, why, url };
          run.proposals.push({
            id: randomUUID().slice(0, 8), tool: SUBMIT_GRANT, input, status: "pending",
            detail: `${title} (${pay}). ${why} ${url}`,
            question: `Submit the application for ${title} (${pay})?`,
          });
          run.needsOwner = true;
          saveRun(run);
          recordLedger(employee.id, key, { title, status: "awaiting yes", details: `${pay}. ${why}` });
          return text(`Asked ${config.owner}. Leave it unsubmitted; if they say yes, you'll be started again to submit it.`);
        })]
    : [];
  return createSdkMcpServer({ name: "staff", version: "1.0.0", tools: [note, ...system, ...apps, ...screen, ...chrome, ...ledger, ...submit, ...companyTools(employee), ...aboutTools(employee)] });
}

const Role = z.object({ title: z.string().min(2), url: z.string().url().optional() });

/** The Career page's Companies list: check, add, add people, list (career/companies.ts). */
function companyTools(employee: Employee) {
  if (!employee.capabilities.includes("companies")) return [];
  return [
    tool("companies_check", "Look up companies (by website or domain) on the Career page's list. New ones come back as \"new\"; for the others, their status and whether people were found.",
      { sites: z.array(z.string().min(3)).min(1).max(100) },
      async ({ sites }) => {
        const list = readCompanies();
        return text(sites.map((s) => {
          const c = list.find((x) => x.id === companyKey(s));
          return `${s}: ${c ? `on the list (${c.status}, fit ${c.fit}, ${c.people.length} people${c.people.some((p) => p.email) ? " with email" : ""}, updated ${c.updatedAt.slice(0, 10)})` : "new"}`;
        }).join("\n"));
      }),
    tool("company_save",
      `Add a company to ${config.owner}'s Companies list (or bring one up to date): what it does, the news that put it there, how good a fit it is for ${config.owner}, and how to apply on its own site.`,
      {
        name: z.string().min(1), website: z.string().min(4).describe("Its own site, e.g. https://acme.com"),
        what: z.string().min(5).max(300).describe("What they make, in a line"),
        location: z.string().optional().describe("Where they're based, and remote or not"),
        found: z.enum(["funding", "yc", "other"]),
        news: z.string().min(5).max(300).describe("Why it's on the list, with the date: 'Raised $12M Series A led by Accel (2 Dec 2026)', 'YC Fall 2026 batch'"),
        newsUrl: z.string().url().optional(), newsDate: z.string().optional().describe("YYYY-MM-DD"),
        fit: z.number().int().min(0).max(100).describe(`How good a place for ${config.owner} to approach, from their profile`),
        why: z.string().min(10).max(500).describe("Why it fits (or doesn't), in one or two sentences"),
        applyHow: z.string().min(5).max(300).describe("How to apply there: 'Careers page, 3 roles open', 'Ashby board', 'No openings listed: write to the founders', 'Email jobs@acme.com'"),
        applyUrl: z.string().url().optional().describe("The careers page or board"),
        board: z.string().regex(/^(greenhouse|ashby|lever):[\w.-]+$/).optional().describe("If its jobs are on Greenhouse, Ashby or Lever: 'ashby:acme' (the slug in the board's URL)"),
        roles: z.array(Role).max(20).optional().describe("Open roles that could suit them"),
      },
      async (i) => {
        const { company, added } = saveCompany({
          name: i.name, website: i.website, what: i.what, location: i.location, found: i.found, news: i.news, newsUrl: i.newsUrl, newsDate: i.newsDate,
          fit: i.fit, why: i.why, apply: { how: i.applyHow, url: i.applyUrl, board: i.board, roles: i.roles ?? [] }, foundBy: employee.name,
        });
        return text(`${added ? "Added" : "Updated"} ${company.name} (${company.id}).`);
      }),
    tool("company_people",
      `Add the people who decide at a company already on the list (founders, CEO, CTO, head of design or hiring): name, title and email. ` +
        `An email must be one published somewhere public (their site, the company's site, a press release, a talk, a public profile): give where. ` +
        `If there's none, you may give the company's address pattern as a guess (emailSource "guess") only when another real address at that domain shows the pattern. Never invent one otherwise.`,
      {
        website: z.string().min(4),
        people: z.array(z.object({
          name: z.string().min(2), title: z.string().min(2),
          email: z.string().email().optional(), emailSource: z.enum(["public", "guess"]).optional(),
          where: z.string().url().optional().describe("Where you found the email (or the person)"),
          linkedin: z.string().url().optional(),
        })).min(1).max(10),
      },
      async ({ website, people }) => {
        const c = savePeople(website, people.map((p) => ({ ...p, emailSource: p.email ? p.emailSource ?? "public" : undefined })));
        return text(c ? `${c.name}: ${c.people.length} people now.` : "That company isn't on the list: add it with company_save first.");
      }),
    tool("companies_list", "The Companies list, newest first (optionally one status: new, interested, reached out, replied, skipped).",
      { status: z.enum(COMPANY_STATUSES as [CompanyStatus, ...CompanyStatus[]]).optional(), limit: z.number().int().min(1).max(200).optional() },
      async ({ status, limit }) => text(companiesText({ status, limit }))),
  ];
}

/** Suggestions for the map of the owner (career/about.ts): kept only when the owner keeps them. */
function aboutTools(employee: Employee) {
  if (!employee.capabilities.includes("about")) return [];
  return [
    tool("about_suggest",
      `Suggest something for ${config.owner}'s map (Career page): a strength, a skill (or a new one they're picking up), how they work, a personality trait, a value, a story worth telling, an interest, a goal. ` +
        `Only what you've seen real evidence of; give it. ${config.owner} keeps or drops each one.`,
      { kind: z.enum(ABOUT_KIND_IDS), text: z.string().min(3).max(200), evidence: z.string().min(5).max(300), learned: z.string().optional().describe("For a new skill: YYYY-MM") },
      async (i) => text(addAbout(i, employee.name, false))),
  ];
}

/**
 * Before a member's screen action: the owner's say (asked once per task, by the crew policy's "screen" action), then
 * waiting for the screen to be free (one member, owner away, Genesis not on it). A string: don't act, and why.
 */
async function screenGate(employee: Employee, run: Run, signal?: AbortSignal): Promise<string | null> {
  const verdict = policyFor(employee).screen;
  if (verdict === "never") return `${config.owner} doesn't let the crew use the screen. Do what you can without it and say what's left in your report.`;
  if (verdict === "ask" && !run.screenApproved) {
    if (!run.proposals.some((p) => p.tool === SCREEN_GRANT)) {
      const task = run.task.length > 140 ? `${run.task.slice(0, 137)}…` : run.task;
      const detail = task; // the question says the rest
      run.proposals.push({ id: randomUUID().slice(0, 8), tool: SCREEN_GRANT, input: {}, detail,
        question: `May ${employee.name} use your screen (it clicks and types in your apps, only while you're away) for: “${task}”?`, status: "pending" });
      run.actions = [...(run.actions ?? []), { at: new Date().toISOString(), tool: SCREEN_GRANT, kind: "screen", outcome: "held", detail }];
      saveRun(run);
    }
    return `Held for ${config.owner}'s yes: using the screen needs it, once per task. Stop now; in your report, say what you need the screen for. If they agree, you'll be started again with it.`;
  }
  const why = await takeScreen(run, employee.name, signal ?? new AbortController().signal, (w) => {
    run.screenWaiting = w ? `Waiting to use the screen: ${w.replace("the owner", config.owner)}` : undefined;
    saveRun(run);
    emit(run);
  });
  return why;
}

/** Open an app in the background (open -g -a). */
export async function openApp(app: string): Promise<string> {
  if (!/^[\p{L}\p{N} .&'+()-]{1,80}$/u.test(app)) return `“${app}” isn't an app name.`;
  try {
    await promisify(execFile)("open", ["-g", "-a", app], { timeout: 15_000 });
    return `Opened ${app}.`;
  } catch {
    return `Couldn't open “${app}”: no app by that name on this Mac.`;
  }
}

function allowedTools(employee: Employee): string[] {
  return [...new Set([
    "mcp__staff__note",
    ...employee.capabilities.flatMap((c) => CAPABILITIES[c]?.tools ?? []),
    // Asking for a yes is always allowed (the asking itself changes nothing).
    ...(browses(employee) ? ["mcp__staff__request_submit"] : []),
    ...(browsesOnScreen(employee) ? ["mcp__staff__open_chrome"] : []),
  ])];
}

/**
 * The employee's own gate, separate from Genesis's: its capabilities run without asking (they're allowedTools);
 * everything else is refused. "Always" answers in data/allowed.json are never consulted here.
 */
/** Every read-only tool an employee could be given: asking for one of these without the capability is just refused. */
const READ_TOOLS = new Set<string>(Object.values(CAPABILITIES).flatMap((c) => c.tools));
const MAX_PROPOSALS = 5;

/** "2026-11-24T19:00:00" → "Tue 24 Nov, 19:00" (the owner's local time, as the calendar tools take it). */
function when(start?: string, end?: string): string {
  const parse = (t?: string) => t?.match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})/);
  const a = parse(start);
  if (!a) return start ?? "";
  const day = new Date(Date.UTC(+a[1], +a[2] - 1, +a[3])).toLocaleDateString("en-GB", { timeZone: "UTC", weekday: "short", day: "numeric", month: "short" });
  const b = parse(end);
  const sameDay = b && b[1] === a[1] && b[2] === a[2] && b[3] === a[3];
  return `${day}, ${a[4]}:${a[5]}${b ? (sameDay ? `–${b[4]}:${b[5]}` : ` to ${end}`) : ""}`;
}

/** Something an employee wants done in the owner's name, in words: who it goes to, what it says. */
export function describeProposal(toolName: string, input: Record<string, any>): string {
  const t = toolName.replace(/^mcp__claude_ai_/, "");
  const list = (v: unknown) => (Array.isArray(v) ? v.join(", ") : String(v ?? ""));
  if (/^Gmail__(send_message|reply|forward)$/.test(t)) {
    const to = list(input.to ?? input.recipients);
    const body = String(input.body ?? input.message ?? input.text ?? "").replace(/\s+/g, " ").slice(0, 400);
    const verb = t.endsWith("reply") ? "Reply" : t.endsWith("forward") ? "Forward" : "Email";
    return `${verb}${to ? ` to ${to}` : ""}${input.subject ? `: “${input.subject}”` : ""}${body ? ` — ${body}` : ""}`;
  }
  if (/^Gmail__(create_draft|update_draft)$/.test(t)) return `Draft email${input.to ? ` to ${list(input.to)}` : ""}${input.subject ? `: “${input.subject}”` : ""}`;
  if (/^Google_Calendar__(create_event|update_event)$/.test(t)) {
    const who = list(input.attendees?.map?.((a: any) => a.email ?? a) ?? input.attendeeEmails ?? "");
    return `${t.endsWith("create_event") ? "Book" : "Change"} “${input.summary ?? input.title ?? "event"}”${input.startTime ? `, ${when(input.startTime, input.endTime)}` : ""}${who ? `, inviting ${who}` : ""}`;
  }
  if (t === "Google_Calendar__delete_event") return `Cancel calendar event ${input.eventId ?? ""}`;
  return describeTool(toolName, input);
}

/** Something a crew member wants done, as the plain yes/no question the owner answers. */
export function proposalQuestion(toolName: string, input: Record<string, any>, detail = describeProposal(toolName, input)): string {
  const t = toolName.replace(/^mcp__claude_ai_/, "");
  const list = (v: unknown) => (Array.isArray(v) ? v.join(", ") : String(v ?? ""));
  const to = list(input.to ?? input.recipients);
  const subject = input.subject ? `: “${input.subject}”` : "";
  if (t === "Gmail__send_message") return `Send this email${to ? ` to ${to}` : ""}${subject}?`;
  if (t === "Gmail__reply") return `Send this reply${to ? ` to ${to}` : ""}${subject}?`;
  if (t === "Gmail__forward") return `Forward this email${to ? ` to ${to}` : ""}?`;
  if (/^Gmail__(create_draft|update_draft)$/.test(t)) return `Save a draft email${to ? ` to ${to}` : ""}${subject}?`;
  if (/^Gmail__trash_(thread|message)$/.test(t)) return "Move this email to the Trash?";
  if (/^Google_Calendar__(create_event|update_event)$/.test(t)) {
    const who = list(input.attendees?.map?.((a: any) => a.email ?? a) ?? input.attendeeEmails ?? "");
    const what = `“${input.summary ?? input.title ?? "the event"}”`;
    const at = input.startTime ? `, ${when(input.startTime, input.endTime)}` : "";
    return t.endsWith("create_event") ? `Book ${what}${at}${who ? `, inviting ${who}` : ""}?` : `Change ${what}${at ? ` to${at.slice(1)}` : ""}?`;
  }
  if (t === "Google_Calendar__delete_event") return "Cancel this calendar event?";
  if (t === "Google_Calendar__respond_to_event") return `Answer the invitation with “${input.response ?? input.responseStatus ?? "yes"}”?`;
  if (t === "Google_Drive__share_file") return `Share this file${to || input.emailAddress ? ` with ${to || input.emailAddress}` : ""}?`;
  if (toolName === "Write") return `Create ${String(input.file_path ?? "").split("/").pop()} in the project folder?`;
  if (toolName === "Edit") return `Change ${String(input.file_path ?? "").split("/").pop()} in the project folder?`;
  if (toolName === OPEN_APP) return `Open ${input.app ?? "the app"}?`;
  if (classify(toolName) === "pay") return `Pay for this? ${detail}`;
  return `Go ahead with this? ${detail}`;
}

/**
 * The employee's own gate, separate from Genesis's. Its capabilities run without asking (they're allowedTools).
 * Something done in the owner's name (a connector tool that changes things: send, book, share…) is held as a
 * proposal with its exact input, for the owner to approve. Anything else is refused. "Always" answers given to
 * Genesis (data/allowed.json) are never consulted here.
 */
const CREATE_FILE = "mcp__claude_ai_Google_Drive__create_file";

/**
 * A report saved as a Google Doc, kept private: always in the owner's own Drive (any folder is dropped: a shared
 * folder would share it), text or markdown only (Drive turns it into a Doc). null if it isn't that.
 */
export function privateDoc(input: Record<string, unknown>): Record<string, unknown> | null {
  const type = String(input.contentMimeType ?? "");
  if (typeof input.title !== "string" || typeof input.textContent !== "string") return null;
  if (!/^text\/(markdown|plain)$/.test(type) || input.base64Content || input.content) return null;
  return { title: input.title.slice(0, 200), textContent: input.textContent, contentMimeType: type };
}

export function employeeGate(run: Run, employee: Employee): CanUseTool {
  const policy = policyFor(employee);
  const log = (toolName: string, kind: CrewAction["kind"], outcome: CrewAction["outcome"], detail: string) => {
    run.actions = [...(run.actions ?? []), { at: new Date().toISOString(), tool: toolName, kind, outcome, detail }];
    saveRun(run);
  };
  const refuse = (toolName: string, kind: CrewAction["kind"] | null, message: string) => {
    run.denied.push(describeTool(toolName, {}));
    if (kind) log(toolName, kind, "refused", message);
    return { behavior: "deny" as const, message };
  };
  return async (toolName, input) => {
    if (toolName === CREATE_FILE && employee.capabilities.includes("docs")) {
      const doc = privateDoc(input as Record<string, unknown>);
      if (doc) {
        run.docs = [...(run.docs ?? []), String(doc.title)];
        return { behavior: "allow", updatedInput: doc };
      }
      run.denied.push(describeTool(toolName, input));
      return { behavior: "deny", message: "Save a doc with just title, textContent (markdown) and contentMimeType \"text/markdown\"; nothing else." };
    }
    // Its own browser: clicking and typing on pages. Paying, deleting, sending or booking on a site follows the policy;
    // a yes can't be carried out later in a browser, so a held action stops here and goes in the report instead.
    if (isBrowserTool(toolName)) {
      if (!employee.capabilities.includes("browser")) return refuse(toolName, null, "You don't have a browser.");
      const act = browserAction(toolName, input as Record<string, unknown>);
      const what = describeTool(toolName, input);
      if (act === "never") return refuse(toolName, "other", "Not in the browser: no running code in pages and no files from the Mac.");
      // What's being clicked or typed into has to be named, so it can be checked (paying, deleting, sending, booking).
      const named = (input as Record<string, unknown>).element || Array.isArray((input as Record<string, unknown>).fields) || toolName.endsWith("press_key");
      if (!named) {
        return { behavior: "deny" as const, message: "Say what you're acting on: add element, its name as the snapshot shows it (e.g. \"Search textbox\"), then try again." };
      }
      if (act === "browse") return { behavior: "allow", updatedInput: input }; // just using the site
      // The owner said yes to submitting one form: this run may send (submit) it. Paying, deleting and booking still can't.
      if (act === "send" && run.submitGrant) {
        log(toolName, act, "done", `${what} (approved: ${run.submitGrant.title})`);
        return { behavior: "allow", updatedInput: input };
      }
      // Submitting a form: never straight away; request_submit asks the owner (one request per form), and a yes starts it again.
      if (act === "send" && policy.send !== "allow") {
        return refuse(toolName, act,
          `Don't submit it now. If it's a form you've prepared (an application), call request_submit for it, leave it unsubmitted and carry on with the next one. ` +
            `Otherwise say in your report what you'd have sent and why.`);
      }
      const verdict: Verdict = LOCKED.includes(act) ? "ask" : policy[act];
      if (verdict === "allow") {
        log(toolName, act, "done", what);
        return { behavior: "allow", updatedInput: input };
      }
      if (verdict === "never") return refuse(toolName, act, `${config.owner} doesn't let the crew do that. Don't try another way; say in your report what you'd have done.`);
      run.needsOwner = true;
      return refuse(toolName, act,
        `That needs ${config.owner}'s yes first, and it can't be done for you later in a browser. Stop here: leave the page as it is, ` +
          `and in your report say exactly what you'd click or send, where, and why (Needs ${config.owner}: yes).`);
    }
    const kind = classify(toolName);
    const fields = input as Record<string, unknown>;
    // Reading inside the project's folder (a member without "Read files" still reads what the others made).
    if (run.projectFolder && ["Read", "Glob", "Grep"].includes(toolName)) {
      const where = fields.file_path ?? fields.path;
      if (where === undefined || where === "" || insideProjects(where, run.projectFolder) || resolvesTo(where, run.projectFolder)) {
        return { behavior: "allow", updatedInput: input };
      }
      return refuse(toolName, null, `Only inside the project folder: ${run.projectFolder}.`);
    }
    if (kind === "local" || kind === "read" || READ_TOOLS.has(toolName)) {
      run.denied.push(describeTool(toolName, input));
      return {
        behavior: "deny",
        message: `You can't use that. You can only use the tools you were given. If ${config.owner} needs to do something, say so in your report.`,
      };
    }
    // Files and apps: only with the capability (the tools exist only then), and files only inside the project folder.
    if ((kind === "files" || kind === "apps") && !gatedTools(employee, run).includes(toolName)) {
      return refuse(toolName, kind, "You weren't given that. Say in your report what you'd have done.");
    }
    const path = fields.file_path ?? fields.notebook_path;
    if (kind === "files" && run.projectFolder && !insideProjects(path, run.projectFolder)) {
      return refuse(toolName, kind, `In this project you can only create and edit files inside ${run.projectFolder}. Use a full path in there.`);
    }
    if (kind === "files" && !insideProjects(path)) {
      return refuse(toolName, kind, `You can only create and edit files inside ${projectsFolder()} (your folder: ${memberFolder(employee.name)}). Use a full path in there.`);
    }
    // Deleting and paying always wait for a yes, whatever the settings say (they're normalised that way too).
    const verdict: Verdict = kind === "other" || LOCKED.includes(kind) ? "ask" : policy[kind];
    const detail = kind === "files" ? `${toolName === "Write" ? "Write" : "Edit"} ${String(path)}` : describeProposal(toolName, input as Record<string, any>);
    if (verdict === "never") {
      return refuse(toolName, kind, `${config.owner} doesn't let the crew do that. Don't try another way; say in your report what you'd have done.`);
    }
    if (verdict === "allow") {
      log(toolName, kind, "done", detail);
      return { behavior: "allow", updatedInput: input };
    }
    if (run.proposals.length >= MAX_PROPOSALS) {
      return refuse(toolName, kind, "You've already asked for as much as one run may. Say the rest in your report.");
    }
    run.proposals.push({
      id: randomUUID().slice(0, 8), tool: toolName, input: input as Record<string, unknown>, detail,
      question: proposalQuestion(toolName, input as Record<string, any>, detail), status: "pending",
    });
    log(toolName, kind, "held", detail);
    return {
      behavior: "deny",
      message: `Held for ${config.owner}'s approval: it will happen only if they approve it, exactly as you wrote it. Don't retry it or try another way. Say in your report what you proposed and why.`,
    };
  };
}

/** The folder itself (Glob/Grep may search it as a whole). */
const resolvesTo = (where: unknown, folder: string) =>
  typeof where === "string" && isAbsolute(where) && resolve(where) === resolve(folder);

export function systemPrompt(employee: Employee, run?: Run): string {
  const now = new Date().toLocaleString("en-GB", { timeZone: config.timezone, weekday: "long", day: "numeric", month: "long", year: "numeric", hour: "2-digit", minute: "2-digit" });
  const notes = existsSync(notesFile(employee.id)) ? readFileSync(notesFile(employee.id), "utf8").trim().split("\n").slice(-60).join("\n") : "";
  return [
    `You are ${employee.name}, a member of ${config.owner}'s crew of AI helpers. You work in the background for ${config.owner}, alongside ${config.name}, their main assistant, who leads the crew.`,
    `Your role: ${employee.role}`,
    `Standing instructions from ${config.owner}:\n${employee.instructions.trim() || "(none)"}`,
    ...(playbookText(employee.id) ? [playbookText(employee.id)] : []),
    `What ${config.name} knows about ${config.owner} (for context only):\n${readMemory().trim() || "(nothing yet)"}`,
    ...(employee.capabilities.includes("resume")
      ? [hasProfile()
          ? [resumesForWriting(config.owner), aboutText(), bioText()].filter(Boolean).join("\n\n")
          : `${config.owner} hasn't added their resume yet (Career page). Judge fit from what you know about them above, and say in your report that the resume would help.`]
      : []),
    `Your notes from earlier runs:\n${notes || "(none yet)"}`,
    ...(employee.sources?.length
      ? [`Sources ${config.owner} wants you to check every run (as well as any others you find useful):\n${employee.sources.map((s) => `- ${s}`).join("\n")}`]
      : []),
    ...(run?.trigger === "schedule" && notes
      ? [`This is a scheduled run, with nobody to prompt you: start from your notes. First pick up what they say was left for next time (gaps, sources not yet checked, things to follow up), then do the rest of your job. Before you finish, note what's left for next time.`]
      : []),
    [
      `How you work:`,
      `- Nobody answers questions while you work. Make sensible assumptions and say what you assumed.`,
      `- Use the tools you have, nothing else. Never try to work around a tool you can't use or something you're not allowed to do.`,
      describePolicy(policyFor(employee), { files: gatedTools(employee, run).includes("Write"), apps: gatedTools(employee, run).includes(OPEN_APP), screen: employee.capabilities.includes("screen") })
        .split("\n").map((l) => `- ${l}`).join("\n"),
      `- Something held for a yes isn't done: it's done exactly as you wrote it only if ${config.owner} approves, so get it right first time (recipients, wording, times), call it once, and say in your report what you proposed and why.`,
      ...(run?.projectFolder
        ? [`- This is a project: everything you make goes in its folder, ${run.projectFolder} (full paths; subfolders are fine). Read what the others made there first. You can't touch anything outside it.`]
        : gatedTools(employee).includes("Write")
        ? [`- Your working folder is ${memberFolder(employee.name)} (create it with your first file). Use full paths. Files you make go there, or elsewhere inside ${projectsFolder()} when the task says so; never outside it.`]
        : []),
      ...(employee.capabilities.includes("browser")
        ? [`- You have your own web browser, in the background (the browser_ tools: navigate, then snapshot to see the page and its element refs, then click or type by ref). It's separate from ${config.owner}'s browser and signed in only where ${config.owner} signed it in. Use it for sites that need clicking, forms or a login; for plain reading, WebFetch is quicker. Paying, deleting, sending and booking on a site follow the rules above: if one is stopped for a yes, leave the page and say in your report exactly what you'd do.`]
        : []),
      ...(browsesOnScreen(employee)
        ? [`- For websites you use ${config.owner}'s own Google Chrome on the screen, in their “${chromeProfileName(employee.chromeProfile)}” profile, already signed in where they are. Open pages with open_chrome (a new window of that profile), then look, screen_elements (app "Google Chrome"), press, set_text, scroll. Stay in the windows you opened: never touch their other windows, tabs or profiles, never change settings or sign out, and close your windows (cmd+w) when you're done.`]
        : []),
      ...(browses(employee) && !run?.submitGrant
        ? [`- Never submit a form yourself (an application, a sign-up). When one is filled in and ready, call request_submit once for it (what it is, the pay, why it fits, its link) and leave it unsubmitted; ${config.owner} answers each on their phone, and on a yes you're started again to submit it.`]
        : []),
      ...(run?.submitGrant
        ? [`- ${config.owner} approved submitting one form: "${run.submitGrant.title}" (${run.submitGrant.url}). Submit that one only; anything else to submit still needs a request.`]
        : []),
      ...(employee.capabilities.includes("ledger")
        ? [`- You keep a record of what you've seen and done (ledger_check, ledger_record, ledger_list), kept between runs. Check every item against it before working on it, skip what's there, and record everything you look at (seen, skipped and why, preparing, applied) so no run ever repeats one.`]
        : []),
      ...(employee.capabilities.includes("companies")
        ? [`- You add to ${config.owner}'s Companies list on the Career page (companies_check, company_save, company_people, companies_list), kept between runs. Check every company first and don't redo one already there unless there's news. Use each company's own site for how to apply (careers page, its Greenhouse, Ashby or Lever board, an email). For people, only public sources: no sign-ins, no paid lookup sites, never test an address by mailing it. ${config.owner} contacts people themselves; you never do.`]
        : []),
      ...(employee.capabilities.includes("about")
        ? [`- When you see real evidence of something about ${config.owner} (a strength, a new skill, how they work), suggest it for their map with about_suggest. Sparingly: only what's useful for their job search.`]
        : []),
      ...(employee.capabilities.includes("screen")
        ? [`- You can use apps on the Mac's screen (look, screen_elements, press, set_text, click, type_text, press_keys, scroll), one member at a time and only while ${config.owner} is away: your first screen action may wait until then, and if ${config.owner} comes back you wait again. Use it only for what needs a real app; for websites use your browser if you have one. Leave apps as you found them where you can.`]
        : []),
      ...(run?.resumeOf && run.screenApproved
        ? [`- You stopped earlier to ask for the screen, and ${config.owner} said yes. Check what's already done (files, your notes) and carry on from there.`]
        : run?.resumeOf
        ? [`- An earlier go at this task was cut off before it finished (the Mac slept or Genesis restarted). Check what's already there first (files${run.projectFolder ? " in the folder" : ""}, your notes) and carry on from there rather than starting over.`]
        : []),
      `- Keep anything you'll need next time with the note tool (e.g. what you've already reported, so you don't repeat it).`,
      `- Be concrete: names, numbers, dates, links. Don't pad.`,
      ...(employee.capabilities.includes("docs")
        ? [`- For a longer piece of work (over about 300 words, or when asked for a document), save it as a Google Doc: call ${CREATE_FILE} with just title, textContent (markdown) and contentMimeType "text/markdown". It stays private in ${config.owner}'s Drive. Put the doc's link (from the result's webViewLink or id) in your report, and keep the report itself to the gist.`]
        : []),
      `- ${config.owner}'s local time is ${now} (${config.timezone}). Their currency is ${currencyText()}.`,
    ].join("\n"),
    ...(run?.brief ? [run.brief] : []),
    [
      `End with your report in exactly this format:`,
      `Summary: <one sentence under 25 words, for a notification>`,
      `Needs ${config.owner}: <yes or no; yes only if they need to decide or do something>`,
      ...(run?.projectFolder
        ? [
            `Done: <one line: what you delivered, with the file names>`,
            `Next: <one line for the next member: what to build on, what to watch out for>`,
            `Decisions: <one line: choices you made that others should keep to, or "none">`,
            `Question: <only if you truly can't go on without ${config.owner}'s answer: the question, in one line; otherwise "none">`,
          ]
        : []),
      `---`,
      `<the full report in markdown, as short as it can be while complete>`,
    ].join("\n"),
  ].join("\n\n");
}

/** Pull Summary / Needs / report out of the final message (lenient: a missing format still gives a report). */
/** A project member's hand-off lines (Done / Next / Decisions / Question), or undefined if there are none. */
export function parseHandoff(raw: string): Handoff | undefined {
  const head = raw.split(/^\s*---+\s*$/m)[0];
  const line = (name: string) => head.match(new RegExp(`^\\s*\\**${name}:?\\**:?\\s*(.+)$`, "im"))?.[1]?.replace(/\*+$/, "").trim() ?? "";
  const done = line("Done");
  const next = line("Next");
  const decisions = line("Decisions");
  const q = line("Question");
  if (!done && !next && !decisions && !q) return undefined;
  const question = q && !/^(none|no|n\/a|-)\.?$/i.test(q) ? q : undefined;
  return { done, next, decisions: /^(none|-)\.?$/i.test(decisions) ? "" : decisions, ...(question ? { question } : {}) };
}

export function parseReport(raw: string): { summary: string; needsOwner: boolean; report: string } {
  const summary = raw.match(/^\s*\**Summary:?\**:?\s*(.+)$/im)?.[1]?.trim() ?? "";
  const needsOwner = /^\s*\**Needs [^:\n]*:?\**:?\s*\**yes/im.test(raw);
  const split = raw.split(/^\s*---+\s*$/m);
  const report = (split.length > 1 ? split.slice(1).join("\n---\n") : raw).trim();
  return { summary: summary || report.split("\n").find((l) => l.trim())?.replace(/^[#*\s-]+/, "").slice(0, 160) || "", needsOwner, report };
}

/** Run one task to the end and save the run. Never throws: failures are recorded on the run. */
export async function execute(employee: Employee, run: Run, onUpdate: (run: Run) => void = () => {}): Promise<Run> {
  const limits = { ...DEFAULT_LIMITS, ...employee.limits };
  run.status = "running";
  run.startedAt = new Date().toISOString();
  run.model = employee.model || DEFAULT_MODEL;
  saveRun(run);
  onUpdate(run);
  const browsing = employee.capabilities.includes("browser");
  if (browsing && browserShown(employee.id)) {
    run.status = "failed";
    run.summary = run.error = "Its browser is open for you to sign in. Close that window, then try again.";
    run.endedAt = new Date().toISOString();
    saveRun(run);
    onUpdate(run);
    return run;
  }
  if (browsing) await ensureBrowser().catch(() => undefined); // the first time: downloads its browser (~100 MB)

  const connectors = needsConnectors(employee);
  async function* prompt(): AsyncIterable<SDKUserMessage> {
    // claude.ai connectors (Gmail, Calendar, Drive) load a few seconds after a session starts: wait for them, but only
    // for members who use them (the others run without them).
    if (connectors) await wait(6_000);
    yield { type: "user", message: { role: "user", content: run.task }, parent_tool_use_id: null };
  }

  const abort = new AbortController();
  aborters.set(run.id, abort);
  let timedOut = false;
  let slept = false;
  // The limit counts time the Mac is awake. A process frozen by sleep resumes with a big jump in the clock: that's
  // the Mac sleeping mid-run (it happened at a 07:36 dark wake), not the work taking too long.
  let active = 0;
  // Waiting for the owner to step away from the Mac (screen work) doesn't count, up to MAX_SCREEN_WAIT.
  let waited = 0;
  let waitedTooLong = false;
  let last = Date.now();
  const timer = setInterval(() => {
    const now = Date.now();
    const gap = now - last;
    last = now;
    if (gap > 60_000) {
      slept = true;
      return abort.abort();
    }
    if (run.screenWaiting) {
      waited += gap;
      if (waited > MAX_SCREEN_WAIT) {
        waitedTooLong = timedOut = true;
        abort.abort();
      }
      return;
    }
    active += gap;
    if (active > limits.maxMinutes * 60_000) {
      timedOut = true;
      abort.abort();
    }
  }, 5_000);
  let final = "";
  try {
    for await (const msg of query({
      prompt: prompt(),
      options: {
        cwd: run.projectFolder ?? HOME,
        model: run.model,
        systemPrompt: systemPrompt(employee, run),
        settingSources: [],
        ...(connectors ? {} : { settings: { disableClaudeAiConnectors: true } }),
        tools: BUILT_IN.filter((t) => allowedTools(employee).includes(t) || gatedTools(employee, run).includes(t)),
        allowedTools: allowedTools(employee),
        mcpServers: { staff: staffServer(employee, run, abort.signal), ...(browsing ? { [BROWSER_SERVER]: browserServer(employee.id) } : {}) },
        permissionMode: "default",
        canUseTool: employeeGate(run, employee),
        maxTurns: limits.maxTurns,
        persistSession: false,
        abortController: abort,
      },
    })) {
      if (msg.type === "assistant") {
        for (const block of msg.message.content) {
          if (block.type === "tool_use") run.tools.push(describeTool(block.name, block.input));
        }
      }
      if (msg.type === "rate_limit_event") noteRateLimit(msg.rate_limit_info);
      if (msg.type === "result") {
        run.turns = msg.num_turns;
        run.costUsd = Math.round(msg.total_cost_usd * 10_000) / 10_000;
        run.tokens = { input: (msg.usage.input_tokens ?? 0) + (msg.usage.cache_read_input_tokens ?? 0) + (msg.usage.cache_creation_input_tokens ?? 0), output: msg.usage.output_tokens ?? 0 };
        if (msg.subtype === "success" && !msg.is_error) final = msg.result;
        else run.error = msg.subtype === "error_max_turns" ? `Stopped after ${limits.maxTurns} steps (its limit).` : failureText(msg as { subtype: string; is_error?: boolean; result?: string });
        break;
      }
    }
  } catch (err) {
    run.error = stoppedByOwner.has(run.id) ? "Stopped by you." : slept ? "The Mac went to sleep while it was working." : waitedTooLong ? `${config.owner} wasn't away from the Mac for ${MAX_SCREEN_WAIT / 3600_000} hours, so it couldn't use the screen.` : timedOut ? `Stopped after ${limits.maxMinutes} minutes (its limit).` : (err as Error).message;
  } finally {
    clearInterval(timer);
    aborters.delete(run.id);
    releaseScreen(run.id);
    delete run.screenWaiting;
  }
  const ownerStopped = stoppedByOwner.delete(run.id);

  if (final) {
    const { summary, needsOwner, report } = parseReport(final);
    if (run.projectFolder) run.handoff = parseHandoff(final);
    run.summary = summary;
    run.needsOwner = needsOwner;
    run.report = report;
  }
  run.status = ownerStopped || timedOut || slept ? "interrupted" : final ? (run.proposals.some((p) => p.status === "pending") ? "needs_approval" : "done") : "failed";
  if (ownerStopped) {
    run.error = "Stopped by you.";
    run.summary = "Stopped by you.";
  }
  // Worth trying again: the Mac slept, the network was down, or it never got going (no turns).
  run.retryable = !ownerStopped && run.status !== "done" && run.status !== "needs_approval" &&
    (slept || !run.turns || /fetch failed|network|ENOTFOUND|ECONN|ETIMEDOUT|EAI_AGAIN|socket|offline/i.test(run.error ?? ""));
  run.willRetry = willRetry(run); // decided before it's saved, so a project keeps the step going rather than failing it
  if (!run.summary) run.summary = run.error ?? "Finished without a report.";
  run.endedAt = new Date().toISOString();
  saveRun(run);
  onUpdate(run);
  return run;
}

// ---------- Built-in employees: the inbox watcher and the systems watcher ----------

/**
 * The two background checks Genesis already had (inbox.ts, watch.ts), shown as employees: switched on and off in
 * the dashboard (data/builtins.json, not genesis.config.json, which Settings rewrites), with what they found as runs.
 * They keep their own code and alerts; their runs are a log, already told, and don't count towards employee limits.
 */
export const BUILT_INS = {
  inbox: { id: "builtin-inbox", name: "Inbox watcher" },
  systems: { id: "builtin-systems", name: "Systems watcher" },
} as const;
export type BuiltIn = keyof typeof BUILT_INS;
const BUILTINS_FILE = join(DATA, "builtins.json");
export const isBuiltIn = (employeeId: string) => employeeId.startsWith("builtin-");

export function builtinEnabled(which: BuiltIn): boolean {
  try {
    const state = existsSync(BUILTINS_FILE) ? JSON.parse(readFileSync(BUILTINS_FILE, "utf8")) : {};
    return state?.[which]?.enabled !== false;
  } catch {
    return true;
  }
}

/** Log what a built-in check found, as a finished run. */
export function recordBuiltinRun(which: BuiltIn, summary: string, report: string): Run {
  const b = BUILT_INS[which];
  const now = new Date().toISOString();
  const run: Run = {
    id: newRunId(),
    employeeId: b.id,
    employee: b.name,
    task: SCHEDULED_TASK,
    trigger: "schedule",
    status: "done",
    queuedAt: now,
    startedAt: now,
    endedAt: now,
    summary,
    report,
    tools: [],
    denied: [],
    proposals: [],
    notified: true, // the check tells the owner its own way
  };
  saveRun(run);
  return run;
}

// ---------- Telling the owner ----------

/**
 * Whether the owner hears about a finished run. Asked by voice, chat or Telegram: always (they asked). Needs their
 * approval: always. Started from the dashboard: no (they're looking at it). Scheduled: by the employee's setting
 * ("important" means only when it needs them or didn't finish cleanly).
 */
export function shouldNotify(run: Run, employee?: Employee): boolean {
  if (run.notified || run.willRetry || run.status === "queued" || run.status === "running") return false; // another go is coming
  // They've already approved or declined something on it (so they've seen it): nothing more to say.
  if (run.proposals.some((p) => p.decidedAt)) return false;
  if (run.trigger === "voice" || run.trigger === "chat" || run.trigger === "telegram") return true;
  if (run.status === "needs_approval") return run.proposals.some((p) => p.status === "pending");
  if (run.trigger !== "schedule") return false;
  const notify = employee?.notify ?? "important";
  if (notify === "never") return false;
  if (notify === "always") return true;
  return Boolean(run.needsOwner) || run.status !== "done";
}

/** Mark a run as told (re-read first, so nothing newer on it is overwritten). */
export function markNotified(run: Run) {
  const fresh = readRun(run.employeeId, run.id) ?? run;
  fresh.notified = true;
  saveRun(fresh);
}

// ---------- Approvals: the owner's yes (or no) to something an employee proposed ----------

/** A run by id, whoever's it is (Telegram buttons carry just the run id). */
export function findRun(runId: string): Run | undefined {
  return listRuns(undefined, 1000).find((r) => r.id === runId);
}

/** Everything waiting for the owner's yes, newest first. */
export const pendingProposals = (): { run: Run; proposal: Proposal }[] =>
  listRuns(undefined, 300).flatMap((run) => run.proposals.filter((p) => p.status === "pending").map((proposal) => ({ run, proposal })));

/** Same JSON, whatever the key order. */
function canonical(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
  if (v && typeof v === "object") {
    return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonical((v as Record<string, unknown>)[k])}`).join(",")}}`;
  }
  return JSON.stringify(v);
}

let deciding: Promise<unknown> = Promise.resolve();

/**
 * The owner approves or declines a proposal (dashboard, Telegram or voice). Approving runs a tiny session that may
 * call exactly that tool with exactly that input, once; anything else is refused. Resolves to what happened.
 */
export function decideProposal(runId: string, proposalId: string, decision: "approve" | "decline", why = ""): Promise<string> {
  const job = deciding.then(() => decide(runId, proposalId, decision, why));
  deciding = job.catch(() => undefined);
  return job;
}

async function decide(runId: string, proposalId: string, decision: "approve" | "decline", why = ""): Promise<string> {
  const run = findRun(runId);
  const p = run?.proposals.find((x) => x.id === proposalId);
  if (!run || !p) return "I can't find that request any more.";
  if (p.status !== "pending") return `That was already ${p.status}.`;
  p.decidedAt = new Date().toISOString();
  const grant = p.tool === SUBMIT_GRANT ? (p.input as { key: string; title: string; url: string; pay?: string }) : undefined;
  if (decision === "decline") {
    p.status = "declined";
    p.result = why.trim() ? `Declined: ${why.trim()}` : "Declined.";
    if (grant) recordLedger(run.employeeId, grant.key, { status: "declined", details: why.trim() || undefined });
  } else if (grant) {
    // Yes to one form: the member starts again to submit exactly that one.
    const e = readEmployees().find((x) => x.id === run.employeeId);
    if (e) {
      enqueue(e,
        `${config.owner} said yes: submit the application for "${grant.title}" (${grant.url}). Open it, check what you prepared is still there ` +
          `(fill it in again if not), submit it, and record it as applied in your record. Submit nothing else. If it can't be submitted ` +
          `(it closed, it needs something only ${config.owner} can do, like a live interview), record why and say so.`,
        run.trigger, { submitGrant: { key: grant.key, title: grant.title, url: grant.url } });
      recordLedger(e.id, grant.key, { status: "approved" });
    }
    p.status = e ? "done" : "failed";
    p.result = e ? `${e.name} is submitting it now.` : "That crew member no longer exists.";
  } else if (p.tool === SCREEN_GRANT) {
    // Yes to the screen: the same task starts again, with the screen, carrying on what this run began.
    const e = readEmployees().find((x) => x.id === run.employeeId);
    if (e) {
      enqueue(e, run.task, run.trigger, {
        screenApproved: true, resumeOf: run.id,
        ...(run.projectId ? { projectId: run.projectId, stepId: run.stepId, projectFolder: run.projectFolder, brief: run.brief } : {}),
      });
    }
    p.status = e ? "done" : "failed";
    p.result = e ? `${e.name} starts again, with the screen (once you're away from the Mac).` : "That crew member no longer exists.";
  } else {
    p.status = "approved";
    saveRun(run);
    emit(run);
    const { ok, result } = await carryOut(p);
    p.status = ok ? "done" : "failed";
    p.result = result;
  }
  if (run.status === "needs_approval" && !run.proposals.some((x) => x.status === "pending" || x.status === "approved")) {
    run.status = "done";
    // The employee's own summary said it was waiting for a yes; now say what happened.
    run.summary = p.status === "declined" ? `You declined: ${p.detail}` : p.status === "done" ? `Done after your yes: ${p.detail}` : `Your yes didn't go through: ${p.detail}`;
  }
  saveRun(run);
  emit(run);
  if (decision === "decline") {
    // Why they said no teaches the member for next time (only lasting preferences are kept).
    const member = why.trim() ? readEmployees().find((e) => e.id === run.employeeId) : undefined;
    const lesson = member ? await teach(member, "decline", why, p.detail, run.task.slice(0, 80)) : undefined;
    const learned = member && lesson?.added.length ? ` ${member.name} will keep this in mind: ${lesson.added.map((r) => r.text).join(" ")}` : "";
    return `Declined: ${p.detail.replace(/[.!?]?$/, ".")}${learned}`;
  }
  return p.status === "done" ? `Done. ${p.result}` : `That didn't go through: ${p.result}`;
}

/** Do exactly the approved action, once. */
async function carryOut(p: Proposal): Promise<{ ok: boolean; result: string }> {
  if (FILE_TOOLS.has(p.tool) || p.tool === OPEN_APP) return carryOutHere(p);
  let allowed = false;
  let ran = false;
  let error = "";
  let final = "";
  const calls = new Set<string>();
  async function* prompt(): AsyncIterable<SDKUserMessage> {
    await wait(6_000); // the connectors load a few seconds after the session starts
    yield {
      type: "user",
      message: {
        role: "user",
        content: `Call ${p.tool} exactly once with exactly this input, unchanged:\n${JSON.stringify(p.input)}\nThen reply with one short sentence saying what happened.`,
      },
      parent_tool_use_id: null,
    };
  }
  try {
    for await (const msg of query({
      prompt: prompt(),
      options: {
        cwd: HOME,
        model: DEFAULT_MODEL,
        systemPrompt: `You carry out one action ${config.owner} has approved. Call the tool you're given once, with the input exactly as given. Do nothing else.`,
        settingSources: [],
        tools: [],
        allowedTools: [],
        permissionMode: "default",
        maxTurns: 4,
        persistSession: false,
        canUseTool: async (toolName, input) => {
          if (!allowed && toolName === p.tool && canonical(input) === canonical(p.input)) {
            allowed = true;
            return { behavior: "allow", updatedInput: input };
          }
          return { behavior: "deny", message: "Only the approved action, exactly as approved, and only once." };
        },
      },
    })) {
      if (msg.type === "assistant") {
        for (const b of msg.message.content) if (b.type === "tool_use" && b.name === p.tool) calls.add(b.id);
      }
      if (msg.type === "user" && Array.isArray(msg.message.content)) {
        for (const b of msg.message.content as any[]) {
          if (b.type !== "tool_result" || !calls.has(b.tool_use_id) || !allowed || ran) continue;
          ran = true;
          if (b.is_error) error = (typeof b.content === "string" ? b.content : (b.content ?? []).map((c: any) => c.text ?? "").join(" ")).slice(0, 300);
        }
      }
      if (msg.type === "rate_limit_event") noteRateLimit(msg.rate_limit_info);
      if (msg.type === "result") {
        if (msg.subtype === "success") final = msg.result;
        break;
      }
    }
  } catch (err) {
    error ||= (err as Error).message;
  }
  if (!ran) return { ok: false, result: error || "It couldn't be done exactly as approved, so nothing was done." };
  if (error) return { ok: false, result: error };
  return { ok: true, result: final.trim() || "Done." };
}

/** An approved file change or app opening: done here in code, exactly as asked (and still only in the folder). */
async function carryOutHere(p: Proposal): Promise<{ ok: boolean; result: string }> {
  const input = p.input as Record<string, any>;
  if (p.tool === OPEN_APP) {
    const result = await openApp(String(input.app ?? ""));
    return { ok: result.startsWith("Opened"), result };
  }
  const file = String(input.file_path ?? "");
  if (!insideProjects(file)) return { ok: false, result: `Not inside ${projectsFolder()}, so nothing was done.` };
  try {
    if (p.tool === "Write") {
      mkdirSync(dirname(file), { recursive: true });
      writeFileSync(file, String(input.content ?? ""));
      return { ok: true, result: `Wrote ${file}.` };
    }
    if (p.tool === "Edit") {
      const before = readFileSync(file, "utf8");
      const old = String(input.old_string ?? "");
      const count = old ? before.split(old).length - 1 : 0;
      if (count === 0 || (count > 1 && !input.replace_all)) return { ok: false, result: `The text to change wasn't found exactly once in ${file}, so nothing was done.` };
      writeFileSync(file, input.replace_all ? before.split(old).join(String(input.new_string ?? "")) : before.replace(old, () => String(input.new_string ?? "")));
      return { ok: true, result: `Edited ${file}.` };
    }
  } catch (err) {
    return { ok: false, result: (err as Error).message };
  }
  return { ok: false, result: "That kind of change can't be carried out here." };
}

// ---------- Schedules, the queue and the limits ----------

/** Scheduled runs missed by more than this (the Mac was asleep or off) are skipped, not run late. */
const CATCH_UP_MS = 12 * 3600_000;
const SCHEDULE_STATE = join(DIR, "schedule.json");
const WEEKDAYS = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"];
export const SCHEDULED_TASK = "It's time for your scheduled run. Do your job as described in your instructions.";

interface EmployeesConfig {
  dailyRuns?: number; // all employees together
  dailyUsd?: number; // all employees together, as the SDK measures it
}

/** Settings → Crew: how many members may work at once (each is its own Claude session), and keeping the Mac awake. */
export function crewWork(): { parallel: number; keepAwake: boolean } {
  refreshConfig();
  const c = (config as unknown as { crew?: { parallel?: number; keepAwake?: boolean } }).crew ?? {};
  const parallel = Number.isInteger(c.parallel) ? Math.min(4, Math.max(1, c.parallel!)) : 2;
  return { parallel, keepAwake: c.keepAwake !== false };
}

/** How many may work at once right now: the setting, or one at a time once usage is past the line (60% by default). */
export function crewCapacity(u = readUsage()): number {
  const top = busiest(u);
  return top && top.percent >= usageConfig().crewOneAtATimeAt ? 1 : crewWork().parallel;
}
const limitsConfig = (): Required<EmployeesConfig> => ({
  dailyRuns: 40,
  dailyUsd: 5,
  ...((config as unknown as { employees?: EmployeesConfig }).employees ?? {}),
});

/** Minutes the time zone is ahead of UTC at this instant. */
function offsetMinutes(at: Date, timeZone: string): number {
  const parts = Object.fromEntries(
    new Intl.DateTimeFormat("en-US", { timeZone, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" })
      .formatToParts(at)
      .map((p) => [p.type, p.value]),
  );
  const asUtc = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute, +parts.second);
  return Math.round((asUtc - at.getTime()) / 60_000);
}

/** That local day (YYYY-MM-DD) at HH:MM in the time zone, as an instant. */
function localTime(day: string, hhmm: string, timeZone: string): Date {
  const [y, m, d] = day.split("-").map(Number);
  const [h, mi] = hhmm.split(":").map(Number);
  const guess = Date.UTC(y, m - 1, d, h, mi);
  return new Date(guess - offsetMinutes(new Date(guess), timeZone) * 60_000);
}

const localDay = (at: Date, timeZone: string) => new Intl.DateTimeFormat("en-CA", { timeZone }).format(at);

/**
 * The most recent moment the schedule asked for a run, at or before now (null: manual, or nothing recent).
 * "every N minutes" counts from the last run: due once N minutes have passed since `last`.
 */
export function latestSlot(s: Schedule | undefined, now: Date, last: Date | undefined, timeZone = config.timezone): Date | null {
  if (!s || s.kind === "manual") return null;
  if (s.kind === "every") {
    const minutes = Math.max(1, s.minutes ?? 60);
    if (!last) return now;
    return last.getTime() + minutes * 60_000 <= now.getTime() ? now : null;
  }
  // Latest first, so the first one at or before now is the most recent slot.
  const times = (s.times?.length ? s.times : [s.time ?? "08:00"]).filter((t) => /^\d{1,2}:\d{2}$/.test(t)).sort().reverse();
  const days = s.kind === "weekly" ? (s.days ?? []).map((d) => d.toLowerCase()) : WEEKDAYS;
  for (let back = 0; back <= 7; back++) {
    const day = localDay(new Date(now.getTime() - back * 86_400_000), timeZone);
    const weekday = WEEKDAYS[new Date(`${day}T12:00:00Z`).getUTCDay()];
    if (!days.includes(weekday)) continue;
    for (const time of times) {
      const slot = localTime(day, time, timeZone);
      if (slot <= now) return slot;
    }
  }
  return null;
}

const readScheduleState = (): Record<string, string> => {
  try {
    return existsSync(SCHEDULE_STATE) ? JSON.parse(readFileSync(SCHEDULE_STATE, "utf8")) : {};
  } catch {
    return {};
  }
};
const writeScheduleState = (s: Record<string, string>) => {
  mkdirSync(DIR, { recursive: true });
  writeFileSync(SCHEDULE_STATE, JSON.stringify(s, null, 2));
};

/** What happens to runs: the engine listens to tell the owner and refresh the dashboard. */
type Listener = (run: Run) => void;
const listeners: Listener[] = [];
export const onRunUpdate = (fn: Listener) => listeners.push(fn);
const emit = (run: Run) => listeners.forEach((fn) => fn(run));

const queue: { employeeId: string; runId: string }[] = [];
const running = new Map<string, Run>(); // run id → run
const aborters = new Map<string, AbortController>(); // run id → its stop switch
const stoppedByOwner = new Set<string>();
const retryTimers = new Map<ReturnType<typeof setTimeout>, Run>(); // timer → the run it's another go at
const stopHooks: (() => void | Promise<void>)[] = [];
/** Also undone by Stop the Crew (the members' browsers, the screen). */
export const onStopCrew = (fn: () => void | Promise<void>) => stopHooks.push(fn);
onStopCrew(closeBrowsers);
onStopCrew(() => releaseScreen());

/**
 * Stop the Crew: everything halts now. Running members are stopped (their runs end as "Stopped by you", with no
 * retry), the queue is cleared, retries waiting to happen are cancelled, and the browsers and screen are let go.
 * A project with a step that was stopped waits, with Try again. Scheduled jobs still come round at their next time.
 */
export async function stopCrew(): Promise<{ stopped: string[]; cleared: number }> {
  const stopped = [...running.values()].map((r) => readEmployees().find((e) => e.id === r.employeeId)?.name ?? r.employeeId);
  for (const [id, abort] of aborters) {
    stoppedByOwner.add(id);
    abort.abort();
  }
  let cleared = 0;
  for (const q of queue.splice(0)) {
    const run = readRun(q.employeeId, q.runId);
    if (run?.status === "queued") {
      cleared++;
      finishEarly(run, "Stopped by you before it started.", "interrupted");
    }
  }
  for (const [t, run] of retryTimers) {
    clearTimeout(t);
    // No other go is coming now: say so, so a project step waiting on it shows as stuck (with Try again), not working.
    run.willRetry = false;
    run.summary = `${run.error ?? "It didn't finish."} Stopped by you before its next try.`;
    saveRun(run);
    emit(run);
  }
  retryTimers.clear();
  await Promise.allSettled(stopHooks.map((fn) => fn()));
  return { stopped, cleared };
}

/** What's working right now (several at once, never two for the same member). */
export const currentRuns = () => [...running.values()];
/** Told how many members are working whenever that changes (the app's floating dots show a small crew cluster). */
const workingListeners: ((n: number) => void)[] = [];
export const onCrewWorking = (fn: (n: number) => void) => workingListeners.push(fn);
const workingChanged = () => workingListeners.forEach((fn) => fn(running.size));

/** Queue a task for an employee. Returns the queued run straight away; it runs when its turn comes. */
export function enqueue(employee: Employee, task: string, trigger: Run["trigger"], extra: Partial<Run> = {}): Run {
  const run = { ...newRun(employee, task, trigger), ...extra };
  saveRun(run);
  queue.push({ employeeId: employee.id, runId: run.id });
  emit(run);
  void pump();
  return run;
}

// ---------- Awake and online: when scheduled work may start, and trying again after a passing failure ----------

/**
 * A Mac asleep with the lid shut still "dark wakes" for a few seconds at a time (maintenance), long enough for the
 * engine to start a run before it freezes again. So scheduled work waits until the Mac has been awake for a while
 * (no big jump between ticks for AWAKE_MS) and the network answers.
 */
const AWAKE_MS = 90_000;
let lastBeat = Date.now();
let awakeSince = Date.now() - AWAKE_MS; // the engine starting counts as awake
let online = true;
let probing = false;

export function heartbeat(now = Date.now()) {
  if (now - lastBeat > 60_000) awakeSince = now; // just woke up
  lastBeat = now;
  if (!probing) {
    probing = true;
    void lookup("api.anthropic.com")
      .then(() => (online = true), () => (online = false))
      .finally(() => (probing = false));
  }
}

export const readyForScheduledWork = (now = Date.now()) => now - awakeSince >= AWAKE_MS && online;

/** For tests: pretend the Mac just woke (or has been awake a while), or the network is down. */
export const wakeForTests = {
  justWoke: () => (awakeSince = lastBeat = Date.now()),
  settled: () => (awakeSince = Date.now() - AWAKE_MS - 1),
  online: (on: boolean) => {
    online = on;
    probing = true; // keep the probe from changing it back during the test
  },
  release: () => (probing = false),
};

const RETRY_MS = () => Number(process.env.GENESIS_RETRY_SECONDS ?? 600) * 1000;
const MAX_ATTEMPTS = 3;

/** Cut off by sleep or a restart (picked up as soon as the Mac is awake), as opposed to a passing failure such as no network. */
const cutOff = (run: Run) => run.status === "interrupted" && !/its limit/.test(run.error ?? "");

/**
 * Whether a run that didn't finish gets another go: cut off by sleep or a restart (any run), or a scheduled run or a
 * project step that failed for a passing reason (no network, DNS).
 */
export const willRetry = (run: Run) =>
  (run.attempt ?? 1) < MAX_ATTEMPTS && Boolean(run.retryable) && (cutOff(run) || run.trigger === "schedule" || run.trigger === "project");

/** How long before another go after a passing failure: a project step (someone's waiting on it) 1 min, then 4; a scheduled run RETRY_MS. */
const retryDelay = (run: Run) => (run.trigger === "project" ? 60_000 * 4 ** ((run.attempt ?? 1) - 1) : RETRY_MS());

/**
 * Another go for a run that didn't finish: as soon as the Mac is awake and online after being cut off (it carries on
 * from what's there), or in a while after a passing failure. The owner only hears if the last try fails.
 */
export function retryLater(employee: Employee, run: Run) {
  if (!run.willRetry) return;
  const attempt = run.attempt ?? 1;
  const soon = cutOff(run);
  run.notified = true; // not worth telling yet
  const delay = soon ? 5_000 : retryDelay(run);
  run.summary = `${run.summary ?? run.error ?? "It didn't finish."} ${soon ? "It picks up again once the Mac is awake." : `Trying again in ${Math.round(delay / 60_000) || 1} min.`}`;
  saveRun(run);
  emit(run);
  const go = () => {
    const e = readEmployees().find((x) => x.id === employee.id);
    if (!e || e.enabled === false) return;
    if (!readyForScheduledWork()) return void schedule(30_000); // still asleep or offline: check again soon
    const carry: Partial<Run> = {
      attempt: attempt + 1,
      resumeOf: soon ? run.id : undefined,
      retryOf: soon ? undefined : run.id,
      ...(run.projectId ? { projectId: run.projectId, stepId: run.stepId, projectFolder: run.projectFolder, brief: run.brief } : {}),
    };
    enqueue(e, run.task, run.trigger, carry);
  };
  const schedule = (ms: number) => {
    const t = setTimeout(() => {
      retryTimers.delete(t);
      go();
    }, ms);
    retryTimers.set(t, run);
  };
  schedule(delay);
}

/** Today's usage, for the limits: runs started today (local day) and what they used. */
export function usageToday(now = new Date()): { runs: number; usd: number; byEmployee: Record<string, number> } {
  const today = localDay(now, config.timezone);
  // Runs from yesterday on (by file name), so this stays cheap however long the history gets.
  const yesterday = newRunId(new Date(now.getTime() - 86_400_000)).slice(0, 8);
  // Only runs that reached Claude count: an attempt cut off by sleep or no network before it started doesn't.
  const started = listRuns(undefined, 1000, yesterday).filter(
    (r) => !isBuiltIn(r.employeeId) && r.startedAt && (r.turns ?? 0) > 0 && localDay(new Date(r.startedAt), config.timezone) === today,
  );
  const byEmployee: Record<string, number> = {};
  for (const r of started) byEmployee[r.employeeId] = (byEmployee[r.employeeId] ?? 0) + 1;
  return { runs: started.length, usd: started.reduce((sum, r) => sum + (r.costUsd ?? 0), 0), byEmployee };
}

/** Why a run can't start now (a limit is reached), or null if it can. */
export function overLimit(employee: Employee, now = new Date()): string | null {
  const { runs, usd, byEmployee } = usageToday(now);
  const cap = limitsConfig();
  const perDay = employee.limits?.runsPerDay ?? DEFAULT_LIMITS.runsPerDay;
  if ((byEmployee[employee.id] ?? 0) >= perDay) return `${employee.name} has used its ${perDay === 1 ? "one run" : `${perDay} runs`} for today.`;
  if (runs >= cap.dailyRuns) return `The crew has used today's ${cap.dailyRuns} runs between them.`;
  if (usd >= cap.dailyUsd) return `The crew has used today's usage allowance ($${cap.dailyUsd} as the SDK measures it).`;
  return null;
}

function finishEarly(run: Run, why: string, status: RunStatus) {
  run.status = status;
  run.summary = run.error = why;
  run.endedAt = new Date().toISOString();
  saveRun(run);
  emit(run);
}

/**
 * Start what can start: up to crewCapacity() runs at once (each a separate Claude process on the owner's
 * subscription), in queue order, never two for the same member (a member waits for its own run to finish).
 * While any run is working, the Mac is kept awake on power (Settings → Crew).
 */
function pump(): void {
  while (running.size < crewCapacity()) {
    const i = queue.findIndex((q) => ![...running.values()].some((r) => r.employeeId === q.employeeId));
    if (i === -1) break;
    const [next] = queue.splice(i, 1);
    const run = readRun(next.employeeId, next.runId);
    const employee = readEmployees().find((e) => e.id === next.employeeId);
    if (!run || run.status !== "queued") continue;
    if (!employee) {
      finishEarly(run, "That crew member no longer exists.", "failed");
      continue;
    }
    // The plan's usage: scheduled runs wait from the pause line; anything asked for still goes until the hard limit.
    const usage = readUsage();
    const limit = overLimit(employee) ??
      (run.trigger === "schedule" ? employeesShouldWait(usage) : isLimited(usage) ? `The Claude usage limit is reached until ${resetTime(usage.limitedUntil)}.` : null);
    if (limit) {
      finishEarly(run, limit, "over_budget");
      continue;
    }
    running.set(run.id, run);
    workingChanged();
    keepAwake(crewWork().keepAwake);
    void execute(employee, run, emit)
      .then((done) => retryLater(employee, done))
      .catch((err) => process.stderr.write(`crew run ${run.id} failed: ${(err as Error).message}\n`))
      .finally(() => {
        running.delete(run.id);
        workingChanged();
        if (!running.size) keepAwake(false);
        pump();
      });
  }
}

/** Start-up: runs cut off by a restart pick up again once the Mac is awake; runs still waiting go back in the queue. */
export function recoverRuns() {
  for (const run of listRuns(undefined, 200).reverse()) {
    if (run.status === "running") {
      run.retryable = true;
      run.status = "interrupted";
      run.willRetry = willRetry(run);
      finishEarly(run, "Genesis restarted while this was running.", "interrupted");
      const employee = readEmployees().find((e) => e.id === run.employeeId);
      if (employee) retryLater(employee, run);
    } else if (run.status === "queued" && !queue.some((q) => q.runId === run.id)) queue.push({ employeeId: run.employeeId, runId: run.id });
  }
  pump();
}

/**
 * Every so often: queue the scheduled runs that are due. A new employee starts at its next slot; a slot missed
 * while the Mac slept is run once on wake if it's recent, and skipped if it's older than CATCH_UP_MS.
 */
export function scheduleTick(now = new Date()) {
  heartbeat();
  pump(); // room may have opened up (usage dropped, or Settings allows more at once)
  // Scheduled work waits until the Mac is properly awake and online (a missed slot keeps until then).
  if (!readyForScheduledWork()) return;
  const state = readScheduleState();
  const employees = readEmployees();
  let changed = false;
  // Employees deleted in the dashboard: forget their schedule, so a new one with the same name starts fresh.
  for (const id of Object.keys(state)) {
    if (!employees.some((e) => e.id === id)) {
      delete state[id];
      changed = true;
    }
  }
  for (const e of employees) {
    if (e.enabled === false || !e.schedule || e.schedule.kind === "manual") continue;
    const last = state[e.id] ? new Date(state[e.id]) : undefined;
    const slot = latestSlot(e.schedule, now, last);
    if (!slot || (last && slot <= last)) continue;
    state[e.id] = slot.toISOString();
    changed = true;
    if (!last) continue; // first sighting: just note where the schedule stands
    if (e.schedule.kind !== "every" && now.getTime() - slot.getTime() > CATCH_UP_MS) continue;
    const waiting = currentRuns().some((r) => r.employeeId === e.id) || queue.some((q) => q.employeeId === e.id);
    if (!waiting) enqueue(e, SCHEDULED_TASK, "schedule");
  }
  if (changed) writeScheduleState(state);
}
