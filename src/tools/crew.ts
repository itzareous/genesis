// Making, changing and removing crew members by voice. Genesis drafts the change (draft_crew_change), reads it back in a
// sentence, and applies exactly that draft (apply_crew_change) only after a clear yes: apply goes through the read-back
// gate in core.ts. Saved in data/employees.json, the same file the dashboard's Crew page reads and writes.
import { randomUUID } from "node:crypto";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { chromeProfileName, findChromeProfile, noProfileHelp } from "../chrome.js";
import { ACTIONS, LOCKED } from "../crewPolicy.js";
import { addEmployee, BUILT_INS, CAPABILITIES, currentRuns, findEmployee, readEmployees, removeEmployee, writeEmployees, DEFAULT_LIMITS, type Capability, type Employee, type Schedule } from "../employees.js";

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

/** The dashboard reloads the Crew page when the crew changes here. */
const listeners: (() => void)[] = [];
export const onCrewChange = (fn: () => void) => listeners.push(fn);

const MODELS = { haiku: "claude-haiku-5-5", sonnet: "claude-sonnet-5-5", opus: "claude-opus-5-5" } as const;
const CAP_IDS = Object.keys(CAPABILITIES) as [Capability, ...Capability[]];
const WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"] as const;
const HHMM = z.string().regex(/^([01]?\d|2[0-3]):[0-5]\d$/, "HH:MM, 24-hour");

const ScheduleInput = z.object({
  kind: z.enum(["manual", "daily", "weekly", "every"]).describe("manual: only when asked; daily; weekly: some days; every: every N minutes"),
  times: z.array(HHMM).max(6).optional().describe(`Local times (${config.timezone}) for daily or weekly, e.g. ["09:00","18:00"] for twice a day`),
  days: z.array(z.enum(WEEKDAYS)).optional().describe("For weekly"),
  minutes: z.number().int().min(15).max(1440).optional().describe("For every"),
});

const Fields = {
  name: z.string().min(2).max(40).optional().describe("Short and plain, e.g. 'Mercor scout'"),
  role: z.string().min(5).max(200).optional().describe("One line: what they do, e.g. 'Twice a day, checks X and does Y.'"),
  instructions: z.string().min(10).max(4000).optional().describe("Their standing instructions, written to them: where to look, what to do, what to skip, what to report. Complete: they never hear this conversation"),
  capabilities: z.array(z.enum(CAP_IDS)).optional().describe(
    "What they can use: " + CAP_IDS.map((c) => `${c} (${CAPABILITIES[c].label})`).join("; ") +
      ". Give only what the job needs. A member that checks something over and over usually wants ledger, so it never repeats itself"),
  schedule: ScheduleInput.optional(),
  model: z.enum(["haiku", "sonnet", "opus"]).optional().describe("haiku: quick, simple checks (default); sonnet: browsing, judgement, longer work; opus: the hardest writing or thinking"),
  notify: z.enum(["always", "important", "never"]).optional().describe("When they tell the owner: always, only when something needs them (default), or never"),
  permissions: z.record(z.enum(ACTIONS), z.enum(["allow", "ask", "never"])).optional()
    .describe(`Their own say over Settings' crew permissions (${ACTIONS.join(", ")}). Leave out unless asked; delete and pay always ask`),
  browsing: z.enum(["none", "own", "screen"]).optional().describe(
    `How it uses websites: none; own (its own browser in the background, not signed in anywhere); screen (${config.owner}'s own Chrome on the screen, ` +
      `in one of their Chrome profiles with their logins, only while they're away). Use screen when the site needs ${config.owner}'s login or blocks automated browsers`),
  chromeProfile: z.string().optional().describe(`For screen browsing: the Chrome profile's name as Chrome shows it (e.g. "Work")`),
  sources: z.array(z.string().min(3)).max(40).optional().describe("Places to check every run (sites, feeds, searches). For edit, the whole new list"),
  enabled: z.boolean().optional().describe("For edit: pause (false) or switch back on (true)"),
};

/** The capabilities and fields for a way of browsing; a string if the profile can't be found. */
function browsingFields(caps: Capability[], how: "none" | "own" | "screen", profile?: string, current?: string):
  { capabilities: Capability[]; browsing?: "own" | "screen"; chromeProfile?: string } | string {
  const rest = caps.filter((c) => c !== "browser");
  if (how === "none") return { capabilities: rest, browsing: undefined, chromeProfile: undefined };
  if (how === "own") return { capabilities: [...rest, "browser"], browsing: "own", chromeProfile: undefined };
  const p = profile ? findChromeProfile(profile) : current ? { dir: current } : undefined;
  if (!p) return noProfileHelp(profile);
  return { capabilities: [...new Set<Capability>([...rest, "screen"])], browsing: "screen", chromeProfile: p.dir };
}

type Draft = { id: string; action: "create" | "edit" | "remove"; memberId?: string; member?: Employee; from?: Employee; at: number };
const drafts = new Map<string, Draft>();
const DRAFT_TTL = 30 * 60_000;

function toSchedule(s: z.infer<typeof ScheduleInput>): Schedule {
  if (s.kind === "manual") return { kind: "manual" };
  if (s.kind === "every") return { kind: "every", minutes: s.minutes ?? 60 };
  const times = [...new Set(s.times?.length ? s.times.map((t) => t.padStart(5, "0")) : ["08:00"])].sort();
  return { kind: s.kind, time: times[0], ...(times.length > 1 ? { times } : {}), ...(s.kind === "weekly" ? { days: s.days ?? ["monday"] } : {}) };
}

export function scheduleText(s?: Schedule): string {
  if (!s || s.kind === "manual") return "only when asked";
  if (s.kind === "every") return `every ${s.minutes ?? 60} minutes`;
  const at = (s.times?.length ? s.times : [s.time ?? "08:00"]).join(" and ");
  return s.kind === "daily" ? `every day at ${at}` : `on ${(s.days ?? []).join(", ")} at ${at}`;
}

const modelName = (m?: string) => Object.entries(MODELS).find(([, id]) => id === m)?.[0] ?? "haiku";

function describe(e: Employee): string {
  const caps = e.capabilities.map((c) => CAPABILITIES[c]?.label.toLowerCase()).filter(Boolean).join("; ");
  const perms = Object.entries(e.permissions ?? {}).map(([a, v]) => `${a}: ${v}`).join(", ");
  const web = e.browsing === "screen" && e.chromeProfile ? ` Browses in your Chrome (${chromeProfileName(e.chromeProfile)} profile) on the screen, only while you're away.` : "";
  return `${e.name}: ${e.role} Runs ${scheduleText(e.schedule)}, on ${modelName(e.model)}. Can ${caps || "only take notes"}.${web}` +
    `${perms ? ` Permissions: ${perms}.` : ""}${e.enabled === false ? " Paused." : ""}`;
}

/** What changed between two versions of a member, in plain words. */
function changes(a: Employee, b: Employee): string[] {
  const out: string[] = [];
  if (a.name !== b.name) out.push(`name to "${b.name}"`);
  if (a.role !== b.role) out.push(`role to "${b.role}"`);
  if (a.instructions !== b.instructions) out.push("their instructions");
  if (JSON.stringify(a.capabilities) !== JSON.stringify(b.capabilities)) out.push(`what they can use (${b.capabilities.join(", ") || "nothing"})`);
  if (JSON.stringify(a.schedule) !== JSON.stringify(b.schedule)) out.push(`schedule to ${scheduleText(b.schedule)}`);
  if (a.model !== b.model) out.push(`model to ${modelName(b.model)}`);
  if (a.notify !== b.notify) out.push(`when they tell you (${b.notify})`);
  if (JSON.stringify(a.permissions ?? {}) !== JSON.stringify(b.permissions ?? {})) out.push("permissions");
  if (a.browsing !== b.browsing || a.chromeProfile !== b.chromeProfile) {
    out.push(b.browsing === "screen" ? `browse in your Chrome (${chromeProfileName(b.chromeProfile)}) on screen` : b.browsing === "own" ? "browse in its own browser" : "stop browsing");
  }
  if (JSON.stringify(a.sources ?? []) !== JSON.stringify(b.sources ?? [])) out.push(`sources (${(b.sources ?? []).join(", ") || "none"})`);
  if ((a.enabled ?? true) !== (b.enabled ?? true)) out.push(b.enabled === false ? "pause them" : "switch them back on");
  return out;
}

function cleanPermissions(p?: Record<string, string>): Employee["permissions"] {
  if (!p) return undefined;
  const out = Object.fromEntries(Object.entries(p).filter(([a]) => !LOCKED.includes(a as never)));
  return Object.keys(out).length ? (out as Employee["permissions"]) : undefined;
}

export const draftCrewChangeTool = tool(
  "draft_crew_change",
  `Draft a new crew member, a change to one, or removing one, from what ${config.owner} described. Nothing is saved: ` +
    `read the returned summary back to ${config.owner} in a sentence or two and ask; then apply_crew_change with the draft id only after a clear yes. ` +
    `For create, fill in everything (name, role, instructions written to the member, capabilities, schedule). For edit, give only what changes.`,
  {
    action: z.enum(["create", "edit", "remove"]),
    member: z.string().optional().describe("For edit and remove: the member's name"),
    ...Fields,
  },
  async ({ action, member, ...f }) => {
    for (const [k, d] of drafts) if (Date.now() - d.at > DRAFT_TTL) drafts.delete(k);
    const id = randomUUID().slice(0, 6);
    if (action === "create") {
      if (!f.name || !f.role || !f.instructions || !f.capabilities) return text("For a new member, give name, role, instructions and capabilities (and a schedule if it runs on its own).");
      if (readEmployees().some((e) => e.name.toLowerCase() === f.name!.toLowerCase())) return text(`There's already a crew member called ${f.name}. Pick another name, or edit that one.`);
      let caps = [...new Set(f.capabilities)];
      const how = f.browsing ?? (caps.includes("browser") ? "own" : "none");
      const b = browsingFields(caps, how, f.chromeProfile);
      if (typeof b === "string") return text(b);
      caps = b.capabilities;
      const e: Employee = {
        id: "(new)", created: "", name: f.name.trim(), role: f.role.trim(), instructions: f.instructions.trim(), capabilities: caps,
        icon: caps.includes("browser") ? "safari" : caps.includes("gmail") ? "envelope" : caps.includes("web") ? "magnifyingglass" : "person.crop.circle",
        model: MODELS[f.model ?? (caps.includes("browser") || caps.includes("screen") ? "sonnet" : "haiku")],
        schedule: f.schedule ? toSchedule(f.schedule) : { kind: "manual" },
        notify: f.notify ?? "important",
        limits: caps.includes("browser") ? { maxTurns: 60, maxMinutes: 20, runsPerDay: 8 } : { ...DEFAULT_LIMITS },
        // Screen browsing happens only while the owner is away; left on "ask", every scheduled run would first ask for the screen.
        permissions: cleanPermissions({ ...(b.browsing === "screen" ? { screen: "allow" } : {}), ...(f.permissions ?? {}) }),
        ...(b.browsing ? { browsing: b.browsing } : {}),
        ...(b.chromeProfile ? { chromeProfile: b.chromeProfile } : {}),
        ...(f.sources?.length ? { sources: f.sources.map((s) => s.trim()) } : {}),
        enabled: true,
      };
      drafts.set(id, { id, action, member: e, at: Date.now() });
      return text(`Draft ${id} (nothing saved yet). New member: ${describe(e)}\nRead this back in a sentence or two and ask before apply_crew_change.`);
    }
    if (!member) return text("Say which member.");
    const e = findEmployee(member);
    if (!e) {
      const builtIn = Object.values(BUILT_INS).find((b) => b.name.toLowerCase().includes(member.toLowerCase()));
      return text(builtIn ? `${builtIn.name} is built in: it can only be switched on or off on the Crew page.` : `No crew member called "${member}". The crew: ${readEmployees().map((x) => x.name).join(", ")}.`);
    }
    if (action === "remove") {
      drafts.set(id, { id, action, memberId: e.id, at: Date.now() });
      return text(`Draft ${id} (nothing done yet): remove ${e.name} (${e.role}), with their notes and work history. That can't be undone. Ask before apply_crew_change.`);
    }
    const next: Employee = {
      ...e,
      ...(f.name ? { name: f.name.trim() } : {}),
      ...(f.role ? { role: f.role.trim() } : {}),
      ...(f.instructions ? { instructions: f.instructions.trim() } : {}),
      ...(f.capabilities ? { capabilities: [...new Set(f.capabilities)] } : {}),
      ...(f.schedule ? { schedule: toSchedule(f.schedule) } : {}),
      ...(f.model ? { model: MODELS[f.model] } : {}),
      ...(f.notify ? { notify: f.notify } : {}),
      ...(f.permissions ? { permissions: cleanPermissions({ ...(e.permissions ?? {}), ...f.permissions }) } : {}),
      ...(f.enabled !== undefined ? { enabled: f.enabled } : {}),
      ...(f.sources ? { sources: f.sources.map((s) => s.trim()) } : {}),
    };
    if (f.browsing || f.chromeProfile) {
      const b = browsingFields(next.capabilities, f.browsing ?? (next.browsing === "screen" || f.chromeProfile ? "screen" : next.capabilities.includes("browser") ? "own" : "none"), f.chromeProfile, e.chromeProfile);
      if (typeof b === "string") return text(b);
      // Leaving screen browsing: the screen access that came with it goes too (it can be given back for apps).
      next.capabilities = e.browsing === "screen" && b.browsing !== "screen" ? b.capabilities.filter((c) => c !== "screen") : b.capabilities;
      if (e.browsing === "screen" && b.browsing !== "screen" && next.permissions?.screen) {
        const { screen: _s, ...rest } = next.permissions;
        next.permissions = Object.keys(rest).length ? rest : undefined;
      }
      next.browsing = b.browsing;
      next.chromeProfile = b.chromeProfile;
      if (b.browsing === "screen" && !next.permissions?.screen) next.permissions = { ...(next.permissions ?? {}), screen: "allow" };
    }
    const what = changes(e, next);
    if (!what.length) return text(`That's how ${e.name} already is: nothing to change.`);
    if (next.name.toLowerCase() !== e.name.toLowerCase() && readEmployees().some((x) => x.id !== e.id && x.name.toLowerCase() === next.name.toLowerCase())) {
      return text(`There's already a crew member called ${next.name}.`);
    }
    drafts.set(id, { id, action, memberId: e.id, member: next, from: e, at: Date.now() });
    return text(`Draft ${id} (nothing saved yet). Change ${e.name}: ${what.join("; ")}.\nAfter: ${describe(next)}\nRead the change back in a sentence and ask before apply_crew_change.`);
  },
);

export const applyCrewChangeTool = tool(
  "apply_crew_change",
  `Save a drafted crew change (draft_crew_change), exactly as drafted. Only after reading it back to ${config.owner} and a clear yes.`,
  { draft: z.string().min(4).describe("The draft id") },
  async ({ draft }) => {
    const d = drafts.get(draft.trim());
    if (!d || Date.now() - d.at > DRAFT_TTL) return text("That draft has gone (they last 30 minutes). Draft it again.");
    drafts.delete(d.id);
    let said: string;
    if (d.action === "create") {
      const { id: _id, created: _c, ...fields } = d.member!;
      const e = addEmployee(fields);
      said = `${e.name} has joined the crew (${scheduleText(e.schedule)}). They're on the Crew page.` +
        (e.capabilities.includes("browser") ? ` If a site needs signing in, use Show browser on their card once.` : "");
    } else {
      const list = readEmployees();
      const i = list.findIndex((x) => x.id === d.memberId);
      if (i < 0) return text("That member is no longer there.");
      if (d.action === "remove") {
        if (currentRuns().some((r) => r.employeeId === d.memberId)) return text(`${list[i].name} is working right now. Stop them first (or wait), then remove them.`);
        removeEmployee(d.memberId!);
        said = `${list[i].name} is gone from the crew.`;
      } else {
        // Only the drafted fields: anything changed meanwhile on the Crew page stays.
        const after = d.member! as unknown as Record<string, unknown>;
        const from = d.from! as unknown as Record<string, unknown>;
        const changed = Object.keys(after).filter((k) => JSON.stringify(after[k]) !== JSON.stringify(from[k]));
        list[i] = { ...list[i], ...Object.fromEntries(changed.map((k) => [k, after[k]])) } as Employee;
        writeEmployees(list);
        said = `${list[i].name} is updated.`;
      }
    }
    listeners.forEach((fn) => fn());
    return text(said);
  },
);

export const crewEditTools = [draftCrewChangeTool, applyCrewChangeTool];
