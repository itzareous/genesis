/**
 * Projects: the owner gives a goal; Genesis plans it (which crew members, in what order, what each delivers);
 * the owner approves or edits the plan; then the members work one after another in the project's own folder,
 * each handing off to the next with a note (done, next, decisions). A member can stop to ask the owner something,
 * and anything held for a yes (sending, booking…) pauses the project until it's decided.
 *
 *   data/projects/<id>.json                    the project: goal, plan, each step's status and hand-off
 *   <projects folder>/<title>/                 its folder (Settings → Crew → Project folder)
 *   <projects folder>/<title>/BOARD.md         the board, as a file too
 *
 * Nothing runs until the plan is approved. Members it proposes that don't exist yet are only created then.
 */
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { randomUUID } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { query, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config, DATA } from "./config.js";
import { projectsFolder } from "./crewPolicy.js";
import {
  addEmployee, CAPABILITIES, DEFAULT_MODEL, enqueue, newRunId, onRunUpdate, readEmployees, type Capability, type Employee, type Handoff, type Run,
} from "./employees.js";
import { teach } from "./playbook.js";
import { noteRateLimit } from "./usage.js";

const DIR = join(DATA, "projects");

export type StepStatus = "todo" | "queued" | "working" | "waiting" | "question" | "review" | "done" | "failed" | "skipped";
export type ProjectStatus = "planning" | "draft" | "running" | "waiting" | "done" | "stopped" | "failed";

/** A member the plan would add to the crew (created only when the plan is approved). */
export interface NewMember {
  name: string;
  role: string;
  instructions: string;
  capabilities: Capability[];
}

export interface Step {
  id: string;
  /** An existing member's id, or empty when `hire` is set. */
  memberId: string;
  memberName: string;
  hire?: NewMember;
  task: string;
  deliverable: string;
  status: StepStatus;
  runIds: string[];
  handoff?: Handoff;
  /** The owner's answers to its questions, in order. */
  answers?: { question: string; answer: string }[];
  /** Changes the owner asked for when reviewing its hand-off, in order. */
  changes?: string[];
  /** Files it created or changed, relative to the project folder (for the review's previews). */
  files?: string[];
  summary?: string;
}

export interface Project {
  id: string;
  title: string;
  goal: string;
  status: ProjectStatus;
  /** Genesis's one-line reasoning for the plan. */
  note?: string;
  folder?: string;
  created: string;
  approvedAt?: string;
  endedAt?: string;
  steps: Step[];
  /** Why planning failed, or why it stopped. */
  error?: string;
  /** Check each hand-off before the next member starts (Continue / Change something / Stop). On unless switched off. */
  reviewHandoffs?: boolean;
}

// ---------- Storage ----------

const file = (id: string) => join(DIR, `${id}.json`);

export function saveProject(p: Project) {
  mkdirSync(DIR, { recursive: true });
  writeFileSync(file(p.id), JSON.stringify(p, null, 2));
  if (p.folder && existsSync(p.folder)) writeFileSync(join(p.folder, "BOARD.md"), board(p));
  emit(p);
}

export function readProject(id: string): Project | undefined {
  try {
    return JSON.parse(readFileSync(file(id), "utf8"));
  } catch {
    return undefined;
  }
}

export function listProjects(): Project[] {
  if (!existsSync(DIR)) return [];
  return readdirSync(DIR)
    .filter((f) => f.endsWith(".json"))
    .map((f) => readProject(f.slice(0, -5)))
    .filter((p): p is Project => Boolean(p))
    .sort((a, b) => b.created.localeCompare(a.created));
}

/** A project by id, or by (part of) its title, newest first. */
export function findProject(idOrTitle?: string): Project | undefined {
  const all = listProjects();
  if (!idOrTitle) return all[0];
  const q = idOrTitle.toLowerCase();
  return all.find((p) => p.id === idOrTitle) ?? all.find((p) => p.title.toLowerCase() === q) ?? all.find((p) => p.title.toLowerCase().includes(q));
}

type Listener = (p: Project) => void;
const listeners: Listener[] = [];
export const onProjectUpdate = (fn: Listener) => listeners.push(fn);
const emit = (p: Project) => listeners.forEach((fn) => fn(p));

// ---------- The board, as a file in the folder ----------

const STATUS_WORDS: Record<StepStatus, string> = {
  todo: "To do", queued: "Up next", working: "Working", waiting: "Waiting for your yes", question: "Has a question for you", review: "Handed off: waiting for your OK",
  done: "Done", failed: "Didn't finish", skipped: "Skipped",
};

function board(p: Project): string {
  return [
    `# ${p.title}`,
    ``,
    `**Goal:** ${p.goal}`,
    `**Status:** ${p.status}${p.approvedAt ? ` (approved ${p.approvedAt.slice(0, 16).replace("T", " ")})` : ""}`,
    ``,
    ...p.steps.flatMap((s, i) => [
      `## ${i + 1}. ${s.memberName}: ${STATUS_WORDS[s.status]}`,
      ``,
      `- **Task:** ${s.task}`,
      `- **Delivers:** ${s.deliverable}`,
      ...(s.handoff ? [`- **Done:** ${s.handoff.done}`, `- **Next:** ${s.handoff.next}`, ...(s.handoff.decisions ? [`- **Decisions:** ${s.handoff.decisions}`] : [])] : []),
      ...(s.handoff?.question && s.status === "question" ? [`- **Question:** ${s.handoff.question}`] : []),
      ...(s.answers ?? []).map((a) => `- **You answered** “${a.question}”: ${a.answer}`),
      ...(s.changes ?? []).map((c) => `- **You asked for a change:** ${c}`),
      ...(s.files?.length ? [`- **Files:** ${s.files.join(", ")}`] : []),
      ``,
    ]),
    `_Kept up to date by ${config.name}. The same board is on the dashboard's Projects page._`,
    ``,
  ].join("\n");
}

// ---------- Planning ----------

const NEW_MEMBER_CAPABILITIES: Capability[] = ["web", "docs", "files", "make", "apps"];

const PlanSchema = z.object({
  title: z.string().min(2).max(60),
  note: z.string().max(400).optional(),
  steps: z
    .array(
      z.object({
        member: z.string().optional(), // an existing member's id
        hire: z
          .object({
            name: z.string().min(2).max(40),
            role: z.string().min(3).max(200),
            instructions: z.string().max(1500),
            capabilities: z.array(z.string()),
          })
          .optional(),
        task: z.string().min(5).max(1500),
        deliverable: z.string().min(3).max(400),
      }),
    )
    .min(1)
    .max(6),
});

function plannerPrompt(goal: string, crew: Employee[]): string {
  const roster = crew.length
    ? crew.map((e) => `- id "${e.id}": ${e.name}. ${e.role} Can: ${e.capabilities.join(", ") || "nothing extra"}.`).join("\n")
    : "(nobody yet)";
  return [
    `${config.owner} wants this done by their crew of AI helpers: "${goal}"`,
    ``,
    `Their crew now:\n${roster}`,
    ``,
    `Plan it as a short chain of hand-offs: each step is one crew member doing one piece of work, in order, building on the`,
    `step before. Every member works in the project's own folder on the Mac (they can all read, create and edit files there),`,
    `and can use what they're able to (e.g. "web" to research). Use 1 to 6 steps; fewer is better. Use an existing member when`,
    `one fits; otherwise propose a new one ("hire") with a short name like "Logo designer", a one-line role, standing`,
    `instructions, and capabilities from: ${NEW_MEMBER_CAPABILITIES.map((c) => `${c} (${CAPABILITIES[c].label})`).join("; ")}.`,
    `Members can't run code or install anything; they write files. They can't send, book, pay or delete without ${config.owner}'s yes.`,
    `Each step's task says exactly what to do and which files to read from earlier steps; its deliverable names the files it`,
    `leaves in the folder (e.g. "logo.svg and logo-notes.md").`,
    ``,
    `Reply with only this JSON (no other text):`,
    `{"title": "<2-5 words, used as the folder name>", "note": "<one sentence: why this plan>", "steps": [`,
    `  {"member": "<existing id>" OR "hire": {"name": "...", "role": "...", "instructions": "...", "capabilities": ["..."]},`,
    `   "task": "...", "deliverable": "..."}`,
    `]}`,
  ].join("\n");
}

/** Ask Claude for a plan (no tools), as JSON. */
async function askPlanner(goal: string, crew: Employee[]): Promise<z.infer<typeof PlanSchema>> {
  let text = "";
  async function* prompt(): AsyncIterable<SDKUserMessage> {
    yield { type: "user", message: { role: "user", content: plannerPrompt(goal, crew) }, parent_tool_use_id: null };
  }
  for await (const msg of query({
    prompt: prompt(),
    options: {
      model: process.env.GENESIS_PLANNER_MODEL || config.model || "claude-opus-5-5",
      systemPrompt: `You are ${config.name}, ${config.owner}'s assistant, who leads their crew of AI helpers. You plan projects for the crew. Reply with JSON only.`,
      settingSources: [],
      settings: { disableClaudeAiConnectors: true },
      tools: [],
      allowedTools: [],
      maxTurns: 1,
      persistSession: false,
    },
  })) {
    if (msg.type === "rate_limit_event") noteRateLimit(msg.rate_limit_info);
    if (msg.type === "result") {
      if (msg.subtype === "success") text = msg.result;
      else throw new Error(`planning stopped (${msg.subtype})`);
      break;
    }
  }
  const json = text.match(/\{[\s\S]*\}/)?.[0];
  if (!json) throw new Error("the plan didn't come back as JSON");
  return PlanSchema.parse(JSON.parse(json));
}

/** Turn the planner's steps into board steps: existing members by id (or name), new ones as hires. */
function toSteps(raw: z.infer<typeof PlanSchema>["steps"], crew: Employee[]): Step[] {
  // A step may name a new member that another step defines ("member": "Backend engineer"): use that definition.
  const hires = new Map(raw.filter((s) => s.hire).map((s) => [s.hire!.name.toLowerCase(), s.hire!]));
  return raw.map((s) => {
    const member = s.member ? crew.find((e) => e.id === s.member || e.name.toLowerCase() === s.member!.toLowerCase()) : undefined;
    const named = !member && !s.hire && s.member ? hires.get(s.member.toLowerCase()) : undefined;
    if (named) s = { ...s, hire: named };
    const hire: NewMember | undefined = member
      ? undefined
      : s.hire
        ? {
            name: s.hire.name.trim(),
            role: s.hire.role.trim(),
            instructions: s.hire.instructions.trim(),
            capabilities: s.hire.capabilities.filter((c): c is Capability => (NEW_MEMBER_CAPABILITIES as string[]).includes(c)),
          }
        : { name: s.member?.trim() || "Helper", role: "Does one piece of a project.", instructions: "", capabilities: ["make"] };
    return {
      id: randomUUID().slice(0, 8),
      memberId: member?.id ?? "",
      memberName: member?.name ?? hire!.name,
      ...(hire ? { hire } : {}),
      task: s.task.trim(),
      deliverable: s.deliverable.trim(),
      status: "todo" as StepStatus,
      runIds: [],
    };
  });
}

/**
 * Plan a goal: makes the project (a draft on the board straight away, "planning" until the plan is back) and
 * resolves with it. Nothing runs until approve().
 */
export async function planProject(goal: string): Promise<Project> {
  const project: Project = {
    id: `${new Date().toISOString().slice(0, 10).replace(/-/g, "")}-${randomUUID().slice(0, 6)}`,
    title: goal.slice(0, 40),
    goal: goal.trim(),
    status: "planning",
    created: new Date().toISOString(),
    steps: [],
    reviewHandoffs: true,
  };
  saveProject(project);
  const crew = readEmployees().filter((e) => e.enabled !== false);
  try {
    let plan: z.infer<typeof PlanSchema>;
    try {
      plan = await askPlanner(goal, crew);
    } catch {
      plan = await askPlanner(goal, crew); // once more: a stray sentence around the JSON, or a passing hiccup
    }
    project.title = plan.title.replace(/[/\\:]+/g, "-").trim();
    project.note = plan.note;
    project.steps = toSteps(plan.steps, crew);
    project.status = "draft";
  } catch (err) {
    project.status = "failed";
    project.error = `Couldn't plan it: ${(err as Error).message.slice(0, 200)}`;
  }
  saveProject(project);
  return project;
}

// ---------- Approving (with the owner's edits) ----------

export interface StepEdit {
  id?: string;
  memberId?: string;
  hire?: NewMember;
  task: string;
  deliverable: string;
}

/** A free folder name under the projects folder: "Fitness app", then "Fitness app 2"… */
function freeFolder(title: string): string {
  const base = join(projectsFolder(), title.replace(/[/\\:]+/g, "-").replace(/^\.+/, "").trim() || "Project");
  let path = base;
  for (let n = 2; existsSync(path); n++) path = `${base} ${n}`;
  return path;
}

/**
 * Approve the plan, as it is or with the owner's edits (steps added, removed, reordered, reworded, members
 * changed). Creates the members it hires, the folder and its board, then starts the first step.
 */
export function approveProject(id: string, edits?: { title?: string; steps: StepEdit[]; reviewHandoffs?: boolean }): Project | string {
  const project = readProject(id);
  if (!project) return "I can't find that project.";
  if (project.status !== "draft") return `That project is already ${project.status}.`;
  const crew = readEmployees();
  if (typeof edits?.reviewHandoffs === "boolean") project.reviewHandoffs = edits.reviewHandoffs;
  if (edits) {
    if (!edits.steps.length) return "The plan needs at least one step.";
    if (edits.title?.trim()) project.title = edits.title.trim().replace(/[/\\:]+/g, "-");
    const before = new Map(project.steps.map((s) => [s.id, s]));
    const steps: Step[] = [];
    for (const e of edits.steps) {
      const old = e.id ? before.get(e.id) : undefined;
      const member = e.memberId ? crew.find((m) => m.id === e.memberId) : undefined;
      const hire = member ? undefined : (e.hire ?? old?.hire);
      if (!member && !hire) return "Each step needs a crew member.";
      if (!e.task.trim()) return "Each step needs a task.";
      steps.push({
        id: old?.id ?? randomUUID().slice(0, 8),
        memberId: member?.id ?? "",
        memberName: member?.name ?? hire!.name,
        ...(hire ? { hire: { ...hire, capabilities: hire.capabilities.filter((c) => (NEW_MEMBER_CAPABILITIES as string[]).includes(c)) } } : {}),
        task: e.task.trim(),
        deliverable: e.deliverable.trim() || "Files in the project folder.",
        status: "todo",
        runIds: [],
      });
    }
    project.steps = steps;
  }
  // Hire the new members now (one per name: two steps for the same new member share it).
  const hired = new Map<string, Employee>();
  for (const s of project.steps) {
    if (s.memberId || !s.hire) continue;
    const key = s.hire.name.toLowerCase();
    const existing = hired.get(key) ?? readEmployees().find((e) => e.name.toLowerCase() === key);
    const member = existing ?? addEmployee({
      name: s.hire.name,
      role: s.hire.role,
      instructions: s.hire.instructions,
      capabilities: s.hire.capabilities,
      model: DEFAULT_MODEL,
      schedule: { kind: "manual" },
      notify: "important",
      limits: { maxTurns: 30, maxMinutes: 15 },
    });
    hired.set(key, member);
    s.memberId = member.id;
    s.memberName = member.name;
    delete s.hire;
  }
  project.folder = freeFolder(project.title);
  mkdirSync(project.folder, { recursive: true });
  project.status = "running";
  project.approvedAt = new Date().toISOString();
  saveProject(project);
  startNext(project);
  return readProject(id)!;
}

/** Throw away a plan that hasn't run (nothing was made: no members, no folder). */
export function cancelProject(id: string): string {
  const project = readProject(id);
  if (!project) return "I can't find that project.";
  if (project.status !== "draft" && project.status !== "failed" && project.status !== "planning") return stopProject(id);
  project.status = "stopped";
  project.endedAt = new Date().toISOString();
  saveProject(project);
  return `Cancelled “${project.title}”.`;
}

/** Stop a running project: the step at work finishes, nothing after it starts. */
export function stopProject(id: string): string {
  const project = readProject(id);
  if (!project) return "I can't find that project.";
  if (["done", "stopped"].includes(project.status)) return `“${project.title}” is already ${project.status}.`;
  for (const s of project.steps) {
    if (s.status === "todo" || s.status === "question") s.status = "skipped";
    if (s.status === "review") s.status = "done"; // what it handed off stays
  }
  project.status = "stopped";
  project.endedAt = new Date().toISOString();
  saveProject(project);
  return `Stopped “${project.title}”. What's made so far stays in its folder.`;
}

// ---------- Running: one step after another ----------

const FILE_LIST_MAX = 60;

/** What's in the folder now, for the next member (relative paths, newest last). */
function folderList(folder: string): string {
  const out: string[] = [];
  const walk = (dir: string) => {
    for (const name of readdirSync(dir)) {
      if (name.startsWith(".") || name === "BOARD.md") continue;
      const path = join(dir, name);
      if (statSync(path).isDirectory()) walk(path);
      else out.push(relative(folder, path));
      if (out.length >= FILE_LIST_MAX) return;
    }
  };
  if (existsSync(folder)) walk(folder);
  return out.length ? out.map((f) => `- ${f}`).join("\n") : "(empty so far)";
}

/** The brief a member gets: the goal, the whole plan, the hand-offs so far, and its own step. */
function brief(project: Project, step: Step): string {
  const n = project.steps.indexOf(step);
  const plan = project.steps.map((s, i) => `${i + 1}. ${s.memberName}: ${s.task} → delivers ${s.deliverable}${i === n ? "   ← you" : ""}`).join("\n");
  const handoffs = project.steps
    .slice(0, n)
    .filter((s) => s.handoff)
    .map((s) => `From ${s.memberName}:\n  Done: ${s.handoff!.done}\n  Next: ${s.handoff!.next}${s.handoff!.decisions ? `\n  Decisions: ${s.handoff!.decisions}` : ""}`)
    .join("\n");
  const answers = [
    ...(step.answers ?? []).map((a) => `You asked: ${a.question}\n${config.owner} answered: ${a.answer}`),
    ...(step.changes?.length
      ? [`You already did this step once (your hand-off: ${step.handoff?.done ?? "see the files"}). ${config.owner} looked at it and asked for ` +
         `${step.changes.length > 1 ? "these changes (the last is the newest)" : "this change"}:\n${step.changes.map((c) => `- ${c}`).join("\n")}\n` +
         `Change what you made in the folder accordingly; keep what they didn't mention.`]
      : []),
  ].join("\n");
  return [
    `The project: "${project.title}". ${config.owner}'s goal: ${project.goal}`,
    `The plan (${config.owner} approved it):\n${plan}`,
    `Hand-offs so far:\n${handoffs || "(you're first)"}`,
    `Files in the project folder (${project.folder}) now:\n${folderList(project.folder!)}`,
    ...(answers ? [`Earlier in this step:\n${answers}`] : []),
    `Your step: ${step.task}\nDeliver: ${step.deliverable}`,
  ].join("\n\n");
}

/** Queue the next step that's still to do, or finish the project. */
function startNext(project: Project) {
  if (project.status !== "running") return;
  const step = project.steps.find((s) => s.status === "todo");
  if (!step) {
    const failed = project.steps.some((s) => s.status === "failed");
    project.status = failed ? "failed" : "done";
    project.endedAt = new Date().toISOString();
    return saveProject(project);
  }
  const member = readEmployees().find((e) => e.id === step.memberId);
  if (!member) {
    step.status = "failed";
    step.summary = "That crew member no longer exists: add them back on the Crew page and try again, or skip this step.";
    project.status = "waiting";
    return saveProject(project);
  }
  // The run's id is on the step before it's queued: the queue may start it (and report it) straight away.
  const runId = newRunId();
  step.status = "queued";
  step.runIds.push(runId);
  saveProject(project);
  enqueue(member, step.task, "project", { id: runId, projectId: project.id, stepId: step.id, projectFolder: project.folder, brief: brief(project, step) });
}

/** A project step's run changed: move the board on. */
export function onStepRun(run: Run) {
  if (!run.projectId || !run.stepId) return;
  const project = readProject(run.projectId);
  const step = project?.steps.find((s) => s.id === run.stepId);
  if (!project || !step) return;
  // A run picking up where a cut-off one left off (sleep, a restart), or another go after a passing failure (no
  // network), carries on the same step.
  const before = run.resumeOf ?? run.retryOf;
  if (before && step.runIds[step.runIds.length - 1] === before) step.runIds.push(run.id);
  if (step.runIds[step.runIds.length - 1] !== run.id) return;
  if (project.status === "stopped") {
    if (run.status !== "queued" && run.status !== "running" && step.status !== "skipped") {
      step.status = run.status === "done" ? "done" : step.status;
      step.summary = run.summary;
      step.handoff = run.handoff ?? step.handoff;
      saveProject(project);
    }
    return;
  }
  switch (run.status) {
    case "queued":
      step.status = "queued";
      break;
    case "running":
      step.status = "working";
      break;
    case "needs_approval":
      step.status = "waiting";
      step.summary = run.summary;
      step.handoff = run.handoff;
      project.status = "waiting";
      break;
    case "done": {
      step.summary = run.summary;
      step.handoff = run.handoff;
      const made = (run.actions ?? [])
        .filter((a) => a.kind === "files" && a.outcome === "done")
        .map((a) => a.detail.replace(/^(Write|Edit) /, ""))
        .filter((f) => project.folder && f.startsWith(project.folder + "/"))
        .map((f) => f.slice(project.folder!.length + 1));
      step.files = [...new Set([...(step.files ?? []), ...made])];
      const later = project.steps.slice(project.steps.indexOf(step) + 1).some((s) => s.status === "todo");
      if (run.handoff?.question) {
        step.status = "question";
        project.status = "waiting";
      } else if (project.reviewHandoffs !== false && later) {
        step.status = "review"; // the owner checks the hand-off: Continue, Change something or Stop
        project.status = "waiting";
      } else {
        step.status = "done";
        project.status = "running";
      }
      break;
    }
    default: // failed, interrupted, over_budget
      if (run.willRetry) {
        // Cut off by sleep or a restart, or a passing failure (no network): another go comes on its own, so the step keeps going.
        step.status = "working";
        step.summary = run.status === "interrupted"
          ? "Cut off (the Mac slept or Genesis restarted); picking up again once the Mac is awake."
          : `Hit a snag (${run.error ?? "it didn't finish"}); trying again on its own shortly.`;
        break;
      }
      step.status = "failed";
      step.summary = run.summary ?? run.error;
      project.status = "waiting";
  }
  saveProject(project);
  if (step.status === "done") startNext(project);
}

/** The owner answers a member's question: the same member picks the step up again with the answer. */
export function answerStep(projectId: string, stepId: string, answer: string): string {
  const project = readProject(projectId);
  const step = project?.steps.find((s) => s.id === stepId);
  if (!project || !step) return "I can't find that.";
  if (step.status !== "question" || !step.handoff?.question) return "That step isn't waiting for an answer.";
  step.answers = [...(step.answers ?? []), { question: step.handoff.question, answer: answer.trim() }];
  step.status = "todo";
  project.status = "running";
  saveProject(project);
  startNext(project);
  return `Passed your answer to ${step.memberName}.`;
}

/** The owner checked a hand-off and is happy: the next member starts. Or a step didn't finish: it's tried again. */
export function continueProject(projectId: string): string {
  const project = readProject(projectId);
  const step = project?.steps.find((s) => s.status === "review");
  const stuck = project?.steps.find((s) => s.status === "failed");
  if (project && !step && stuck) return retryStep(project.id, stuck.id);
  if (!project || !step) return "Nothing is waiting for your OK there, and no step is stuck.";
  step.status = "done";
  project.status = "running";
  saveProject(project);
  startNext(project);
  const next = project.steps.find((s) => s.status === "queued" || s.status === "working");
  return next ? `Going on: ${next.memberName} is next.` : `“${project.title}” is done.`;
}

/**
 * The owner wants something changed in a hand-off (or in the last step's work, once it's done): the same member
 * does the step again with the change, then hands off again.
 */
export function changeStep(projectId: string, change: string, stepId?: string): string {
  const project = readProject(projectId);
  if (!project) return "I can't find that project.";
  const last = [...project.steps].reverse().find((s) => s.status === "done");
  const step = stepId ? project.steps.find((s) => s.id === stepId) : project.steps.find((s) => s.status === "review") ?? (project.status === "done" ? last : undefined);
  if (!step || !(step.status === "review" || (step.status === "done" && project.status === "done" && step === last))) return "There's no hand-off to change right now.";
  if (!change.trim()) return "Say what to change.";
  step.changes = [...(step.changes ?? []), change.trim()];
  step.status = "todo";
  project.status = "running";
  delete project.endedAt;
  saveProject(project);
  startNext(project);
  // A change can show a lasting preference ("always give me a dark version"): the member's playbook keeps those.
  const member = readEmployees().find((e) => e.id === step.memberId);
  if (member) void teach(member, "change", change, `${step.task} (deliverable: ${step.deliverable})`, project.title);
  return `Asked ${step.memberName} to change it: ${change.trim()}`;
}

/** Try a step that didn't finish again (or carry on after one was declined and the owner says go on). */
export function retryStep(projectId: string, stepId: string): string {
  const project = readProject(projectId);
  const step = project?.steps.find((s) => s.id === stepId);
  if (!project || !step) return "I can't find that.";
  if (step.status !== "failed") return "That step isn't stuck.";
  step.status = "todo";
  delete step.summary; // the old error, no longer true while it works
  project.status = "running";
  saveProject(project);
  startNext(project);
  return `Trying ${step.memberName}'s step again.`;
}

/** Skip a stuck step and go on with the next. */
export function skipStep(projectId: string, stepId: string): string {
  const project = readProject(projectId);
  const step = project?.steps.find((s) => s.id === stepId);
  if (!project || !step) return "I can't find that.";
  if (!["failed", "question", "todo"].includes(step.status)) return "That step can't be skipped now.";
  step.status = "skipped";
  project.status = "running";
  saveProject(project);
  startNext(project);
  return `Skipped ${step.memberName}'s step.`;
}

/** Projects in words, for Genesis. */
export function describeProject(p: Project): string {
  const head = `“${p.title}” (${p.status}${p.folder ? `, folder ${p.folder}` : ""}). Goal: ${p.goal}`;
  const steps = p.steps.map((s, i) => {
    const extra = s.status === "question" ? ` Asks: ${s.handoff?.question}` : s.handoff?.done ? ` ${s.handoff.done}${s.status === "review" ? ` Next: ${s.handoff.next}` : ""}` : s.summary ? ` ${s.summary}` : "";
    return `${i + 1}. ${s.memberName}${s.hire ? " (new)" : ""}: ${s.task} → ${s.deliverable}. [${STATUS_WORDS[s.status]}]${extra}`;
  });
  return [head, ...(p.note ? [`Why: ${p.note}`] : []), ...steps].join("\n");
}

/** Start-up: wire step runs to the board. */
export function startProjects() {
  onRunUpdate(onStepRun);
}

/** For tests: wait until a project reaches one of these states (or time runs out). */
export async function waitForProject(id: string, states: ProjectStatus[], seconds: number): Promise<Project | undefined> {
  for (let i = 0; i < seconds; i++) {
    const p = readProject(id);
    if (p && states.includes(p.status)) return p;
    await wait(1000);
  }
  return readProject(id);
}
