// The daily Telegram digest: a line on how the search went, then one message per top match with buttons, so each can
// be answered on its own. Buttons carry "cj:<what>:<job id>" (telegram.ts hands them to careerDecision).
import type { Buttons } from "../telegram.js";
import { readJobs, readPreferences, updateJob, writeJobs, type Job, type JobStatus } from "./store.js";

export type Message = { text: string; buttons?: Buttons };

const escape = (s: string) => s.replace(/([_*`\[])/g, "\\$1"); // Telegram Markdown (legacy)

export function jobMessage(j: Job): Message {
  const lines = [
    `💼 *${escape(j.title)}* at ${escape(j.company)} — ${j.score}/100`,
    `📍 ${escape(j.location)}${j.type ? ` · ${escape(j.type)}` : ""}${j.salary ? ` · ${escape(j.salary)}` : ""}`,
    "",
    escape(j.pitch),
    ...(j.concerns.length ? ["", `⚠️ ${escape(j.concerns.join("; "))}`] : []),
    "",
    `[Open the job](${j.url}) (via ${escape(j.sourceName)})`,
  ];
  return {
    text: lines.join("\n"),
    buttons: [[
      { text: "👍 Interested", data: `cj:i:${j.id}` },
      { text: "💾 Save", data: `cj:s:${j.id}` },
      { text: "👎 Skip", data: `cj:x:${j.id}` },
    ]],
  };
}

/** The matches not yet sent, best first (at most digestSize), marked as sent. */
export function digest(summary: string): Message[] {
  const prefs = readPreferences();
  if (!prefs.digest) return [];
  const jobs = readJobs();
  const fresh = jobs.filter((j) => j.status === "match" && !j.digested).sort((a, b) => b.score - a.score).slice(0, prefs.digestSize);
  const waiting = jobs.filter((j) => j.status === "match").length;
  if (!fresh.length) return [];
  const now = new Date().toISOString();
  for (const j of fresh) j.digested = now;
  writeJobs(jobs);
  const more = waiting - fresh.length;
  return [
    { text: `🧭 *Job search*: ${escape(summary)}${more > 0 ? `\n${more} more waiting on the Career page.` : ""}` },
    ...fresh.map(jobMessage),
  ];
}

const DECISIONS: Record<string, { status: JobStatus; said: string }> = {
  i: { status: "interested", said: "Marked as interested" },
  s: { status: "saved", said: "Saved for later" },
  x: { status: "skipped", said: "Skipped; future matches will take that into account" },
};

/** A button on a digest message (or the Career page): what happened, in a few words. */
export function decide(id: string, what: string, feedback?: string): string {
  // The Career page moves a job along too (applied, interviewing…), by its status name.
  const STAGES: Record<string, string> = { interested: "Interested", saved: "Saved", applied: "Applied", interview: "Interviewing", offer: "Offer", rejected: "Didn't work out" };
  const d = DECISIONS[what] ?? (STAGES[what] ? { status: what as JobStatus, said: `Moved to ${STAGES[what]}` } : undefined);
  if (!d) return "That button isn't one Genesis knows.";
  const job = updateJob(id, { status: d.status, decidedAt: new Date().toISOString(), ...(feedback ? { feedback } : {}) });
  return job ? `${d.said}: ${job.title} at ${job.company}.` : "That job isn't on the list any more.";
}
