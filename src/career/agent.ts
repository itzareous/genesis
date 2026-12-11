// The career agent's daily run: find jobs, keep the ones worth the owner's time, and tell them.
//   1. fetch     every job board feed, the companies they follow, and a web search for what the feeds miss
//                (jobs where they live, roles abroad with visa sponsorship)
//   2. narrow    drop what's been seen, what's old, what they ruled out, and what doesn't mention their field
//   3. triage    Haiku reads titles and locations and keeps the plausible ones (cheap, many at a time)
//   4. score     Sonnet reads each one in full against their profile and earlier yes/no answers: 0-100, eligible?, why
//   5. tell      matches go on the Career page and the best in a Telegram digest
import { z } from "zod";
import { config } from "../config.js";
import { isLimited } from "../usage.js";
import { SCORING_MODEL, SORTING_MODEL, structured } from "./claude.js";
import { profileText } from "./profile.js";
import { aboutText } from "./about.js";
import { findResume, readResumes, versionsSummary } from "./resumes.js";
import { fetchAll, jobId, plain, type FoundJob } from "./sources.js";
import {
  hasProfile, readJobs, readPreferences, readProfile, readSeen, readState, writeJobs, writeSeen, writeState,
  type Job, type Preferences,
} from "./store.js";

const MAX_AGE_DAYS = 21;
const NARROW_MAX = 300; // most jobs triaged per run
const SCORE_MAX = 45; // most jobs scored per run
const TRIAGE_CHUNK = 75;
const SCORE_CHUNK = 6;
/** Below this a scored job isn't kept at all (it goes to seen). */
const KEEP_SCORE = 45;

type Log = (line: string) => void;

const words = (s: string) => s.toLowerCase().split(/[^a-z0-9+#.]+/).filter((w) => w.length > 1);
const STOP = new Set(["and", "the", "of", "for", "to", "in", "with", "senior", "junior", "lead", "staff", "principal", "mid", "level", "remote"]);

/** How much a job looks like their field, from words alone (before any model reads it). 0 = nothing in common. */
export function relevance(job: FoundJob, prefs: Preferences): number {
  const title = ` ${job.title.toLowerCase()} `;
  const text = `${title} ${job.tags.join(" ").toLowerCase()} ${job.description.slice(0, 2500).toLowerCase()}`;
  let score = 0;
  for (const role of prefs.roles) {
    const r = role.toLowerCase().trim();
    if (r && title.includes(r)) score += 10; // the title itself
    else {
      const parts = words(r).filter((w) => !STOP.has(w));
      const hits = parts.filter((w) => title.includes(w)).length;
      if (parts.length && hits === parts.length) score += 6;
      else if (hits) score += 2 * hits;
    }
  }
  for (const k of prefs.keywords) {
    const kw = k.toLowerCase().trim();
    if (!kw) continue;
    if (title.includes(kw)) score += 3;
    else if (text.includes(kw)) score += 1;
  }
  return score;
}

const ruledOut = (job: FoundJob, prefs: Preferences) =>
  prefs.avoid.some((w) => w.trim() && `${job.title} ${job.company}`.toLowerCase().includes(w.trim().toLowerCase()));

// ---------- Jobs the feeds don't carry ----------

const WebJobs = z.object({
  jobs: z.array(z.object({
    title: z.string(),
    company: z.string(),
    location: z.string(),
    remote: z.boolean(),
    type: z.string().describe("full-time, contract, freelance…"),
    url: z.string().describe("The page you opened that shows this opening"),
    posted: z.string().describe("ISO date if the page says, else empty"),
    description: z.string().describe("What the role is and asks for, from the page (a few paragraphs)"),
    visaSponsorship: z.boolean(),
  })),
});

/** A web search for openings where they live and abroad-with-sponsorship (the feeds are mostly remote). */
export async function webSearch(prefs: Preferences, where: string, log: Log): Promise<FoundJob[]> {
  const wants = [
    prefs.workTypes.includes("local") && where ? `in ${where} (on-site or hybrid): look on that country's main local job boards, LinkedIn job pages and companies' own careers pages` : "",
    prefs.workTypes.includes("relocation") ? "abroad, where the posting says it sponsors a visa or helps with relocation (UK, Europe, Canada, the Gulf, anywhere)" : "",
  ].filter(Boolean);
  if (!wants.length || !prefs.roles.length) return [];
  const prompt =
    `Find current job openings for this person. Roles: ${prefs.roles.join(", ")}. Level: ${prefs.seniority || "as their experience suggests"}.\n` +
    `Look for openings:\n${wants.map((w) => `- ${w}`).join("\n")}\n\n` +
    `How: search several ways (job boards, "careers" pages, "hiring" posts), then open each promising posting's own page and take the ` +
    `details from it. Never list an opening whose page you haven't opened, and never make up a URL.\n` +
    `Keep: openings posted in the last six weeks (or with no date shown) that the page doesn't say are closed or expired; many boards show ` +
    `no deadline, and that's fine. Leave out: expired or closed postings, recruiters' generic pages, listings with no real employer, and ` +
    `roles clearly below or far above their level.\n` +
    `Aim for 8-12 openings, the best fits first; return fewer only if that's all there is.\n\nWho they are:\n${profileText().slice(0, 3000)}`;
  try {
    const found = await structured(prompt, WebJobs, { model: SCORING_MODEL, tools: ["WebSearch", "WebFetch"], maxTurns: 40, minutes: 8 });
    return found.jobs.filter((j) => /^https?:\/\//.test(j.url)).map((j) => ({
      id: jobId(j.url, j.company, j.title), source: "web", sourceName: new URL(j.url).hostname.replace(/^www\./, ""),
      title: j.title, company: j.company, location: j.location, remote: j.remote, type: j.type || undefined, url: j.url,
      posted: j.posted && !Number.isNaN(Date.parse(j.posted)) ? new Date(j.posted).toISOString() : undefined,
      description: plain(j.description), tags: j.visaSponsorship ? ["visa sponsorship"] : [],
    }));
  } catch (err) {
    log(`career: web search failed: ${(err as Error).message}`);
    return [];
  }
}

// ---------- Reading them ----------

function situation(prefs: Preferences): string {
  const p = readProfile();
  const types: Record<string, string> = {
    remote: "remote roles they can do from where they live",
    relocation: "roles abroad that sponsor a visa or relocation",
    local: `on-site or hybrid roles near where they live`,
    contract: "contract and freelance work as well as full-time",
  };
  return [
    `They live in: ${p.contact?.location || p.location || config.location?.name || "(not given)"}.`,
    `They want: ${prefs.workTypes.map((t) => types[t]).join("; ")}.`,
    prefs.roles.length ? `Roles: ${prefs.roles.join(", ")}.` : "",
    prefs.seniority ? `Level: ${prefs.seniority}.` : "",
    prefs.minPay ? `Lowest pay worth it: ${prefs.minPay}.` : "",
    prefs.avoid.length ? `Not interested in: ${prefs.avoid.join(", ")}.` : "",
    prefs.notes ? `Also: ${prefs.notes}` : "",
    p.answers.workAuthorization ? `Authorised to work in: ${p.answers.workAuthorization}.` : "",
    p.answers.sponsorship ? `Visa sponsorship: ${p.answers.sponsorship}.` : "",
  ].filter(Boolean).join("\n");
}

/** What they said yes and no to before, so the scoring learns their taste. */
function taste(jobs: Job[]): string {
  const decided = jobs.filter((j) => j.decidedAt && ["interested", "saved", "applied", "interview", "offer", "skipped"].includes(j.status))
    .sort((a, b) => (b.decidedAt ?? "").localeCompare(a.decidedAt ?? "")).slice(0, 30);
  if (!decided.length) return "";
  const line = (j: Job) => `- ${j.title} at ${j.company} (${j.location})${j.feedback ? `: "${j.feedback}"` : ""}`;
  const liked = decided.filter((j) => j.status !== "skipped");
  const skipped = decided.filter((j) => j.status === "skipped");
  return `\n\nWhat they decided about earlier matches (weigh these; they show their taste better than the settings do):` +
    (liked.length ? `\nWanted:\n${liked.map(line).join("\n")}` : "") +
    (skipped.length ? `\nSkipped:\n${skipped.map(line).join("\n")}` : "");
}

const Triage = z.object({ keep: z.array(z.string()).describe("ids of the jobs worth reading in full") });

async function triage(jobs: FoundJob[], prefs: Preferences): Promise<FoundJob[]> {
  const kept = new Set<string>();
  for (let i = 0; i < jobs.length; i += TRIAGE_CHUNK) {
    const chunk = jobs.slice(i, i + TRIAGE_CHUNK);
    const listing = chunk.map((j) => `${j.id} | ${j.title} | ${j.company} | ${j.location}${j.type ? ` | ${j.type}` : ""}${j.tags.includes("visa sponsorship") ? " | visa sponsorship" : ""}`).join("\n");
    const r = await structured(
      `A job seeker's situation:\n${situation(prefs)}\n\nFrom these job listings (id | title | company | location | type), keep the ones worth reading in full: ` +
        `the role fits their field and level, and they could plausibly take it from where they are (a remote role limited to another country ` +
        `or time zone they can't work in is out; so is on-site work elsewhere with no sponsorship mentioned, unless relocation is something they want). ` +
        `When unsure, keep it.\n\n${listing}`,
      Triage, { model: SORTING_MODEL },
    );
    for (const id of r.keep) kept.add(id);
  }
  return jobs.filter((j) => kept.has(j.id));
}

const Scores = z.object({
  jobs: z.array(z.object({
    id: z.string(),
    score: z.number().describe("0-100: how good a fit and how likely they'd get it. 85+ excellent, 70-84 good, 50-69 possible, below 50 poor"),
    eligible: z.boolean().describe("They can take it from where they are (location, work authorisation, sponsorship, time zone)"),
    pitch: z.string().describe("One line on why it's a fit, naming the specific experience that matches"),
    reasons: z.array(z.string()).describe("2-4 specific reasons it fits"),
    concerns: z.array(z.string()).describe("Gaps, location or visa limits, red flags; empty if none"),
    resume: z.string().describe("If they keep several resume versions: the name of the one to apply with (its roles fit this job best). Empty if they have one"),
  })),
});

async function score(jobs: FoundJob[], prefs: Preferences, earlier: Job[], log: Log): Promise<Map<string, z.infer<typeof Scores>["jobs"][number]>> {
  const out = new Map<string, z.infer<typeof Scores>["jobs"][number]>();
  const who = [profileText(), versionsSummary(), aboutText()].filter(Boolean).join("\n\n");
  const system =
    `You score job openings for one person, honestly, the way a sharp recruiter who is on their side would. Judge the fit from their actual ` +
    `experience (not just keywords), whether their level matches, and whether they can really take the job from where they are. ` +
    `Be strict: most openings are not a fit. Name concrete evidence from their profile in the pitch and reasons. Never assume experience they don't have. ` +
    `They read your pitch, reasons and concerns themselves: write them to them, as "you" ("matches your payments dashboard work"), never "he", "she" or their name.\n\n` +
    `Their profile:\n${who}\n\nTheir situation:\n${situation(prefs)}${taste(earlier)}`;
  for (let i = 0; i < jobs.length; i += SCORE_CHUNK) {
    const chunk = jobs.slice(i, i + SCORE_CHUNK);
    const listing = chunk.map((j) =>
      `<job id="${j.id}">\n${j.title} at ${j.company}\nLocation: ${j.location}${j.type ? `\nType: ${j.type}` : ""}${j.salary ? `\nPay: ${j.salary}` : ""}` +
      `${j.tags.length ? `\nTags: ${j.tags.join(", ")}` : ""}\n\n${j.description.slice(0, 3000)}\n</job>`).join("\n\n");
    try {
      const r = await structured(`Score each of these openings for them.\n\n${listing}`, Scores, { model: SCORING_MODEL, system, minutes: 4 });
      for (const s of r.jobs) if (chunk.some((j) => j.id === s.id)) out.set(s.id, { ...s, score: Math.max(0, Math.min(100, Math.round(s.score))) });
    } catch (err) {
      log(`career: scoring ${chunk.length} jobs failed: ${(err as Error).message}`);
    }
  }
  return out;
}

// ---------- The run ----------

export interface RunResult {
  summary: string;
  matches: Job[];
}

let running: Promise<RunResult> | undefined;

/** Look for jobs now. One run at a time: a second call while one is going gets the same run. */
export function runCareer(log: Log, onChange: () => void = () => {}): Promise<RunResult> {
  running ??= look(log, onChange).finally(() => {
    running = undefined;
    writeState({ running: false, step: undefined });
    onChange();
  });
  return running;
}

export const careerRunning = () => Boolean(running);

async function look(log: Log, onChange: () => void): Promise<RunResult> {
  if (!hasProfile()) throw new Error("Add your resume on the Career page first: the search is built from it.");
  if (isLimited()) throw new Error("You're at your Claude usage limit; the job search will run once it resets.");
  const prefs = readPreferences();
  if (!prefs.roles.length && !prefs.keywords.length) throw new Error("Add the roles you want on the Career page first.");
  const step = (s: string) => {
    writeState({ running: true, step: s });
    onChange();
    log(`career: ${s}`);
  };

  step("Checking the job boards…");
  const p = readProfile();
  const where = p.contact?.location || p.location || config.location?.name || "";
  const [feeds, web] = await Promise.all([fetchAll(prefs.companies), webSearch(prefs, where, log)]);
  const all = [...feeds.jobs, ...web];
  const counts = { ...feeds.counts, web: web.length };

  const jobs = readJobs();
  const known = new Set(jobs.map((j) => j.id));
  const seen = readSeen();
  const now = new Date().toISOString();
  const cutoff = Date.now() - MAX_AGE_DAYS * 86_400_000;
  const fresh = all.filter((j) => !known.has(j.id) && !seen[j.id] && !(j.posted && Date.parse(j.posted) < cutoff));
  const narrowed = fresh
    .filter((j) => !ruledOut(j, prefs))
    .map((j) => ({ j, r: j.source === "web" || j.source.includes(":") ? 100 : relevance(j, prefs) })) // web finds and followed companies always get a look
    .filter((x) => x.r >= 4)
    .sort((a, b) => b.r - a.r)
    .slice(0, NARROW_MAX)
    .map((x) => x.j);
  for (const j of fresh) if (!narrowed.includes(j)) seen[j.id] = now; // not their field: never looked at again

  step(`Reading ${narrowed.length} possible jobs (of ${all.length} found)…`);
  const shortlist = narrowed.length ? (await triage(narrowed, prefs)).slice(0, SCORE_MAX) : [];
  for (const j of narrowed) if (!shortlist.includes(j)) seen[j.id] = now;

  step(`Scoring ${shortlist.length} jobs against your profile…`);
  const scores = shortlist.length ? await score(shortlist, prefs, jobs, log) : new Map();
  const added: Job[] = [];
  const shelf = readResumes();
  for (const j of shortlist) {
    const s = scores.get(j.id);
    if (!s) continue; // scoring failed for its batch: looked at again next run
    if (s.score < KEEP_SCORE) {
      seen[j.id] = now;
      continue;
    }
    const resume = shelf.resumes.length > 1 && s.resume ? findResume(s.resume.replace(/[“”"]/g, ""), shelf)?.id : undefined;
    added.push({ ...j, foundAt: now, status: s.eligible && s.score >= prefs.matchScore ? "match" : "maybe", score: s.score, eligible: s.eligible, pitch: s.pitch, reasons: s.reasons, concerns: s.concerns, resume });
  }
  writeJobs([...added, ...jobs]);
  writeSeen(seen);

  const matches = added.filter((j) => j.status === "match").sort((a, b) => b.score - a.score);
  const summary = matches.length
    ? `Found ${matches.length} new match${matches.length === 1 ? "" : "es"} (best: ${matches[0].title} at ${matches[0].company}, ${matches[0].score}).`
    : `No new matches today (${all.length} jobs checked, ${shortlist.length} read closely).`;
  writeState({ lastRun: now, lastSummary: summary, lastErrors: feeds.errors, lastCounts: counts });
  log(`career: ${summary}${feeds.errors.length ? ` Feeds down: ${feeds.errors.join("; ")}` : ""}`);
  return { summary, matches };
}

/** Whether the scheduled run is due: once a day at the set time (or later that day, if the Mac was asleep). */
export function careerDue(now = new Date()): boolean {
  const prefs = readPreferences();
  if (!prefs.enabled || !hasProfile() || running) return false;
  const [h, m] = prefs.time.split(":").map(Number);
  const slot = new Date(now);
  slot.setHours(h || 0, m || 0, 0, 0);
  if (now < slot) return false;
  const last = readState().lastRun;
  return !last || Date.parse(last) < slot.getTime();
}
