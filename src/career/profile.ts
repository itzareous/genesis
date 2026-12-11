// Reading a resume file into structured facts (resumes.ts keeps them, one set per version). Everything the agent writes
// later (tailored resumes, cover letters, form answers) is built only from these facts, so they have to be exactly what
// the resume says.
import { existsSync, readFileSync } from "node:fs";
import { execFile } from "node:child_process";
import { extname } from "node:path";
import { promisify } from "node:util";
import { z } from "zod";
import { READING_MODEL, structured } from "./claude.js";
import { readProfile, writeProfile, type Contact, type Facts, type Link } from "./store.js";

const run = promisify(execFile);

/** The resume's text: pdftotext or macOS's PDFKit for PDFs, macOS's textutil for Word, Pages exports, RTF and HTML; plain text as is. */
export async function resumeText(path: string): Promise<string> {
  const ext = extname(path).toLowerCase();
  if ([".txt", ".md", ".markdown"].includes(ext)) return readFileSync(path, "utf8");
  if (ext === ".pdf") {
    // pdftotext (Homebrew poppler) keeps columns best; a Mac without it reads the PDF with macOS's own PDFKit.
    const viaPoppler = await run("pdftotext", ["-layout", path, "-"], { timeout: 60_000, maxBuffer: 20_000_000 }).then((r) => r.stdout, () => null);
    if (viaPoppler !== null) return viaPoppler;
    const jxa = `ObjC.import("PDFKit"); function run(argv) { const d = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0])); return d.isNil() ? "" : ObjC.unwrap(d.string); }`;
    const { stdout } = await run("osascript", ["-l", "JavaScript", "-e", jxa, path], { timeout: 60_000, maxBuffer: 20_000_000 });
    if (!stdout.trim()) throw new Error("That PDF has no text in it (a scan?): export it as text, or use Word.");
    return stdout;
  }
  if ([".docx", ".doc", ".rtf", ".odt", ".html", ".htm", ".webarchive"].includes(ext)) {
    const { stdout } = await run("textutil", ["-convert", "txt", "-stdout", path], { timeout: 60_000, maxBuffer: 20_000_000 });
    return stdout;
  }
  throw new Error(`Genesis can't read ${ext || "that kind of"} files: use PDF, Word (.docx), RTF or text.`);
}

const ProfileShape = z.object({
  name: z.string(),
  headline: z.string().describe("Their professional headline, from the resume, or the most recent title"),
  email: z.string().describe("Empty if not on the resume"),
  phone: z.string().describe("Empty if not on the resume"),
  location: z.string().describe("Where they live, as written; empty if not on the resume"),
  links: z.array(z.object({ label: z.string(), url: z.string() })),
  summary: z.string().describe("Their summary or profile section, word for word; empty if there isn't one"),
  experience: z.array(z.object({
    company: z.string(),
    title: z.string(),
    location: z.string(),
    start: z.string().describe("As written, e.g. 'Mar 2022'"),
    end: z.string().describe("As written; 'Present' if current"),
    bullets: z.array(z.string()).describe("Each achievement or duty, word for word"),
  })).describe("Newest first"),
  projects: z.array(z.object({ name: z.string(), description: z.string(), url: z.string() })),
  skills: z.array(z.string()),
  education: z.array(z.object({ school: z.string(), qualification: z.string(), dates: z.string() })),
  certifications: z.array(z.string()),
  languages: z.array(z.string()),
  search: z.object({
    roles: z.array(z.string()).describe("4-8 job titles this person is a strong candidate for now, from their experience"),
    keywords: z.array(z.string()).describe("10-20 skills, tools and domains from the resume that make a job relevant"),
    seniority: z.string().describe("Their level, e.g. 'mid-level', 'senior', 'lead / founder'"),
  }),
});

const INSTRUCTIONS = `Read this resume into structured facts. Copy, don't write: every company, title, date, number, bullet and skill exactly as the resume has it (fix only obvious text-extraction breaks, like a word split across lines). Never add, improve, merge or guess anything; leave a field empty when the resume doesn't say. Then, separately, suggest what jobs to search for (search), from what the resume shows.`;

export interface ReadResume {
  facts: Facts;
  /** What the resume suggests searching for (seeds an empty search). */
  search: { roles: string[]; keywords: string[]; seniority: string };
}

/** Read a resume file into facts, word for word. */
export async function readResumeFile(path: string): Promise<ReadResume> {
  if (!existsSync(path)) throw new Error(`There's no file at ${path}.`);
  const text = (await resumeText(path)).trim();
  if (text.length < 200) throw new Error("That file has almost no text in it (a scanned image?). Export the resume as a text PDF or Word file.");
  const read = await structured(`${INSTRUCTIONS}\n\n<resume>\n${text.slice(0, 60_000)}\n</resume>`, ProfileShape, { model: READING_MODEL, minutes: 4 });
  const { search, ...facts } = read;
  return {
    search,
    facts: {
      ...facts,
      email: facts.email || undefined,
      phone: facts.phone || undefined,
      location: facts.location || undefined,
      projects: facts.projects.map((p) => ({ ...p, url: p.url || undefined })),
      experience: facts.experience.map((e) => ({ ...e, location: e.location || undefined, start: e.start || undefined, end: e.end || undefined })),
      education: facts.education.map((e) => ({ ...e, dates: e.dates || undefined })),
    },
  };
}

// ---------- Links and contact details ----------

const KINDS: [RegExp, string][] = [
  [/(^|\.)linkedin\.com$/, "LinkedIn"], [/(^|\.)(x|twitter)\.com$/, "X"], [/(^|\.)github\.com$/, "GitHub"],
  [/(^|\.)dribbble\.com$/, "Dribbble"], [/(^|\.)behance\.net$/, "Behance"], [/(^|\.)figma\.com$/, "Figma"],
];

const host = (url: string) => {
  try { return new URL(/^[a-z]+:\/\//i.test(url) ? url : `https://${url}`).hostname.toLowerCase().replace(/^www\./, ""); } catch { return ""; }
};

/** What kind of link it is: by its site (LinkedIn, X, GitHub…), else its label ("Website" and "Portfolio" are one kind). */
export function linkKind(l: Link): string {
  const h = host(l.url.trim());
  for (const [re, name] of KINDS) if (h && re.test(h)) return name;
  const label = l.label.trim();
  for (const [, name] of KINDS) if (label.toLowerCase() === name.toLowerCase() || (name === "X" && /^twitter/i.test(label))) return name;
  if (/portfolio|website|^site$|personal site/i.test(label)) return "Portfolio";
  return label || h;
}

const sameUrl = (a: string, b: string) => a.trim().toLowerCase().replace(/^https?:\/\/(www\.)?/, "").replace(/\/+$/, "") === b.trim().toLowerCase().replace(/^https?:\/\/(www\.)?/, "").replace(/\/+$/, "");

/** The links to use: the owner's own first, then the resume's (one of a kind the owner set, or blanked, is left out). */
export function linksFor(resume: Link[] = [], mine: Link[] = []): Link[] {
  const kinds = new Set(mine.map((l) => linkKind(l).toLowerCase()));
  const out = mine.filter((l) => l.url.trim()).map((l) => ({ label: l.label.trim() || linkKind(l), url: l.url.trim() }));
  for (const l of resume) {
    if (!l.url.trim() || kinds.has(linkKind(l).toLowerCase()) || out.some((x) => sameUrl(x.url, l.url))) continue;
    out.push(l);
  }
  return out;
}

/** Add, change or drop one of the owner's links (by voice). An empty url drops it, and stops a resume's link of that kind being used. */
export function setMyLink(label: string, url: string): string {
  const p = readProfile();
  const link = { label: label.trim(), url: url.trim() };
  const kind = linkKind(link).toLowerCase();
  const had = linksFor(p.links, p.myLinks).find((l) => linkKind(l).toLowerCase() === kind);
  const fromResume = p.links.some((l) => linkKind(l).toLowerCase() === kind);
  const mine = (p.myLinks ?? []).filter((l) => linkKind(l).toLowerCase() !== kind);
  const known = KINDS.some(([, n]) => n === linkKind(link));
  if (link.url) mine.push({ label: known ? linkKind(link) : link.label || linkKind(link), url: link.url });
  else if (fromResume) mine.push({ label: linkKind(link), url: "" });
  writeProfile({ ...p, myLinks: mine });
  if (link.url) return had ? `Changed your ${linkKind(link)} link to ${link.url}.` : `Added your ${linkKind(link)} link: ${link.url}.`;
  return had ? `Your ${had.label} link won't be used any more.` : `There was no ${label} link to drop.`;
}

/** The profile as the agent reads it: compact, every fact kept. */
export function profileText(p: Facts & { answers?: Record<string, string>; myLinks?: Link[]; contact?: Contact } = readProfile()): string {
  const c = p.contact ?? {};
  const email = c.email || p.email, phone = c.phone || p.phone, location = c.location || p.location;
  const links = linksFor(p.links, p.myLinks);
  const lines = [
    `${p.name}: ${p.headline}`,
    location ? `Lives in: ${location}` : "",
    email ? `Email: ${email}` : "",
    phone ? `Phone: ${phone}` : "",
    links.length ? `Links:\n${links.map((l) => `- ${l.label}: ${l.url}`).join("\n")}` : "",
    p.summary ? `Summary: ${p.summary}` : "",
    "Experience:",
    ...p.experience.map((e) => `- ${e.title}, ${e.company}${e.location ? ` (${e.location})` : ""}, ${e.start ?? "?"} – ${e.end ?? "?"}\n${e.bullets.map((b) => `    • ${b}`).join("\n")}`),
    p.projects.length ? `Projects:\n${p.projects.map((x) => `- ${x.name}: ${x.description}${x.url ? ` (${x.url})` : ""}`).join("\n")}` : "",
    p.skills.length ? `Skills: ${p.skills.join(", ")}` : "",
    p.education.length ? `Education: ${p.education.map((e) => `${e.qualification}, ${e.school}${e.dates ? ` (${e.dates})` : ""}`).join("; ")}` : "",
    p.certifications.length ? `Certifications: ${p.certifications.join("; ")}` : "",
    p.languages.length ? `Languages: ${p.languages.join(", ")}` : "",
    p.answers && Object.keys(p.answers).length ? `Their answers:\n${Object.entries(p.answers).filter(([, v]) => v).map(([k, v]) => `- ${k}: ${v}`).join("\n")}` : "",
  ];
  return lines.filter(Boolean).join("\n");
}
