// Companies worth approaching directly: just raised money, new in Y Combinator, or otherwise growing. The crew finds them
// (company_ tools, employees.ts), says how to apply on the company's own site, and finds who decides (founders, CEO,
// hiring leads) with a public email where there is one. The list grows run after run (companies.json, keyed by domain).
// Genesis never contacts anyone: it drafts a note, and the owner sends it themselves.
import { z } from "zod";
import { config } from "../config.js";
import { READING_MODEL, structured } from "./claude.js";
import { aboutText } from "./about.js";
import { defaultResume, versionText } from "./resumes.js";
import { read, readPreferences, write, writePreferences } from "./store.js";

export type CompanyStatus = "new" | "interested" | "reached out" | "replied" | "skipped";
export const COMPANY_STATUSES: CompanyStatus[] = ["new", "interested", "reached out", "replied", "skipped"];

export interface Person {
  name: string;
  title: string;
  email?: string;
  /** "public": published somewhere (where says it); "guess": the company's address pattern, not checked; "you": the owner added it. */
  emailSource?: "public" | "guess" | "you";
  /** Where the email (or the person) was found, a URL. */
  where?: string;
  linkedin?: string;
  /** A note the owner can send them, written by Genesis, never sent by it. */
  draft?: { subject: string; body: string; at: string };
}

export interface Company {
  id: string; // the domain: "acme.com"
  name: string;
  website: string;
  what: string; // one line: what they make
  location?: string;
  /** Why it's on the list: "funding", "yc", or "other". */
  found: "funding" | "yc" | "other";
  /** The news, in a line: "Raised $12M Series A led by Accel (2 Dec 2026)", "YC Fall 2026". */
  news: string;
  newsUrl?: string;
  newsDate?: string;
  /** 0-100: how good a place it would be for the owner to approach, and why. */
  fit: number;
  why: string;
  /** How to apply there: careers page, an ATS board, an email, or "no openings listed: write to the founders". */
  apply: { how: string; url?: string; board?: string; roles: { title: string; url?: string }[] };
  people: Person[];
  status: CompanyStatus;
  feedback?: string;
  foundBy?: string;
  foundAt: string;
  updatedAt: string;
}

export const readCompanies = (): Company[] => read<{ companies: Company[] }>("companies.json", { companies: [] }).companies;
export const writeCompanies = (companies: Company[]) => write("companies.json", { companies });

/** "https://www.Acme.com/careers" → "acme.com". */
export function companyKey(site: string): string {
  const s = site.trim().toLowerCase();
  try {
    return new URL(/^[a-z]+:\/\//.test(s) ? s : `https://${s}`).hostname.replace(/^www\./, "");
  } catch {
    return s.replace(/^www\./, "").replace(/\/.*$/, "");
  }
}

export const findCompany = (site: string) => readCompanies().find((c) => c.id === companyKey(site));

export type CompanyInput = Omit<Company, "id" | "people" | "status" | "foundAt" | "updatedAt" | "feedback">;

/** Add a company, or bring one up to date (its status, people and the owner's notes are kept). */
export function saveCompany(input: CompanyInput): { company: Company; added: boolean } {
  const list = readCompanies();
  const id = companyKey(input.website);
  const now = new Date().toISOString();
  const before = list.find((c) => c.id === id);
  if (before) {
    // A later look may know less (no board, no roles): keep what was found before.
    const keep = <T>(v: T | undefined, was: T | undefined) => (v === undefined || v === "" ? was : v);
    Object.assign(before, {
      ...Object.fromEntries(Object.entries(input).filter(([, v]) => v !== undefined && v !== "")),
      apply: {
        how: input.apply.how || before.apply.how,
        url: keep(input.apply.url, before.apply.url),
        board: keep(input.apply.board, before.apply.board),
        roles: input.apply.roles.length ? input.apply.roles : before.apply.roles,
      },
      foundBy: before.foundBy ?? input.foundBy,
      updatedAt: now,
    });
    writeCompanies(list);
    return { company: before, added: false };
  }
  const company: Company = { ...input, id, people: [], status: "new", foundAt: now, updatedAt: now };
  list.push(company);
  writeCompanies(list);
  return { company, added: true };
}

/** People at a company, merged by name: a public email beats a guess, and nothing found earlier is lost. */
export function savePeople(site: string, people: Person[]): Company | undefined {
  const list = readCompanies();
  const c = list.find((x) => x.id === companyKey(site));
  if (!c) return undefined;
  for (const p of people) {
    const had = c.people.find((x) => x.name.toLowerCase() === p.name.trim().toLowerCase());
    if (!had) {
      c.people.push({ ...p, name: p.name.trim() });
      continue;
    }
    const betterEmail = p.email && (!had.email || (had.emailSource === "guess" && p.emailSource === "public"));
    Object.assign(had, {
      title: p.title || had.title,
      linkedin: p.linkedin || had.linkedin,
      ...(betterEmail ? { email: p.email, emailSource: p.emailSource, where: p.where || had.where } : {}),
    });
  }
  c.updatedAt = new Date().toISOString();
  writeCompanies(list);
  return c;
}

/** The owner's call on a company. Interested also puts its job board (if it has one) on the daily search. */
export function markCompany(id: string, status: CompanyStatus, feedback?: string): string {
  const list = readCompanies();
  const c = list.find((x) => x.id === companyKey(id));
  if (!c) return "That company isn't on the list any more.";
  c.status = status;
  if (feedback) c.feedback = feedback;
  c.updatedAt = new Date().toISOString();
  writeCompanies(list);
  let extra = "";
  if (status === "interested" && c.apply.board && /^(greenhouse|ashby|lever):[\w.-]+$/.test(c.apply.board)) {
    const prefs = readPreferences();
    if (!prefs.companies.includes(c.apply.board)) {
      prefs.companies.push(c.apply.board);
      writePreferences(prefs);
      extra = " Its job board is on the daily search now.";
    }
  }
  const said: Record<CompanyStatus, string> = { new: "Back to new", interested: "Interested", "reached out": "Marked as reached out", replied: "Marked as replied", skipped: "Skipped" };
  return `${said[status]}: ${c.name}.${extra}`;
}

/** The owner adds a company by hand (Career page). */
export function addCompanyByHand(website: string, name: string, what = ""): string {
  const id = companyKey(website);
  if (!id.includes(".")) return "Give the company's website, e.g. acme.com.";
  if (readCompanies().some((c) => c.id === id)) return `${id} is already on the list.`;
  saveCompany({ name: name.trim() || id, website: website.trim(), what: what.trim() || "Added by you", found: "other", news: "Added by you",
    fit: 75, why: "You added it.", apply: { how: "Not checked yet: Find people also checks how to apply", roles: [] }, foundBy: "you" });
  return `Added ${name.trim() || id}.`;
}

/** The owner's edits to a company (Career page): only the fields given. Their notes go in feedback. */
export function editCompany(id: string, f: { name?: string; what?: string; location?: string; fit?: number; why?: string; applyHow?: string; applyUrl?: string; notes?: string }): string {
  const list = readCompanies();
  const c = list.find((x) => x.id === companyKey(id));
  if (!c) return "That company isn't on the list any more.";
  if (f.name?.trim()) c.name = f.name.trim();
  if (f.what !== undefined) c.what = f.what.trim();
  if (f.location !== undefined) c.location = f.location.trim() || undefined;
  if (f.fit !== undefined && Number.isFinite(f.fit)) c.fit = Math.max(0, Math.min(100, Math.round(f.fit)));
  if (f.why !== undefined) c.why = f.why.trim();
  if (f.applyHow !== undefined) c.apply.how = f.applyHow.trim();
  if (f.applyUrl !== undefined) c.apply.url = f.applyUrl.trim() || undefined;
  if (f.notes !== undefined) c.feedback = f.notes.trim() || undefined;
  c.updatedAt = new Date().toISOString();
  writeCompanies(list);
  return `Saved ${c.name}.`;
}

export function removeCompany(id: string): string {
  const list = readCompanies();
  const i = list.findIndex((x) => x.id === companyKey(id));
  if (i < 0) return "That company isn't on the list any more.";
  const [c] = list.splice(i, 1);
  writeCompanies(list);
  return `Removed ${c.name}.`;
}

/** The owner adds, changes or removes a person at a company (by the name it had). */
export function editPerson(id: string, op: "save" | "remove", was: string, p?: { name: string; title: string; email?: string; linkedin?: string }): string {
  const list = readCompanies();
  const c = list.find((x) => x.id === companyKey(id));
  if (!c) return "That company isn't on the list any more.";
  const key = (was || p?.name || "").trim().toLowerCase();
  const i = c.people.findIndex((x) => x.name.toLowerCase() === key);
  if (op === "remove") {
    if (i >= 0) c.people.splice(i, 1);
  } else {
    if (!p?.name.trim()) return "Give their name.";
    const before = i >= 0 ? c.people[i] : undefined;
    const email = p.email?.trim() || undefined;
    const person: Person = {
      ...(before ?? {}), name: p.name.trim(), title: p.title.trim(), linkedin: p.linkedin?.trim() || undefined, email,
      emailSource: !email ? undefined : email === before?.email ? before.emailSource : "you",
      where: email && email === before?.email ? before.where : undefined,
    };
    if (i >= 0) c.people[i] = person;
    else c.people.push(person);
  }
  c.updatedAt = new Date().toISOString();
  writeCompanies(list);
  return op === "remove" ? `Removed ${was}.` : `Saved ${p!.name.trim()}.`;
}

/** For the crew and Genesis: the list in short lines. */
export function companiesText(filter?: { status?: CompanyStatus; limit?: number }): string {
  const rows = readCompanies()
    .filter((c) => !filter?.status || c.status === filter.status)
    .sort((a, b) => b.updatedAt.localeCompare(a.updatedAt))
    .slice(0, filter?.limit ?? 60);
  if (!rows.length) return "No companies yet.";
  return rows.map((c) => {
    const people = c.people.length ? `; people: ${c.people.map((p) => `${p.name} (${p.title}${p.email ? `, ${p.email}${p.emailSource === "guess" ? " guessed" : ""}` : ""})`).join(", ")}` : "; no people yet";
    return `- ${c.name} (${c.id}) [${c.status}, fit ${c.fit}]: ${c.what}. ${c.news}. Apply: ${c.apply.how}${people}${c.feedback ? `; ${config.owner}'s notes: ${c.feedback}` : ""}`;
  }).join("\n");
}

const Note = z.object({
  subject: z.string().describe("Short, specific, no clickbait"),
  body: z.string().describe("The email, ready to send: 90-160 words, plain text, signed with their first name"),
});

/** A short note the owner could send to someone at a company, from their profile only. Saved on the person. */
export async function draftNote(companyId: string, personName: string): Promise<Person> {
  const c = readCompanies().find((x) => x.id === companyKey(companyId));
  if (!c) throw new Error("That company isn't on the list any more.");
  const p = c.people.find((x) => x.name === personName);
  if (!p) throw new Error(`${personName} isn't listed at ${c.name}.`);
  const resume = defaultResume();
  const prompt = [
    `Write a short cold email from the person below to ${p.name} (${p.title}) at ${c.name}, asking about working with them.`,
    `Lead with something specific about ${c.name} (${c.what}; ${c.news}), then what they'd bring, tied to what ${c.name} needs now, with one concrete result from their work. End with one easy ask (a short call, or where to send work). No flattery, no "I hope this finds you well", no buzzwords.`,
    `Use only facts from their profile below: never invent experience, numbers, titles or skills.`,
    c.apply.roles.length ? `Open roles there: ${c.apply.roles.map((r) => r.title).join(", ")}.` : `They list no openings that fit; say what they'd do instead.`,
    `Their map below may mention work that isn't in this resume: leave that out.`,
    `\n<profile>\n${resume ? versionText(resume) : ""}\n${aboutText()}\n</profile>`,
  ].join("\n");
  const note = await structured(prompt, Note, { model: READING_MODEL, minutes: 3 });
  const list = readCompanies();
  const person = list.find((x) => x.id === c.id)?.people.find((x) => x.name === personName);
  if (!person) throw new Error(`${personName} isn't listed at ${c.name} any more.`);
  person.draft = { ...note, at: new Date().toISOString() };
  writeCompanies(list);
  return person;
}
