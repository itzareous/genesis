// The owner's resumes: several versions, each named and kept as uploaded (data/career/resumes/<id>.<ext>), with the
// facts read from it (resumes.json). Some versions leave jobs out on purpose (two jobs at once, a role that isn't for
// every application), so:
//   - the search and the scoring use all of them together: profile.json is every version merged (plus the owner's
//     answers for forms), each role marked with the versions it's on (on);
//   - anything written for one application uses exactly one version, and only that version's facts (versionText):
//     the owner's pick for the job, else the scoring's suggestion, else the default.
import { randomUUID } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, rmSync } from "node:fs";
import { basename, extname, join } from "node:path";
import { profileText, readResumeFile } from "./profile.js";
import {
  CAREER, emptyProfile, ownerTyped, read, readJobs, readPreferences, readProfile, write, writePreferences, writeProfile,
  type Experience, type Facts, type Job, type Profile,
} from "./store.js";

export interface Resume {
  id: string;
  name: string;
  /** The copy kept here, and the file's name when it was added. */
  file: string;
  original: string;
  addedAt: string;
  facts: Facts;
}

interface Shelf {
  resumes: Resume[];
  defaultId?: string;
}

const SHELF = "resumes.json";
const DIR = join(CAREER, "resumes");

/** Before versions there was one resume, in profile.json: it becomes the first version. */
function migrate() {
  if (existsSync(join(CAREER, SHELF))) return;
  const p = readProfile();
  if (!p.experience.length && !p.skills.length) return;
  const id = randomUUID().slice(0, 8);
  // The old copy (data/career/resume.<ext>), looked for in this data folder: profile.json's path may be another copy's.
  const old = p.source ? join(CAREER, basename(p.source)) : "";
  let file = "";
  if (old && existsSync(old)) {
    mkdirSync(DIR, { recursive: true });
    file = join(DIR, `${id}${extname(old).toLowerCase()}`);
    copyFileSync(old, file);
  }
  const { answers: _a, myLinks: _m, contact: _c, source: _s, resumes: _r, updatedAt, ...facts } = p;
  const r: Resume = { id, name: "Main resume", file, original: basename(old), addedAt: updatedAt ?? new Date().toISOString(), facts };
  save({ resumes: [r], defaultId: id });
  if (file) rmSync(old, { force: true }); // only once the new copy is in place and listed
}

export function readResumes(): Shelf {
  migrate();
  const s = read<Shelf>(SHELF, { resumes: [] });
  if (s.resumes.length && !s.resumes.some((r) => r.id === s.defaultId)) s.defaultId = s.resumes[0].id;
  return s;
}

/** The default first. */
export const resumesInOrder = (s = readResumes()) => [...s.resumes].sort((a, b) => Number(b.id === s.defaultId) - Number(a.id === s.defaultId));
export const defaultResume = (s = readResumes()): Resume | undefined => s.resumes.find((r) => r.id === s.defaultId);
export const findResume = (idOrName: string, s = readResumes()) =>
  s.resumes.find((r) => r.id === idOrName) ?? s.resumes.find((r) => r.name.toLowerCase() === idOrName.trim().toLowerCase());

/** Kept, and profile.json rebuilt from it. */
function save(s: Shelf) {
  write(SHELF, s);
  writeProfile(merged(s));
}

const nameFrom = (path: string) =>
  basename(path, extname(path)).replace(/[_]+/g, " ").replace(/\s+/g, " ").trim() || "Resume";

function unique(name: string, s: Shelf, except?: string): string {
  const taken = new Set(s.resumes.filter((r) => r.id !== except).map((r) => r.name.toLowerCase()));
  let n = name, i = 2;
  while (taken.has(n.toLowerCase())) n = `${name} (${i++})`;
  return n;
}

/** Read a resume file and keep it as a new version (the default if it's the first). Seeds an empty search from it. */
export async function addResume(path: string, name?: string): Promise<Resume> {
  const { facts, search } = await readResumeFile(path);
  const id = randomUUID().slice(0, 8);
  mkdirSync(DIR, { recursive: true });
  const file = join(DIR, `${id}${extname(path).toLowerCase() || ".txt"}`);
  copyFileSync(path, file);
  const s = readResumes(); // read after the (slow) reading: another version may have been added meanwhile
  const r: Resume = { id, name: unique(name?.trim() || nameFrom(path), s), file, original: basename(path), addedAt: new Date().toISOString(), facts };
  s.resumes.push(r);
  s.defaultId ??= id;
  save(s);
  const prefs = readPreferences();
  if (!prefs.roles.length) prefs.roles = search.roles;
  if (!prefs.keywords.length) prefs.keywords = search.keywords;
  if (!prefs.seniority) prefs.seniority = search.seniority;
  writePreferences(prefs);
  return r;
}

export function renameResume(id: string, name: string): string {
  const s = readResumes();
  const r = s.resumes.find((x) => x.id === id);
  if (!r) return "That resume isn't there any more.";
  if (!name.trim()) return "Give it a name.";
  r.name = unique(name.trim(), s, id);
  save(s);
  return `Renamed it “${r.name}”.`;
}

export function setDefaultResume(id: string): string {
  const s = readResumes();
  const r = s.resumes.find((x) => x.id === id);
  if (!r) return "That resume isn't there any more.";
  s.defaultId = id;
  save(s);
  return `“${r.name}” is your default resume now.`;
}

export function removeResume(id: string): string {
  const s = readResumes();
  const r = s.resumes.find((x) => x.id === id);
  if (!r) return "That resume isn't there any more.";
  s.resumes = s.resumes.filter((x) => x.id !== id);
  if (s.defaultId === id) s.defaultId = s.resumes[0]?.id;
  if (r.file.startsWith(DIR) && !s.resumes.some((x) => x.file === r.file)) rmSync(r.file, { force: true });
  save(s);
  return s.resumes.length ? `Removed “${r.name}”.` : `Removed “${r.name}”. Add a resume to keep the job search going.`;
}

// ---------- All versions together (the search and the scoring) ----------

const norm = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
const unionBy = <T>(lists: T[][], key: (x: T) => string): T[] => {
  const seen = new Set<string>(), out: T[] = [];
  for (const x of lists.flat()) if (!seen.has(key(x))) { seen.add(key(x)); out.push(x); }
  return out;
};

/** Newest first, from the dates as written ("Mar 2022", "Present"); roles with no readable date go last. */
function when(e: Experience): number {
  if (e.end && /present|current|now/i.test(e.end)) return Number.MAX_SAFE_INTEGER;
  const t = Date.parse(e.end ?? "") || Date.parse(e.start ?? "");
  return Number.isNaN(t) ? -Infinity : t;
}

/** Every version merged: the default's name, headline, contact and summary; every role, project, skill and school on any of them. */
function merged(s: Shelf): Profile {
  const mine = ownerTyped();
  const order = resumesInOrder(s);
  if (!order.length) return { ...emptyProfile(), ...mine };
  const experience: Experience[] = [];
  for (const r of order) {
    for (const e of r.facts.experience) {
      const have = experience.find((x) => norm(x.company) === norm(e.company) && norm(x.title) === norm(e.title));
      if (have) {
        if (!have.on!.includes(r.id)) have.on!.push(r.id);
      } else experience.push({ ...e, on: [r.id] });
    }
  }
  experience.sort((a, b) => when(b) - when(a)); // stable: same-dated roles keep the default's order
  const facts = order.map((r) => r.facts);
  return {
    ...order[0].facts,
    links: unionBy(facts.map((f) => f.links), (l) => norm(l.url)),
    experience,
    projects: unionBy(facts.map((f) => f.projects), (p) => norm(p.name)),
    skills: unionBy(facts.map((f) => f.skills), norm),
    education: unionBy(facts.map((f) => f.education), (e) => `${norm(e.school)}|${norm(e.qualification)}`),
    certifications: unionBy(facts.map((f) => f.certifications), norm),
    languages: unionBy(facts.map((f) => f.languages), norm),
    ...mine,
    source: order[0].file,
    resumes: order.map((r) => ({ id: r.id, name: r.name })),
  };
}

/** For the scoring: which roles each version has, so it can say which one to apply with. Empty with one version. */
export function versionsSummary(s = readResumes()): string {
  if (s.resumes.length < 2) return "";
  return [
    `They keep ${s.resumes.length} versions of their resume and leave some roles off some versions on purpose. The profile above has every role from all of them. The versions:`,
    ...resumesInOrder(s).map((r) => `- “${r.name}”${r.id === s.defaultId ? " (default)" : ""}: ${r.facts.experience.map((e) => `${e.title} at ${e.company}`).join("; ") || "no roles"}`),
  ].join("\n");
}

// ---------- One version (anything written for an application) ----------

/** One version as the agent reads it, with the owner's answers for forms, links and contact details. */
export const versionText = (r: Resume) => profileText({ ...r.facts, ...ownerTyped() });

/** The version to use for a job: the owner's pick, else the scoring's suggestion, else the default. */
export function resumeForJob(job: Pick<Job, "resume">, s = readResumes()): Resume | undefined {
  return (job.resume ? s.resumes.find((r) => r.id === job.resume) : undefined) ?? defaultResume(s);
}

/** For the crew (applying, tailoring, notes): every version, labelled, and the rule to use exactly one. */
export function resumesForWriting(owner: string): string {
  const s = readResumes();
  const order = resumesInOrder(s);
  if (!order.length) return "";
  const links = `When a form asks for a profile or link (LinkedIn, X/Twitter, GitHub, portfolio, website…), use the one listed under Links; if it isn't listed, leave the field empty (or skip it when it's optional): never guess or make up a link or handle. Use the email and phone listed for contact fields.`;
  if (order.length === 1) return `${owner}'s resume and their answers for application forms (the only facts you may use about their work; never add to them). ${links}\n${versionText(order[0])}`;
  const jobs = readJobs()
    .filter((j) => j.resume && ["match", "interested", "saved", "applied", "interview"].includes(j.status))
    .slice(0, 40)
    .map((j) => `- ${j.title} at ${j.company} (${j.url}): “${resumeForJob(j, s)?.name}”${j.resumePicked ? `, ${owner}'s pick` : ", suggested"}`);
  return [
    `${owner} keeps ${order.length} versions of their resume, and some roles are left off some versions on purpose (some ran at the same time). ` +
      `For anything you write or fill in for one application (a tailored resume, a cover letter, form answers, a note to someone there), use exactly ONE version: ` +
      `the one ${owner} picked for that job, else the one suggested for it below, else the one whose roles fit the job best, else the default. ` +
      `Use only that version's facts: never mention a company, role, date or project that isn't in it, even if it's in another version or in their map, ` +
      `and never say there are other versions. Say in your report which version you used. These are the only facts you may use about their work; never add to them. ${links}`,
    ...order.map((r) => `<resume name="${r.name}"${r.id === s.defaultId ? " default" : ""}>\n${versionText(r)}\n</resume>`),
    ...(jobs.length ? [`Versions for jobs:\n${jobs.join("\n")}`] : []),
  ].join("\n\n");
}
