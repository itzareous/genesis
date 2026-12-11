import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { query, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config, DATA } from "./config.js";
import { noteRateLimit } from "./usage.js";

/**
 * Routines: tasks the owner showed Genesis once (Teach by watching, Teach.swift), written up as steps they review.
 *
 *   data/recordings/<id>/recording.json   what the app recorded: clicks (app, window, what was clicked), typing (never
 *                                          in password fields), keys, app switches; plus a few shot-N.jpg
 *   data/routines/<id>.json               the routine: draft until the owner saves it
 *
 * The recording (and its screenshots) is deleted as soon as the routine is saved or discarded. What the owner said
 * while showing it comes from the day's transcript (their voice only).
 */

const DIR = join(DATA, "routines");
const RECORDINGS = join(DATA, "recordings");

export interface Routine {
  id: string;
  title: string;
  /** When to use it, in a sentence. */
  when: string;
  /** What changes each time ("client name"), with what it was in the recording. */
  inputs: { name: string; example: string }[];
  steps: string[];
  apps: string[];
  /** Where it's done: apps on the screen, or a website (a member's browser can do those). */
  needs: ("screen" | "browser")[];
  status: "drafting" | "draft" | "saved" | "failed";
  error?: string;
  created: string;
  savedAt?: string;
  /** The recording it came from, until it's saved or discarded. */
  recording?: string;
}

const file = (id: string) => join(DIR, `${id}.json`);

export function readRoutine(id: string): Routine | undefined {
  try {
    return JSON.parse(readFileSync(file(id), "utf8"));
  } catch {
    return undefined;
  }
}

export function listRoutines(): Routine[] {
  if (!existsSync(DIR)) return [];
  return readdirSync(DIR)
    .filter((f) => f.endsWith(".json"))
    .map((f) => readRoutine(f.slice(0, -5)))
    .filter((r): r is Routine => Boolean(r))
    .sort((a, b) => b.created.localeCompare(a.created));
}

type Listener = (r: Routine) => void;
const listeners: Listener[] = [];
export const onRoutineUpdate = (fn: Listener) => listeners.push(fn);

export function saveRoutine(r: Routine) {
  mkdirSync(DIR, { recursive: true });
  writeFileSync(file(r.id), JSON.stringify(r, null, 2));
  for (const fn of listeners) fn(r);
}

/** A recording's folder, only ever inside data/recordings (the app sends the path). */
function recordingDir(idOrPath: string): string | undefined {
  const dir = resolve(idOrPath.includes("/") ? idOrPath : join(RECORDINGS, idOrPath));
  return dir.startsWith(RECORDINGS + "/") && existsSync(join(dir, "recording.json")) ? dir : undefined;
}

function deleteRecording(id?: string) {
  const dir = id ? recordingDir(id) : undefined;
  if (dir) rmSync(dir, { recursive: true, force: true });
}

interface RecordingEvent {
  t: number;
  type: string;
  app?: string;
  window?: string;
  role?: string;
  name?: string;
  field?: string;
  text?: string;
  keys?: string;
  direction?: string;
  shot?: string;
  password_field?: boolean;
}

/** The recording as numbered lines for the model ("12.4s  click  Safari · “Invoices” window · button “Export”"). */
export function describeRecording(events: RecordingEvent[]): string {
  return events
    .map((e) => {
      const where = [e.app, e.window ? `“${e.window}” window` : ""].filter(Boolean).join(" · ");
      const what =
        e.type === "click" || e.type === "right_click"
          ? `${e.type === "right_click" ? "right-click" : "click"} ${e.role ?? ""}${e.name ? ` “${e.name}”` : ""}${e.password_field ? " (a password field)" : ""}`
          : e.type === "typed"
          ? `type into ${e.field ? `“${e.field}”` : "the field"}: ${e.text?.startsWith("[password") ? e.text : JSON.stringify(e.text)}`
          : e.type === "key"
          ? `press ${e.keys}`
          : e.type === "switch"
          ? `switch to ${e.app}`
          : e.type === "scroll"
          ? `scroll ${e.direction}`
          : e.type;
      return `${e.t.toFixed(1)}s  ${what}${where && e.type !== "switch" ? `   [${where}]` : ""}${e.shot ? `   (screenshot ${e.shot})` : ""}`;
    })
    .join("\n");
}

/** What the owner said while showing it: their own voice only, from the day's transcript. */
function narration(startedAt: string, endedAt: string): string[] {
  const start = Date.parse(startedAt) - 5_000;
  const end = Date.parse(endedAt) + 5_000;
  const days = [...new Set([startedAt.slice(0, 10), endedAt.slice(0, 10)])];
  const lines: string[] = [];
  for (const day of days) {
    const f = join(DATA, "days", `${day}.jsonl`);
    if (!existsSync(f)) continue;
    for (const line of readFileSync(f, "utf8").split("\n")) {
      try {
        const s = JSON.parse(line);
        const at = Date.parse(s.at);
        if (at >= start && at <= end && s.by !== "other" && s.to !== "genesis" && s.text) {
          lines.push(`${((at - Date.parse(startedAt)) / 1000).toFixed(0)}s  “${s.text}”`);
        }
      } catch {
        // a half-written line
      }
    }
  }
  return lines;
}

const DraftSchema = z.object({
  title: z.string().min(2).max(80),
  when: z.string().min(3).max(300),
  inputs: z.array(z.object({ name: z.string().min(1).max(60), example: z.string().max(200) })).max(8),
  steps: z.array(z.string().min(3).max(400)).min(1).max(30),
  apps: z.array(z.string().max(60)).max(10),
  needs: z.array(z.enum(["screen", "browser"])).max(2),
});

function draftPrompt(steps: string, said: string[]): string {
  return [
    `${config.owner} just showed you a task on their Mac, once, so you can do it for them from now on. Below is what they did`,
    `(each click with the app, window and what was clicked; what they typed, but never in password fields; keys; app`,
    `switches), ${said.length ? "what they said while showing you, " : ""}and a few screenshots.`,
    ``,
    `Write it up as a routine: the general task, not this one time.`,
    `- title: 2–5 words, e.g. "Send monthly invoice".`,
    `- when: one sentence, when ${config.owner} would want it done.`,
    `- inputs: the details that will change each time (a client's name, an amount, a date), each with what it was this time.`,
    `  Things that are the same every time are not inputs.`,
    `- steps: plain, numbered-in-order instructions someone could follow on this Mac: which app, which button or menu`,
    `  (by its name), what to type (with {input name} where an input goes). Merge fiddly clicks into one step where natural;`,
    `  leave out mistakes they undid and wandering. Never include a password: where one was typed, the step says to`,
    `  stop and ask ${config.owner} to sign in.`,
    `- apps: the apps used. needs: "screen" if it uses apps on the Mac, "browser" if it's done on a website (both if both).`,
    `Only what they did or said: don't add assumptions (no currency, units, formats or checks they didn't show).`,
    ``,
    `Reply with only this JSON: {"title": "...", "when": "...", "inputs": [{"name": "...", "example": "..."}], "steps": ["..."], "apps": ["..."], "needs": ["screen"]}`,
    ``,
    `What they did:`,
    steps,
    ...(said.length ? [``, `What they said:`, ...said] : []),
  ].join("\n");
}

/**
 * Turn a finished recording into a draft routine (Opus reads the steps, the narration and the screenshots).
 * Resolves with the routine (status "draft", or "failed" with why). The recording is kept until save or discard.
 */
export async function draftRoutine(recording: string, ask = askDrafter): Promise<Routine> {
  const dir = recordingDir(recording);
  const id = (dir ?? recording).split("/").pop()!.replace(/^rec-/, "");
  const routine: Routine = { id, title: "New routine", when: "", inputs: [], steps: [], apps: [], needs: [], status: "drafting", created: new Date().toISOString(), recording: dir?.split("/").pop() };
  saveRoutine(routine);
  try {
    if (!dir) throw new Error("the recording isn't there");
    const rec = JSON.parse(readFileSync(join(dir, "recording.json"), "utf8"));
    const events: RecordingEvent[] = rec.events ?? [];
    const shots = readdirSync(dir).filter((f) => /^shot-\d+\.jpg$/.test(f)).sort((a, b) => Number(a.match(/\d+/)![0]) - Number(b.match(/\d+/)![0]));
    const images = shots.map((f) => ({ name: f, data: readFileSync(join(dir, f)).toString("base64") }));
    const text = await ask(draftPrompt(describeRecording(events), narration(rec.startedAt, rec.endedAt)), images);
    const json = text.match(/\{[\s\S]*\}/)?.[0];
    if (!json) throw new Error("the routine didn't come back as JSON");
    const d = DraftSchema.parse(JSON.parse(json));
    Object.assign(routine, d, { status: "draft" });
  } catch (err) {
    routine.status = "failed";
    routine.error = (err as Error).message;
  }
  saveRoutine(routine);
  return routine;
}

async function askDrafter(prompt: string, images: { name: string; data: string }[]): Promise<string> {
  let text = "";
  async function* messages(): AsyncIterable<SDKUserMessage> {
    const content = [
      ...images.flatMap((i) => [
        { type: "text" as const, text: `Screenshot ${i.name}:` },
        { type: "image" as const, source: { type: "base64" as const, media_type: "image/jpeg" as const, data: i.data } },
      ]),
      { type: "text" as const, text: prompt },
    ];
    yield { type: "user", message: { role: "user", content }, parent_tool_use_id: null };
  }
  for await (const msg of query({
    prompt: messages(),
    options: {
      model: process.env.GENESIS_PLANNER_MODEL || config.model || "claude-opus-5-5",
      systemPrompt: `You are ${config.name}, ${config.owner}'s assistant. You turn a task ${config.owner} showed you into a routine. Reply with JSON only.`,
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
      else throw new Error(`writing the routine stopped (${msg.subtype})`);
      break;
    }
  }
  return text;
}

/** The owner saves the routine (with their edits): it's kept, and the recording and screenshots are deleted. */
export function keepRoutine(id: string, edits: Partial<Pick<Routine, "title" | "when" | "inputs" | "steps">> = {}): Routine | string {
  const r = readRoutine(id);
  if (!r) return "I can't find that routine.";
  const steps = (edits.steps ?? r.steps).map((s) => s.trim()).filter(Boolean);
  if (!steps.length) return "A routine needs at least one step.";
  Object.assign(r, {
    title: (edits.title ?? r.title).trim() || r.title,
    when: (edits.when ?? r.when).trim(),
    inputs: (edits.inputs ?? r.inputs).filter((i) => i.name.trim()),
    steps,
    status: "saved",
    savedAt: new Date().toISOString(),
  });
  deleteRecording(r.recording);
  delete r.recording;
  saveRoutine(r);
  return r;
}

/** Discard a draft, or delete a saved routine: gone, with its recording. */
export function discardRoutine(id: string): string {
  const r = readRoutine(id);
  if (!r) return "I can't find that routine.";
  deleteRecording(r.recording);
  rmSync(file(id), { force: true });
  for (const fn of listeners) fn({ ...r, status: "failed", error: "deleted" });
  return `“${r.title}” is gone.`;
}

/** Find a saved routine by (part of) its title. */
export function findRoutine(name: string): Routine | undefined {
  const n = name.toLowerCase().replace(/\broutine\b/g, "").trim();
  const saved = listRoutines().filter((r) => r.status === "saved");
  return saved.find((r) => r.title.toLowerCase() === n) ?? saved.find((r) => r.title.toLowerCase().includes(n) || n.includes(r.title.toLowerCase()));
}

/** The routine as instructions, with this time's details filled in. */
export function routineTask(r: Routine, details: Record<string, string> = {}): string {
  const fill = (s: string) => s.replace(/\{([^}]+)\}/g, (_, k: string) => details[k] ?? details[k.toLowerCase()] ?? `{${k}}`);
  const missing = r.inputs.filter((i) => !details[i.name] && !details[i.name.toLowerCase()]).map((i) => i.name);
  return [
    `Do ${config.owner}'s routine “${r.title}”${r.apps.length ? ` (in ${r.apps.join(", ")})` : ""}, step by step:`,
    ...r.steps.map((s, i) => `${i + 1}. ${fill(s)}`),
    ...(Object.keys(details).length ? [``, `This time: ${Object.entries(details).map(([k, v]) => `${k} = ${v}`).join("; ")}.`] : []),
    ...(missing.length ? [``, `Not given: ${missing.join(", ")}. If a step needs one, stop and say so rather than guessing.`] : []),
    ``,
    `If something on screen doesn't match a step (a button's gone, an error), stop and say what you see. If a sign-in is needed, stop and ask ${config.owner}.`,
  ].join("\n");
}
