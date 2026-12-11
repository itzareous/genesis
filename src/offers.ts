import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { query, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config, DATA } from "./config.js";
import { CAPABILITIES, enqueue, listRuns, pendingProposals, readEmployees, type Employee } from "./employees.js";
import { listProjects } from "./projects.js";
import { readMemory } from "./tools/memory.js";
import { employeesShouldWait, noteRateLimit } from "./usage.js";

/**
 * Proactive crew: once a day, the crew looks for threads the owner dropped and offers to pick them up. Nothing happens
 * until the owner says yes (then it runs as an ordinary task, under the crew permissions).
 *
 * Where dropped threads come from:
 *   said     things the owner said they'd do (the last week's day summaries, commitments in memory)
 *   email    threads where someone's been waiting on the owner's reply for a few days (read-only look at Gmail)
 *   crew     the crew's own stalled work (projects waiting on the owner, failed steps, requests left unanswered)
 *   meeting  follow-ups after recent calendar meetings
 *
 *   data/offers.json   every offer: open, snoozed (back after 3 days), accepted or dismissed (kept, so it isn't offered again)
 *
 * Quiet by design: offers wait on the Crew page; the morning briefing says one line at most. At most 3 open at once.
 */

const FILE = join(DATA, "offers.json");
export const MAX_OPEN = 3;
const SNOOZE_DAYS = 3;

export type OfferSource = "said" | "email" | "crew" | "meeting";

export interface Offer {
  id: string;
  memberId: string;
  memberName: string;
  /** What was dropped, in a sentence, with when ("On Tuesday you said you'd send Roy the scope."). */
  thread: string;
  /** The member's offer, as a yes/no question ("Shall I draft the scope email for you to check?"). */
  offer: string;
  /** The task it runs if the owner says yes (self-contained). */
  task: string;
  source: OfferSource;
  /** A short stable name for the thread, so it's never offered twice ("roy-scope"). */
  key: string;
  status: "open" | "snoozed" | "accepted" | "dismissed";
  created: string;
  until?: string;
  decidedAt?: string;
  runId?: string;
}

function readAll(): Offer[] {
  try {
    return JSON.parse(readFileSync(FILE, "utf8"));
  } catch {
    return [];
  }
}

type Listener = () => void;
const listeners: Listener[] = [];
export const onOffersUpdate = (fn: Listener) => listeners.push(fn);

function writeAll(offers: Offer[]) {
  writeFileSync(FILE, JSON.stringify(offers, null, 2));
  for (const fn of listeners) fn();
}

/** Offers waiting for an answer now (snoozed ones come back after their days). */
export function openOffers(now = Date.now()): Offer[] {
  return readAll().filter((o) => o.status === "open" || (o.status === "snoozed" && o.until !== undefined && Date.parse(o.until) <= now));
}

// ---------- Answering ----------

export function acceptOffer(id: string): string {
  const all = readAll();
  const o = all.find((x) => x.id === id);
  if (!o) return "I can't find that offer.";
  if (o.status === "accepted" || o.status === "dismissed") return `That was already ${o.status}.`;
  const member = readEmployees().find((e) => e.id === o.memberId);
  if (!member) return `${o.memberName} isn't in the crew any more.`;
  const run = enqueue(member, o.task, "dashboard");
  Object.assign(o, { status: "accepted", decidedAt: new Date().toISOString(), runId: run.id });
  writeAll(all);
  return `${member.name} is on it.`;
}

export function snoozeOffer(id: string, days = SNOOZE_DAYS): string {
  const all = readAll();
  const o = all.find((x) => x.id === id);
  if (!o) return "I can't find that offer.";
  Object.assign(o, { status: "snoozed", until: new Date(Date.now() + days * 86_400_000).toISOString() });
  writeAll(all);
  return `It'll come back in ${days} days.`;
}

export function dismissOffer(id: string): string {
  const all = readAll();
  const o = all.find((x) => x.id === id);
  if (!o) return "I can't find that offer.";
  Object.assign(o, { status: "dismissed", decidedAt: new Date().toISOString() });
  writeAll(all);
  return "Dropped. It won't be offered again.";
}

// ---------- Looking for dropped threads ----------

let lastScanDay = "";
let scanning = false;
const today = () => new Date().toLocaleDateString("en-CA", { timeZone: config.timezone });
const hourNow = () => Number(new Date().toLocaleString("en-GB", { timeZone: config.timezone, hour: "2-digit", hour12: false }));

/** Once a day, from 8am, if there's room for another offer and the crew isn't paused for usage. */
export function offersDue(): boolean {
  if (scanning || lastScanDay === today() || hourNow() < 8) return false;
  if (readAll().some((o) => o.created.slice(0, 10) === today())) return (lastScanDay = today()), false; // already done today (restart)
  return true;
}

/** The crew's own stalled work, found in code (no model needed). */
export function stalledWork(now = Date.now()): string[] {
  const days = (iso?: string) => (iso ? Math.floor((now - Date.parse(iso)) / 86_400_000) : 0);
  const out: string[] = [];
  for (const p of listProjects()) {
    if (p.status !== "waiting") continue;
    const step = p.steps.find((s) => ["review", "question", "failed", "waiting"].includes(s.status));
    const since = days(p.endedAt ?? p.approvedAt ?? p.created);
    if (step && since >= 2) out.push(`Project “${p.title}” has waited ${since} days: ${step.memberName}'s step is ${step.status === "review" ? "waiting for the owner to check the hand-off" : step.status === "question" ? "waiting for the owner's answer" : step.status === "failed" ? "stuck (failed, never retried)" : "waiting for a yes"}.`);
  }
  for (const { run, proposal } of pendingProposals()) {
    if (days(run.endedAt) >= 1) out.push(`${run.employee} has waited ${days(run.endedAt)} days for a yes: ${proposal.detail}`);
  }
  return out;
}

function material(crew: Employee[], previous: Offer[]): string {
  const summaries = existsSync(join(DATA, "days"))
    ? readdirSync(join(DATA, "days")).filter((f) => /^\d{4}-\d{2}-\d{2}\.md$/.test(f)).sort().slice(-7)
        .map((f) => readFileSync(join(DATA, "days", f), "utf8").slice(0, 6000))
    : [];
  const roster = crew.map((e) => `- ${e.id} · ${e.name}: ${e.role} (can: ${e.capabilities.map((c) => CAPABILITIES[c]?.label ?? c).join("; ") || "only its notes"})`);
  return [
    `Today is ${today()}.`,
    ``,
    `The crew (offer only what one of them can actually do with what it can use):`,
    ...roster,
    ``,
    `What ${config.name} remembers about ${config.owner} (commitments with dates are here too):`,
    readMemory().trim() || "(nothing)",
    ``,
    `The crew's own stalled work:`,
    ...(stalledWork().length ? stalledWork().map((s) => `- ${s}`) : ["(none)"]),
    ``,
    `Already offered (never offer these threads again, whatever their status):`,
    ...(previous.length ? previous.map((o) => `- ${o.key}: ${o.thread} [${o.status}]`) : ["(none)"]),
    ``,
    `The last week, day by day:`,
    ...summaries,
  ].join("\n");
}

/** One offer as the model writes it; each is checked on its own (a bad one is skipped, not the whole scan). */
const OfferItem = z.object({
  member: z.string(),
  thread: z.string().min(5).max(300),
  offer: z.string().min(5).max(200),
  task: z.string().min(10).max(1500),
  source: z.enum(["said", "email", "crew", "meeting"]),
  key: z.string().min(1).max(60),
});

function scanPrompt(room: number, canEmail: boolean, canCalendar: boolean): string {
  return [
    `You look out for threads ${config.owner} has dropped, so their crew of AI helpers can offer to pick them up.`,
    `Find at most ${room} that are clearly worth it, and fewer (or none) if nothing is. ${config.owner} has said Genesis talks too much:`,
    `only offer what they'd be glad of. Look at:`,
    `- things ${config.owner} said they'd do, or promised someone, that haven't happened (the day summaries, the memory);`,
    canEmail ? `- emails where someone has been waiting a few days for ${config.owner}'s reply (search Gmail: recent, not promotions or automated mail; read only);` : "",
    `- the crew's own stalled work (listed below);`,
    canCalendar ? `- meetings in the last two days that need a follow-up (the calendar, read only).` : "",
    ``,
    `Each offer comes from the one crew member best placed to do it, using only what that member can use. The task is something`,
    `it can finish and hand back: research, a draft for ${config.owner} to check, a summary, retrying a stuck step. Nothing is ever sent,`,
    `booked or paid by the offer itself (the member's usual permissions apply when it works). Skip anything already done, anything`,
    `vague, anything private between people, and every thread in "Already offered".`,
    `Write to and about ${config.owner} by name, never as he, she, him or her.`,
    ``,
    `Reply with only this JSON: {"offers": [{"member": "<crew member id>", "thread": "<what was dropped and when, one sentence, to ${config.owner}>",`,
    `"offer": "<the member's yes/no question, e.g. Shall I draft the reply for you to check?>", "task": "<the complete task for the member,`,
    `standing alone>", "source": "said|email|crew|meeting", "key": "<short stable name, e.g. roy-scope>"}]}`,
  ].filter((l) => l !== "").join("\n");
}

const READ_EMAIL = (CAPABILITIES.gmail.tools as readonly string[]).filter((t) => /search_threads|get_thread/.test(t));
const READ_CALENDAR = (CAPABILITIES.calendar.tools as readonly string[]).filter((t) => /list_events/.test(t));

/** Ask the model (with a read-only look at Gmail and the calendar when the crew can act on those). */
async function askScanner(prompt: string, context: string, tools: string[]): Promise<string> {
  let text = "";
  async function* messages(): AsyncIterable<SDKUserMessage> {
    if (tools.length) await new Promise((r) => setTimeout(r, 6_000)); // claude.ai connectors load a few seconds in
    yield { type: "user", message: { role: "user", content: `${prompt}\n\n${context}` }, parent_tool_use_id: null };
  }
  for await (const msg of query({
    prompt: messages(),
    options: {
      model: process.env.GENESIS_PLANNER_MODEL || config.model || "claude-opus-5-5",
      systemPrompt: `You are ${config.name}, ${config.owner}'s assistant, looking out for dropped threads on behalf of their crew. Read only. Reply with JSON only.`,
      settingSources: [],
      ...(tools.length ? {} : { settings: { disableClaudeAiConnectors: true } }),
      tools: [],
      allowedTools: tools,
      canUseTool: async (name, input) => (tools.includes(name) ? { behavior: "allow", updatedInput: input } : { behavior: "deny", message: "Read only." }),
      maxTurns: 12,
      persistSession: false,
    },
  })) {
    if (msg.type === "rate_limit_event") noteRateLimit(msg.rate_limit_info);
    if (msg.type === "result") {
      if (msg.subtype === "success") text = msg.result;
      else throw new Error(`looking for dropped threads stopped (${msg.subtype})`);
      break;
    }
  }
  return text;
}

/**
 * The daily look. Adds up to (3 − open) new offers, each for a member able to do it; returns them.
 * `ask` is injectable for tests.
 */
export async function scanForOffers(ask: (prompt: string, context: string, tools: string[]) => Promise<string> = askScanner): Promise<Offer[]> {
  lastScanDay = today();
  const open = openOffers();
  const room = MAX_OPEN - open.length;
  if (room <= 0 || employeesShouldWait()) return [];
  scanning = true;
  try {
    const crew = readEmployees().filter((e) => e.enabled !== false);
    if (!crew.length) return [];
    const canEmail = crew.some((e) => e.capabilities.includes("gmail"));
    const canCalendar = crew.some((e) => e.capabilities.includes("calendar"));
    const all = readAll();
    const previous = all.filter((o) => Date.now() - Date.parse(o.created) < 60 * 86_400_000);
    const raw = await ask(scanPrompt(room, canEmail, canCalendar), material(crew, previous), [...(canEmail ? READ_EMAIL : []), ...(canCalendar ? READ_CALENDAR : [])]);
    const json = raw.match(/\{[\s\S]*\}/)?.[0];
    if (!json) return [];
    const list: unknown[] = Array.isArray(JSON.parse(json)?.offers) ? JSON.parse(json).offers : [];
    const found = list.flatMap((x) => {
      const ok = OfferItem.safeParse(x);
      return ok.success ? [ok.data] : [];
    });
    const added: Offer[] = [];
    for (const f of found) {
      if (added.length >= room) break;
      const member = crew.find((e) => e.id === f.member);
      if (!member) continue; // only real members
      if (all.some((o) => o.key === f.key) || added.some((o) => o.key === f.key)) continue; // never twice
      if (f.source === "email" && !member.capabilities.includes("gmail")) continue; // it must be able to read the thread
      added.push({ id: randomUUID().slice(0, 8), memberId: member.id, memberName: member.name, thread: f.thread, offer: f.offer, task: f.task,
        source: f.source, key: f.key, status: "open", created: new Date().toISOString() });
    }
    if (added.length) writeAll([...all, ...added]);
    return added;
  } finally {
    scanning = false;
  }
}

/** For the morning briefing: one short line at most. */
export function offersLine(): string {
  const n = openOffers().length;
  return n ? `[crew offers: ${n} waiting on the Crew page. Mention it in one short clause at most (e.g. "the crew has ${n === 1 ? "an offer" : `${n} offers`} for you"); don't describe them.]` : "";
}

/** Runs accepted from offers that finished, for tests and the Crew page. */
export const offerRuns = () => listRuns(undefined, 100).filter((r) => readAll().some((o) => o.runId === r.id));
