import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { describeWatched } from "../watch.js";
import { scheduleText } from "./crew.js";
import { readPlaybook, teach } from "../playbook.js";
import { acceptOffer, dismissOffer, openOffers, snoozeOffer } from "../offers.js";
import { BUILT_INS, builtinEnabled, currentRuns, stopCrew, decideProposal, enqueue, findEmployee, listRuns, pendingProposals, readEmployees, SCHEDULED_TASK, type Employee, type Run } from "../employees.js";

/** Genesis's side of the crew (called "employees" in the code): hand a member a task, and read what they reported. */

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

/** Where the current request came from, so a delegated run records it (set by the engine before each turn). */
let trigger: Run["trigger"] = "voice";
export const setDelegateTrigger = (t: Run["trigger"]) => (trigger = t);
/** Where the current request came from (the follow-ups know where a promise was made). */
export const currentTrigger = () => trigger;

const schedule = (e: Employee) => scheduleText(e.schedule);

export const roster = () =>
  [
    ...readEmployees().map((e) => `- ${e.name}: ${e.role} (${schedule(e)}${e.enabled === false ? ", paused" : ""})`),
    `- ${BUILT_INS.inbox.name} (built in): checks new mail through the day and flags what needs ${config.owner}${builtinEnabled("inbox") ? "" : " (switched off)"}`,
    `- ${BUILT_INS.systems.name} (built in): checks ${describeWatched() || "nothing yet (no systems set in Settings)"}; alerts when something breaks${builtinEnabled("systems") ? "" : " (switched off)"}`,
  ].join("\n");

/** A built-in crew member by how people say it ("inbox watcher", "systems"). They can't be given tasks, only asked about. */
const findBuiltIn = (name: string) =>
  Object.values(BUILT_INS).find((b) => b.name.toLowerCase().includes(name.toLowerCase().replace(/^(the|my)\s+/, "").replace(/\s*watcher$/, "")));

const when = (iso?: string) =>
  iso ? new Date(iso).toLocaleString("en-GB", { timeZone: config.timezone, weekday: "short", hour: "2-digit", minute: "2-digit" }) : "";

export const delegateTool = tool(
  "delegate",
  `Give one of ${config.owner}'s crew members (their background AI helpers) a task. It's queued and runs on its own; ` +
    `the result comes back later (crew_reports), so don't wait for it. Write the task so it stands alone: the crew member hasn't heard this conversation.`,
  {
    member: z.string().describe("The crew member's name or role, e.g. 'research analyst'"),
    task: z.string().min(5).describe("The task, complete and self-contained"),
  },
  async ({ member, task }) => {
    const e = findEmployee(member);
    if (!e && findBuiltIn(member)) return text(`${findBuiltIn(member)!.name} is built in: it runs its own checks and can't take tasks.`);
    if (!e) return text(`No crew member called "${member}". ${config.owner}'s crew:\n${roster()}`);
    if (e.enabled === false) return text(`${e.name} is paused. ${config.owner} can switch them back on in the dashboard.`);
    const run = enqueue(e, task, trigger);
    const started = currentRuns().some((r) => r.id === run.id);
    const ahead = started ? 0 : listRuns(undefined, 100).filter((r) => r.status === "queued" && r.id !== run.id).length;
    return text(`${started ? `${e.name} has started` : `Queued for ${e.name}`}${ahead ? ` (${ahead} ahead of it)` : ""}. They'll report back when done.`);
  },
);

export const employeeReportsTool = tool(
  "crew_reports",
  `${config.owner}'s crew (background AI helpers) and what they've reported: who's in it, what's running, and the latest results. ` +
    `Use it for "what did the analyst find?", "any news from my crew?", "who's on my crew?" (also "my employees").`,
  {
    member: z.string().optional().describe("Just this crew member (name or role)"),
    limit: z.number().int().min(1).max(10).optional().describe("How many recent runs (default 3)"),
  },
  async ({ member, limit = 3 }) => {
    const e = member ? findEmployee(member) ?? findBuiltIn(member) : undefined;
    if (member && !e) return text(`No crew member called "${member}". ${config.owner}'s crew:\n${roster()}`);
    const runs = listRuns(e?.id, limit);
    const lines = runs.map((r, i) => {
      const head = `${r.employee}, ${when(r.queuedAt)}, ${r.status.replace("_", " ")}: ${r.task === SCHEDULED_TASK ? "(scheduled run)" : r.task}`;
      if (r.status === "queued" || r.status === "running") return `- ${head}`;
      // The newest finished run in full, the rest as one-liners.
      const full = i === runs.findIndex((x) => x.report) && r.report;
      return `- ${head}\n  Summary: ${r.summary ?? ""}${full ? `\n  Report:\n${r.report}` : ""}`;
    });
    return text(`${e ? "" : `Crew:\n${roster()}\n\n`}${waiting()}Recent runs:\n${lines.join("\n") || "(none yet)"}`);
  },
);

/** What the crew is waiting for the owner's yes on, with the ids the approve/decline tools take. */
export function waiting(): string {
  const pending = pendingProposals();
  if (!pending.length) return "";
  return `Waiting for ${config.owner}'s yes:\n${pending.map(({ run, proposal }) => `- [${proposal.id}] ${run.employee} asks: ${proposal.question ?? proposal.detail} (${proposal.detail})`).join("\n")}\n\n`;
}

const decision = (approve: boolean) => async ({ request, why }: { request: string; why?: string }) => {
  const found = pendingProposals().find(({ proposal }) => proposal.id === request.replace(/[[\]\s]/g, ""));
  if (!found) return text(`Nothing waiting with id ${request}. ${waiting() || "Nothing is waiting for a yes."}`);
  return text(await decideProposal(found.run.id, found.proposal.id, approve ? "approve" : "decline", why ?? ""));
};

export const approveEmployeeActionTool = tool(
  "approve_crew_action",
  `Carry out something a crew member asked ${config.owner}'s yes for (an email, a booking…), exactly as proposed. ` +
    `Only after you've read it back to ${config.owner} in a sentence, asked, and they said yes.`,
  { request: z.string().describe("The request's id, from crew_reports or the report (e.g. 3f2a9c1d)") },
  decision(true),
);

export const declineEmployeeActionTool = tool(
  "decline_crew_action",
  `Turn down something a crew member asked ${config.owner}'s yes for. Nothing is done. If ${config.owner} said why, pass ` +
    `it on: a lasting preference in it is kept for that member's future work.`,
  {
    request: z.string().describe("The request's id"),
    why: z.string().optional().describe(`Why ${config.owner} said no, in their words, if they said`),
  },
  decision(false),
);

export const teachTool = tool(
  "teach_crew_member",
  `Pass on how ${config.owner} likes a crew member's work, for good ("tell the logo designer I always want PNGs too", ` +
    `"the researcher should cite sources inline"). It's kept in that member's playbook and applied to every task from now ` +
    `on. For a one-off instruction about a single task, use delegate or continue_project instead.`,
  {
    member: z.string().describe("The crew member's name or role"),
    preference: z.string().min(3).describe(`What ${config.owner} wants, in their words`),
  },
  async ({ member, preference }) => {
    const e = findEmployee(member);
    if (!e) return text(`No crew member called "${member}". ${config.owner}'s crew:\n${roster()}`);
    const lesson = await teach(e, "told", preference);
    if (!lesson.added.length) return text(`${e.name} already had that: ${readPlaybook(e.id).map((r) => r.text).join(" ")}`);
    return text(`Kept for ${e.name}: ${lesson.added.map((r) => r.text).join(" ")}` +
      (lesson.replaced.length ? ` (instead of: ${lesson.replaced.map((r) => r.text).join(" ")})` : ""));
  },
);

export const stopCrewTool = tool(
  "stop_crew",
  `Stop the Crew: halt everything the crew members are doing right now (running tasks stop, the queue is cleared, ` +
    `their browsers and screen use end). For "stop the crew", "stop everything", "make them stop". Projects wait with Try again.`,
  {},
  async () => {
    const { stopped, cleared } = await stopCrew();
    if (!stopped.length && !cleared) return text("The crew wasn't doing anything.");
    return text(`Stopped${stopped.length ? `: ${stopped.join(", ")}` : ""}${cleared ? `${stopped.length ? ";" : ""} ${cleared} waiting task${cleared === 1 ? "" : "s"} cleared` : ""}. Scheduled jobs still come round at their next time.`);
  },
);

export const offersTool = tool(
  "crew_offers",
  `What the crew has offered to pick up for ${config.owner} (threads they dropped: things they said they'd do, emails waiting on a reply, ` +
    `stalled crew work, meeting follow-ups), with ids for answer_offer.`,
  {},
  async () => {
    const open = openOffers();
    if (!open.length) return text("No offers from the crew right now.");
    return text(open.map((o) => `- [${o.id}] ${o.memberName}: ${o.thread} ${o.offer}`).join("\n"));
  },
);

export const answerOfferTool = tool(
  "answer_offer",
  `Answer a crew offer as ${config.owner} says: yes (the member starts on it now, under the usual permissions), later (it comes back in ` +
    `3 days), or no (never offered again).`,
  { offer: z.string().describe("The offer's id from crew_offers"), answer: z.enum(["yes", "later", "no"]) },
  async ({ offer, answer }) => text(answer === "yes" ? acceptOffer(offer) : answer === "later" ? snoozeOffer(offer) : dismissOffer(offer)),
);

export const employeeTools = [delegateTool, employeeReportsTool, approveEmployeeActionTool, declineEmployeeActionTool, teachTool, stopCrewTool, offersTool, answerOfferTool];
