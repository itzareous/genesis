// The map of the owner: what they're good at, skills (and new ones as they learn them), how they work, their personality,
// what matters to them, stories worth telling, where they're heading. The resume (profile.json) says what they did; this
// says who they are, so a tailored resume, a cover letter or a note to a founder can lead with the right things.
// Items the owner gave are confirmed; ones Genesis or the crew noticed are suggestions until the owner keeps them, and
// only confirmed ones are used in anything written for them.
import { randomUUID } from "node:crypto";
import { z } from "zod";
import { readMemory } from "../tools/memory.js";
import { READING_MODEL, structured } from "./claude.js";
import { profileText } from "./profile.js";
import { read, readJobs, readProfile, write } from "./store.js";

export const ABOUT_KINDS = {
  strength: "What you're good at",
  skill: "Skills",
  style: "How you work",
  trait: "Personality",
  value: "What matters to you",
  story: "Stories worth telling",
  interest: "Interests",
  goal: "Where you're heading",
} as const;
export type AboutKind = keyof typeof ABOUT_KINDS;
export const ABOUT_KIND_IDS = Object.keys(ABOUT_KINDS) as [AboutKind, ...AboutKind[]];

export interface AboutItem {
  id: string;
  kind: AboutKind;
  text: string;
  /** What shows it: a project, a result, something they said. */
  evidence?: string;
  /** Who added it: "you", "Genesis", or a crew member's name. */
  source: string;
  added: string;
  /** For a skill: when they picked it up, if it's new ("2026-11"). */
  learned?: string;
  confirmed: boolean;
}

export interface About {
  items: AboutItem[];
  /** Answers to the questions below, in the owner's words. */
  answers: Record<string, string>;
  builtAt?: string;
}

/** Questions that draw out what a resume can't say. */
export const ABOUT_QUESTIONS: Record<string, string> = {
  comeTo: "What do people come to you for?",
  proud: "The piece of work you're proudest of, and why",
  energy: "What kind of work gives you energy, and what drains you?",
  style: "How do you work best (alone or in a team, pace, structure)?",
  learning: "What are you learning right now?",
  next: "What do you want your next role to let you do?",
  different: "What makes you different from others with a similar resume?",
};

export const readAbout = (): About => {
  const a = read<About>("about.json", { items: [], answers: {} });
  return { items: a.items ?? [], answers: a.answers ?? {}, builtAt: a.builtAt };
};
const writeAbout = (a: About) => write("about.json", a);

const same = (a: string, b: string) => a.trim().toLowerCase().replace(/[^\p{L}\p{N} ]/gu, "") === b.trim().toLowerCase().replace(/[^\p{L}\p{N} ]/gu, "");

/** Add something to the map. A repeat of what's there is ignored (or confirms it, when the owner says it). */
export function addAbout(item: { kind: AboutKind; text: string; evidence?: string; learned?: string }, source: string, confirmed: boolean): string {
  const a = readAbout();
  const text = item.text.replace(/\s+/g, " ").trim().replace(/[.;,]+$/, "");
  if (!text) return "Nothing to add.";
  const had = a.items.find((x) => x.kind === item.kind && same(x.text, text));
  if (had) {
    if (confirmed && !had.confirmed) {
      had.confirmed = true;
      writeAbout(a);
      return `Kept: ${text}.`;
    }
    return `Already there: ${text}.`;
  }
  a.items.push({ id: randomUUID().slice(0, 8), kind: item.kind, text, evidence: item.evidence?.trim() || undefined, learned: item.learned?.trim() || undefined,
    source, added: new Date().toISOString(), confirmed });
  writeAbout(a);
  return confirmed ? `Added to ${ABOUT_KINDS[item.kind].toLowerCase()}: ${text}.` : `Suggested (${ABOUT_KINDS[item.kind].toLowerCase()}): ${text}. It's used once they keep it.`;
}

export function changeAbout(id: string, change: { confirmed?: boolean; text?: string; remove?: boolean }): boolean {
  const a = readAbout();
  const i = a.items.findIndex((x) => x.id === id);
  if (i < 0) return false;
  if (change.remove) a.items.splice(i, 1);
  else {
    if (change.confirmed !== undefined) a.items[i].confirmed = change.confirmed;
    if (change.text?.trim()) a.items[i].text = change.text.trim();
  }
  writeAbout(a);
  return true;
}

export function answerAbout(key: string, value: string) {
  const a = readAbout();
  const v = value.trim();
  if (v) a.answers[key] = v;
  else delete a.answers[key];
  writeAbout(a);
}

/** The confirmed map, for anything written for the owner (and the crew's view of them). Empty if there's nothing. */
export function aboutText(): string {
  const a = readAbout();
  const kept = a.items.filter((x) => x.confirmed);
  const answers = Object.entries(a.answers).filter(([k, v]) => v && ABOUT_QUESTIONS[k]);
  if (!kept.length && !answers.length) return "";
  const groups = ABOUT_KIND_IDS.map((k) => {
    const items = kept.filter((x) => x.kind === k);
    return items.length ? `${ABOUT_KINDS[k]}:\n${items.map((x) => `- ${x.text}${x.learned ? ` (since ${x.learned})` : ""}${x.evidence ? ` [${x.evidence}]` : ""}`).join("\n")}` : "";
  }).filter(Boolean);
  return [
    `Who they are (their own map, confirmed by them; use it for emphasis, tone and stories, never as job history the resume doesn't have):`,
    ...groups,
    ...(answers.length ? [`In their words:\n${answers.map(([k, v]) => `- ${ABOUT_QUESTIONS[k]} ${v}`).join("\n")}`] : []),
  ].join("\n");
}

const Suggestions = z.object({
  items: z.array(z.object({
    kind: z.enum(ABOUT_KIND_IDS),
    text: z.string().describe("Short, in second person or as a plain phrase: 'Turns vague ideas into shipped products fast'"),
    evidence: z.string().describe("What shows it, from the material: a role, project, result or something they said"),
  })).max(30),
});

/** Suggestions for the map from the resume, the owner's answers, Genesis's memory of them and their job decisions. */
export async function buildAbout(): Promise<string> {
  const a = readAbout();
  if (!readProfile().experience.length && !Object.keys(a.answers).length) throw new Error("Add your resume or answer a few questions first.");
  const decisions = readJobs().filter((j) => j.decidedAt).slice(-30)
    .map((j) => `- ${j.status}: ${j.title} at ${j.company}${j.feedback ? ` ("${j.feedback}")` : ""}`).join("\n");
  const prompt = [
    `Suggest items for a map of this person: strengths, skills, how they work, personality, values, stories worth telling (achievements with a result), interests and goals. It's used to tailor resumes and cover letters and to pick jobs, so be specific and useful, not flattering.`,
    `Every item must be shown by the material below; give the evidence. No guesses about personality beyond what the material shows. Skip anything already on the map.`,
    `\n<resume>\n${profileText().slice(0, 12_000)}\n</resume>`,
    `<their answers>\n${Object.entries(a.answers).map(([k, v]) => `${ABOUT_QUESTIONS[k] ?? k} ${v}`).join("\n") || "(none)"}\n</their answers>`,
    `<what their assistant remembers about them>\n${readMemory().slice(-6000) || "(nothing)"}\n</what their assistant remembers about them>`,
    `<jobs they said yes or no to>\n${decisions || "(none)"}\n</jobs they said yes or no to>`,
    `<already on the map>\n${a.items.map((x) => `${x.kind}: ${x.text}`).join("\n") || "(empty)"}\n</already on the map>`,
  ].join("\n");
  const { items } = await structured(prompt, Suggestions, { model: READING_MODEL, minutes: 4 });
  let added = 0;
  for (const it of items) if (addAbout(it, "Genesis", false).startsWith("Suggested")) added++;
  const after = readAbout();
  after.builtAt = new Date().toISOString();
  writeAbout(after);
  return added ? `${added} suggestions to look at: keep the ones that are true.` : "Nothing new to suggest.";
}
