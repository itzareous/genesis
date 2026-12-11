// The career agent's files, all in data/career/ (on this Mac only, never in the repo):
//   profile.json      the owner's resume as structured facts, plus answers for application forms
//   preferences.json  what to look for, and how the agent works (schedule, digest, auto-submit)
//   jobs.json         every job worth keeping: matches, saved, skipped, applied… with its score and why
//   seen.json         jobs already looked at and passed over (so they aren't scored again)
//   state.json        the last run: when, what it found, what went wrong
//   resumes.json      the owner's resumes: each version's name and the facts read from it (resumes.ts)
//   resumes/<id>.<ext> each resume as it was uploaded
//   companies.json    companies the crew found (just funded, new in YC): how to apply, who to reach, notes (companies.ts)
//   about.json        the map of the owner: strengths, skills, how they work, stories; confirmed or suggested (about.ts)
// The Mac app reads these directly for the Career page and writes preferences.json; the engine writes the rest.
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA, TEST } from "../config.js";
import type { FoundJob } from "./sources.js";

export const CAREER = join(DATA, TEST ? "career.test" : "career");
mkdirSync(CAREER, { recursive: true });
const file = (name: string) => join(CAREER, name);

export function read<T>(name: string, fallback: T): T {
  try {
    return existsSync(file(name)) ? { ...fallback, ...JSON.parse(readFileSync(file(name), "utf8")) } : fallback;
  } catch {
    return fallback;
  }
}

/** Written whole, then moved into place: the app never reads half a file. */
export function write(name: string, value: unknown) {
  const tmp = file(`${name}.tmp`);
  writeFileSync(tmp, JSON.stringify(value, null, 2));
  renameSync(tmp, file(name));
}

// ---------- The profile ----------

export interface Experience {
  company: string;
  title: string;
  location?: string;
  start?: string; // as written on the resume ("Mar 2022")
  end?: string; // "Present" when current
  bullets: string[];
  /** In the merged profile: the resume versions this role is on (ids). */
  on?: string[];
}

export interface Link { label: string; url: string }

/** Details the owner typed on the Career page (Profile): they win over what the resumes say. */
export interface Contact { email?: string; phone?: string; location?: string }

export interface Profile {
  name: string;
  headline: string;
  email?: string;
  phone?: string;
  location?: string; // where they live
  links: Link[]; // as on the resumes
  summary: string;
  experience: Experience[];
  projects: { name: string; description: string; url?: string }[];
  skills: string[];
  education: { school: string; qualification: string; dates?: string }[];
  certifications: string[];
  languages: string[];
  /** Answers for the questions application forms ask (work authorisation, notice period…), filled in by the owner. */
  answers: Record<string, string>;
  /** The owner's own links (LinkedIn, X, GitHub, portfolio…), added on the Career page or by voice. One replaces the
   *  resume's link of the same kind; one with no url means "don't use the resume's". */
  myLinks?: Link[];
  contact?: Contact;
  /** The merged profile: the default resume's file, and every version in it (default first). */
  source?: string;
  resumes?: { id: string; name: string }[];
  updatedAt?: string;
}

/** What one resume says: the profile without the owner's answers. */
export type Facts = Omit<Profile, "answers" | "myLinks" | "contact" | "source" | "resumes" | "updatedAt">;

/** What the owner typed in themselves (kept when profile.json is rebuilt from the resumes). */
export type OwnerTyped = Pick<Profile, "answers" | "myLinks" | "contact">;
export const ownerTyped = (p = readProfile()): OwnerTyped => ({ answers: p.answers ?? {}, myLinks: p.myLinks ?? [], contact: p.contact ?? {} });

export const emptyProfile = (): Profile => ({
  name: "", headline: "", links: [], summary: "", experience: [], projects: [], skills: [], education: [], certifications: [], languages: [], answers: {},
});

export const readProfile = (): Profile => read("profile.json", emptyProfile());
export const hasProfile = () => existsSync(file("profile.json")) && readProfile().experience.length + readProfile().skills.length > 0;
export const writeProfile = (p: Profile) => write("profile.json", { ...p, updatedAt: new Date().toISOString() });

/** The questions forms usually ask; the owner answers them on the Career page (Profile). */
export const STANDARD_QUESTIONS: Record<string, string> = {
  workAuthorization: "Which countries are you authorised to work in?",
  sponsorship: "Will you need visa sponsorship for a job abroad?",
  relocation: "Are you open to relocating? Where?",
  noticePeriod: "How soon could you start (notice period)?",
  salary: "Salary expectation (full-time), with currency",
  rate: "Rate for contract or freelance work",
  timezone: "Your time zone and the hours you can overlap",
  pronouns: "Pronouns (optional)",
};

// ---------- Preferences ----------

export type WorkType = "remote" | "relocation" | "local" | "contract";

export interface Preferences {
  /** Looking at all: the daily run happens only when on. */
  enabled: boolean;
  /** Job titles to look for ("Product Designer", "Design Engineer"). */
  roles: string[];
  /** Skills and words that make a job relevant (from the resume, editable). */
  keywords: string[];
  /** Words that rule a job out ("unpaid", "senior director", "sales"). */
  avoid: string[];
  workTypes: WorkType[];
  /** Seniority they want, in their words ("mid to senior"). */
  seniority: string;
  /** The lowest pay worth showing, in their words ("$60k/year", "₦1.5m/month"); empty means any. */
  minPay: string;
  /** Anything else the agent should weigh ("startups over agencies", "no crypto"). */
  notes: string;
  /** Companies whose own boards are checked every run: "greenhouse:vercel", "ashby:linear", "lever:company". */
  companies: string[];
  /** The daily run, local time. */
  time: string;
  /** Matches at or above this score are shown and go in the digest. */
  matchScore: number;
  /** The daily Telegram digest. */
  digest: boolean;
  /** Most matches in one digest. */
  digestSize: number;
  autoSubmit: { enabled: boolean; minScore: number; perDay: number };
}

export const defaultPreferences = (): Preferences => ({
  enabled: true, roles: [], keywords: [], avoid: [], workTypes: ["remote", "relocation", "local", "contract"], seniority: "", minPay: "",
  notes: "", companies: [], time: "07:30", matchScore: 70, digest: true, digestSize: 6,
  autoSubmit: { enabled: true, minScore: 85, perDay: 3 },
});

export const readPreferences = (): Preferences => {
  const p = read("preferences.json", defaultPreferences());
  return { ...p, autoSubmit: { ...defaultPreferences().autoSubmit, ...(p.autoSubmit ?? {}) } };
};
export const writePreferences = (p: Preferences) => write("preferences.json", p);

// ---------- Jobs ----------

export type JobStatus =
  | "match" // scored at or above the bar: waiting for a look
  | "maybe" // scored below it, kept for the record
  | "interested" // the owner said yes (applying comes later)
  | "saved"
  | "skipped" // the owner said no
  | "applied"
  | "interview"
  | "offer"
  | "rejected";

export interface Job extends FoundJob {
  foundAt: string;
  status: JobStatus;
  score: number;
  /** Can they actually take it from where they are (location, visa, time zone)? */
  eligible: boolean;
  /** One line: why it's a fit. */
  pitch: string;
  reasons: string[];
  concerns: string[];
  /** The resume version to apply with (id): the scoring's suggestion, or the owner's pick (resumePicked). */
  resume?: string;
  resumePicked?: boolean;
  decidedAt?: string;
  /** Why they skipped it, if they said: the scoring learns from it. */
  feedback?: string;
  digested?: string; // when it went out in a digest
}

export const readJobs = (): Job[] => read<{ jobs: Job[] }>("jobs.json", { jobs: [] }).jobs;
export const writeJobs = (jobs: Job[]) => write("jobs.json", { jobs });

export function updateJob(id: string, change: Partial<Job>): Job | undefined {
  const jobs = readJobs();
  const job = jobs.find((j) => j.id === id);
  if (!job) return undefined;
  Object.assign(job, change);
  writeJobs(jobs);
  return job;
}

/** Ids already looked at and passed over, with when: kept 60 days so they aren't scored again. */
export function readSeen(): Record<string, string> {
  const seen = read<Record<string, string>>("seen.json", {});
  const cutoff = Date.now() - 60 * 86_400_000;
  for (const [id, at] of Object.entries(seen)) if (Date.parse(at) < cutoff) delete seen[id];
  return seen;
}
export const writeSeen = (seen: Record<string, string>) => write("seen.json", seen);

// ---------- The last run ----------

export interface CareerState {
  running?: boolean;
  /** What it's doing now ("Scoring 40 jobs…"), for the Career page. */
  step?: string;
  lastRun?: string;
  lastSummary?: string;
  lastErrors?: string[];
  lastCounts?: Record<string, number>;
  lastDigest?: string;
}

export const readState = (): CareerState => read("state.json", {});
export const writeState = (change: Partial<CareerState>) => write("state.json", { ...readState(), ...change });

