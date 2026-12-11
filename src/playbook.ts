import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { randomUUID } from "node:crypto";
import { config, DATA } from "./config.js";
import { oneShot } from "./days.js";

/**
 * Each crew member's "how you like it" playbook: a short list of lasting preferences about its work, learned from
 * the owner's feedback or written by them, and given to the member on every run (above its own work notes).
 *
 *   data/employees/<id>/playbook.json    { rules: Rule[] }
 *
 * Feedback that teaches (each goes through learn(), which keeps only lasting preferences, not one-off fixes):
 *   change   what they typed in "Change something" on a project hand-off
 *   decline  why they declined something the member asked to do
 *   told     "tell the logo designer I always want PNGs too" (Genesis's teach_crew_member tool)
 * and edited: rules they add or change themselves on the member's page (kept as written).
 * Learned rules are added straight away; the app shows what was learned, with Undo.
 */

export type RuleSource = "change" | "decline" | "told" | "edited";

export interface Rule {
  id: string;
  text: string;
  source: RuleSource;
  /** Where it came from, in a few words: "Leaf Tea Shop", "an email to a client". */
  from?: string;
  at: string;
}

/** What one piece of feedback taught: rules added, and rules it replaced (a newer preference wins). */
export interface Lesson {
  memberId: string;
  added: Rule[];
  replaced: Rule[];
}

export const MAX_RULES = 15;

const file = (memberId: string) => join(DATA, "employees", memberId, "playbook.json");

export function readPlaybook(memberId: string): Rule[] {
  try {
    const rules = JSON.parse(readFileSync(file(memberId), "utf8"))?.rules;
    return Array.isArray(rules) ? rules : [];
  } catch {
    return [];
  }
}

function save(memberId: string, rules: Rule[]) {
  mkdirSync(join(DATA, "employees", memberId), { recursive: true });
  writeFileSync(file(memberId), JSON.stringify({ rules }, null, 2) + "\n");
}

const clean = (text: string) => text.replace(/\s+/g, " ").trim().slice(0, 300);

/** The owner adds a rule themselves (kept exactly as written). */
export function addRule(memberId: string, text: string, source: RuleSource = "edited", from?: string): Rule | undefined {
  const t = clean(text);
  if (!t) return undefined;
  const rules = readPlaybook(memberId);
  const rule: Rule = { id: randomUUID().slice(0, 8), text: t, source, ...(from ? { from } : {}), at: new Date().toISOString() };
  save(memberId, trim([...rules, rule]));
  return rule;
}

/** The owner rewrites a rule (it becomes theirs). */
export function editRule(memberId: string, ruleId: string, text: string): boolean {
  const rules = readPlaybook(memberId);
  const rule = rules.find((r) => r.id === ruleId);
  if (!rule || !clean(text)) return false;
  rule.text = clean(text);
  rule.source = "edited";
  rule.at = new Date().toISOString();
  save(memberId, rules);
  return true;
}

/** Remove rules (the owner's ✕, or Undo on something just learned, which also brings back what it replaced). */
export function removeRules(memberId: string, ruleIds: string[], restore: Rule[] = []): void {
  const rules = readPlaybook(memberId).filter((r) => !ruleIds.includes(r.id));
  const back = restore.filter((r) => !rules.some((x) => x.id === r.id));
  save(memberId, trim([...rules, ...back]));
}

/** Over the limit: the oldest learned rules go first; the owner's own are kept. */
function trim(rules: Rule[]): Rule[] {
  const out = [...rules];
  while (out.length > MAX_RULES) {
    const i = out.findIndex((r) => r.source !== "edited");
    out.splice(i === -1 ? 0 : i, 1);
  }
  return out;
}

/** For the member's instructions. Empty when there's nothing yet. */
export function playbookText(memberId: string): string {
  const rules = readPlaybook(memberId);
  if (!rules.length) return "";
  return (
    `How ${config.owner} likes your work (lasting preferences from their feedback; follow them unless a task says otherwise):\n` +
    rules.map((r) => `- ${r.text}`).join("\n")
  );
}

function prompt(member: { name: string; role: string }, kind: Exclude<RuleSource, "edited">, feedback: string, context: string, rules: Rule[]) {
  const what = {
    change: `${config.owner} asked ${member.name} to change a piece of work, with these words`,
    decline: `${config.owner} declined something ${member.name} asked to do, and said why`,
    told: `${config.owner} told ${config.name} to pass this on to ${member.name}`,
  }[kind];
  return (
    `You keep the playbook for ${member.name} (${member.role}), a member of ${config.owner}'s crew of AI helpers: a short ` +
    `list of lasting preferences about how ${config.owner} likes this member's work. It's given to ${member.name} on every task.\n\n` +
    `${what}:\n"${feedback}"\n` +
    (context ? `It was about: ${context}\n` : "") +
    `\nDecide what this teaches for future work.\n` +
    (kind === "told"
      ? `${config.owner} wants this kept: turn it into one or two clear rules (keep their meaning; don't add anything).\n`
      : `Keep only lasting preferences: things that will apply to future tasks too (taste, format, what to always or never ` +
        `do, tone, who to involve). A fix for this one piece of work only ("make the leaf rounder", "move the meeting to 3pm") ` +
        `teaches nothing: then add nothing. When unsure, add nothing.\n`) +
    `Each rule is one short instruction to ${member.name}, e.g. "Always include a version for dark backgrounds." ` +
    `Refer to ${config.owner} by name, never as he, she, him or her. ` +
    `Don't repeat a rule already kept. If a kept rule now conflicts with what ${config.owner} said, replace it. ` +
    `At most 2 new rules; the playbook holds at most ${MAX_RULES}.\n\n` +
    `Reply with JSON only, exactly: {"add": ["..."], "replace": [{"n": number, "text": "..."}]}\n\n` +
    `Rules kept now:\n${rules.length ? rules.map((r, i) => `${i + 1}. ${r.text}`).join("\n") : "(none)"}`
  );
}

/** Parse the model's JSON (tolerating a code fence or a sentence around it). */
function parse(raw: string): { add: string[]; replace: { n: number; text: string }[] } {
  const json = raw.slice(raw.indexOf("{"), raw.lastIndexOf("}") + 1);
  const out = JSON.parse(json);
  return {
    add: Array.isArray(out.add) ? out.add.filter((x: unknown) => typeof x === "string" && x.trim()).slice(0, 2) : [],
    replace: Array.isArray(out.replace) ? out.replace.filter((x: any) => Number.isInteger(x?.n) && typeof x?.text === "string" && x.text.trim()) : [],
  };
}

/**
 * Learn from one piece of feedback. Rules are added straight away (the caller tells the owner, with Undo).
 * `apply: false` only reports what would be learned (tests). The model call is injectable for tests too.
 */
export async function learn(
  member: { id: string; name: string; role: string },
  kind: Exclude<RuleSource, "edited">,
  feedback: string,
  context = "",
  from?: string,
  { apply = true, ask = oneShot }: { apply?: boolean; ask?: (prompt: string) => Promise<string> } = {},
): Promise<Lesson> {
  const lesson: Lesson = { memberId: member.id, added: [], replaced: [] };
  if (!clean(feedback)) return lesson;
  const rules = readPlaybook(member.id);
  const out = parse(await ask(prompt(member, kind, clean(feedback), clean(context), rules)));
  const now = new Date().toISOString();
  const next = [...rules];
  for (const { n, text } of out.replace) {
    const old = rules[n - 1];
    const i = next.findIndex((r) => r.id === old?.id);
    if (i === -1) continue;
    lesson.replaced.push(old);
    const rule: Rule = { id: randomUUID().slice(0, 8), text: clean(text), source: kind, ...(from ? { from } : {}), at: now };
    next[i] = rule;
    lesson.added.push(rule);
  }
  for (const text of out.add) {
    if (next.some((r) => r.text.toLowerCase() === clean(text).toLowerCase())) continue;
    const rule: Rule = { id: randomUUID().slice(0, 8), text: clean(text), source: kind, ...(from ? { from } : {}), at: now };
    next.push(rule);
    lesson.added.push(rule);
  }
  if (apply && lesson.added.length) save(member.id, trim(next));
  return lesson;
}

/** "Logo designer learned: Always include a dark version." for a note or a spoken reply ("" if nothing). */
export function describeLesson(name: string, lesson: Lesson): string {
  if (!lesson.added.length) return "";
  return `${name} learned: ${lesson.added.map((r) => r.text.replace(/\.?$/, ".")).join(" ")}`;
}

type LessonListener = (lesson: Lesson, memberName: string) => void;
const listeners: LessonListener[] = [];
/** Told whenever something is learned (core.ts shows it in the app, with Undo). */
export const onLesson = (fn: LessonListener) => listeners.push(fn);

/** learn(), then tell the listeners. Never throws: feedback still goes through if learning fails. */
export async function teach(
  member: { id: string; name: string; role: string },
  kind: Exclude<RuleSource, "edited">,
  feedback: string,
  context = "",
  from?: string,
): Promise<Lesson> {
  try {
    const lesson = await learn(member, kind, feedback, context, from);
    if (lesson.added.length) for (const fn of listeners) fn(lesson, member.name);
    return lesson;
  } catch (err) {
    process.stderr.write(`playbook: couldn't learn from ${kind} for ${member.name}: ${(err as Error).message}\n`);
    return { memberId: member.id, added: [], replaced: [] };
  }
}
