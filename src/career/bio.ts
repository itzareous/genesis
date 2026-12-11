// A Wikipedia-style profile of the owner (data/career/bio.json): Genesis reads their own links and searches the public
// web, then writes an encyclopedia-like article about their career with every fact cited. It's shown on the Career
// page (Profile). Anything written for an application uses it only once the owner has said it's right (approved), and
// never as job history the resume doesn't have. Public pages only: no sign-ins, no paid people-search sites, nothing
// private, and a page that won't let a reader in is noted, not worked around.
import { z } from "zod";
import { config } from "../config.js";
import { aboutText } from "./about.js";
import { READING_MODEL, structured } from "./claude.js";
import { linksFor, profileText, setMyLink } from "./profile.js";
import { hasProfile, read, readProfile, write, type Link } from "./store.js";

export interface Bio {
  status: "none" | "building" | "ready" | "failed";
  step?: string;
  error?: string;
  startedAt?: string;
  builtAt?: string;
  /** The owner said it's right: anything written for them may use it. Rebuilding asks again. */
  approved: boolean;
  /** What the owner said is wrong or should be left out; every rebuild follows it. */
  corrections: string;
  article?: Article;
  /** Pages it tried and couldn't read (a sign-in wall, gone), so the owner knows what's missing. */
  unread: { url: string; why: string }[];
}

const ArticleShape = z.object({
  title: z.string().describe("Their name, as they use it professionally"),
  shortDescription: z.string().describe("A Wikipedia-style short description, e.g. 'Nigerian product designer and founder'"),
  infobox: z.array(z.object({ label: z.string(), value: z.string() }))
    .describe("Like a Wikipedia infobox: Occupation, Known for, Based in, Years active, Organisations, Education, Website… Only what the sources show; nothing private"),
  lead: z.array(z.string()).describe("1-3 lead paragraphs, with citations like [1]"),
  sections: z.array(z.object({ heading: z.string(), paragraphs: z.array(z.string()) }))
    .describe("E.g. Career, Notable work, Ventures, Approach and expertise, Writing and talks, Recognition, Online presence. Only sections the sources support"),
  references: z.array(z.object({ n: z.number(), title: z.string(), url: z.string().describe("Empty for the resume or their own words") }))
    .describe("Numbered as cited"),
  unread: z.array(z.object({ url: z.string(), why: z.string() })).describe("Pages you couldn't read, and why (needs a sign-in, blocked, gone)"),
});
export type Article = Omit<z.infer<typeof ArticleShape>, "unread">;

const empty = (): Bio => ({ status: "none", approved: false, corrections: "", unread: [] });
export const readBio = (): Bio => ({ ...empty(), ...read<Bio>("bio.json", empty()) });
const writeBio = (b: Bio) => write("bio.json", b);
export const changeBio = (change: Partial<Bio>) => writeBio({ ...readBio(), ...change });

/** A run cut off (Genesis restarted mid-way) isn't still building. */
export function settleBio() {
  const b = readBio();
  if (b.status === "building") writeBio({ ...b, status: b.article ? "ready" : "failed", step: undefined, error: b.article ? undefined : "Genesis restarted before it finished. Try again." });
}

let running: Promise<string> | null = null;

/** Research the owner and write the article. Links given here are kept as theirs first. Takes a few minutes. */
export function buildBio(links: Link[] = [], onStep: () => void = () => {}): Promise<string> {
  if (running) return Promise.resolve("Already researching you: it takes a few minutes.");
  for (const l of links) if (l.url.trim()) setMyLink(l.label, l.url);
  running = research(onStep).finally(() => { running = null; });
  return running;
}

async function research(onStep: () => void): Promise<string> {
  const p = readProfile();
  const links = linksFor(p.links, p.myLinks);
  const name = p.name.trim() || config.owner;
  if (!links.length && !hasProfile()) throw new Error("Add a link or two (LinkedIn, X, GitHub, your site) or your resume first, so Genesis knows which person is you.");
  const before = readBio();
  writeBio({ ...before, status: "building", step: `Reading your links and searching for ${name}…`, error: undefined, startedAt: new Date().toISOString() });
  onStep();
  const prompt = [
    `Research this person on the public web and write a Wikipedia-style article about them and their career. It's for them: it becomes the profile their assistant uses to understand their work (and, once they've checked it, to tailor CVs and applications).`,
    `Who they are: ${name}.`,
    links.length ? `Their own links (start here; these are certainly them):\n${links.map((l) => `- ${l.label}: ${l.url}`).join("\n")}` : `They gave no links: find them from the resume below.`,
    hasProfile() ? `\n<their resume (given by them; cite it as "Resume, provided by ${name}")>\n${profileText().slice(0, 12_000)}\n</their resume>` : "",
    aboutText() ? `\n<in their own words (cite as "${name}, in their own words")>\n${aboutText().slice(0, 4000)}\n</in their own words>` : "",
    before.corrections.trim() ? `\n<what ${name} said was wrong last time, or to leave out: follow it>\n${before.corrections.trim()}\n</what ${name} said>` : "",
    ``,
    `How to research:`,
    `- Read their links first (WebFetch), then search (WebSearch) for their name with their companies, roles, projects and handles: articles, interviews, talks, podcasts, launches, open-source work, awards, company pages, press.`,
    `- Make sure every page is about THIS person: it's one of their links, it links to or from them, or it matches on more than the name (the same company, role, project or handle). Others with the same name are left out entirely. When unsure, leave it out.`,
    `- Public pages only. If a page needs a sign-in, blocks automated reading or is gone, note it in unread and move on: never try to get around it. No people-search, data-broker or paid lookup sites.`,
    `- Nothing private, even if you find it: no home address, phone number, birth date, family, health, religion, politics or money. Their career, work and public professional life only.`,
    ``,
    `How to write:`,
    `- Pronouns: ${readProfile().answers?.pronouns?.trim() ? `use ${readProfile().answers.pronouns.trim()}, as they said` : "use they/them (they haven't said which they use), or their name"}; never take pronouns from other people's articles.`,
    `- Neutral, encyclopedic, third person, past and present tense as Wikipedia does. Plain words; no praise or puffery ("visionary", "renowned"), no guesses, no filler. Short when the sources are few: a short true article beats a long padded one.`,
    `- Cite every fact with [n] matching a numbered reference (its page title and url; the resume and their own words have an empty url). Don't state anything no source supports.`,
    `- Where sources disagree (dates, titles), prefer their own pages and the resume, and don't invent a reconciliation.`,
  ].filter(Boolean).join("\n");
  try {
    const article = await structured(prompt, ArticleShape, { model: READING_MODEL, tools: ["WebSearch", "WebFetch"], maxTurns: 60, minutes: 15 });
    const { unread, ...rest } = article;
    writeBio({ ...readBio(), status: "ready", step: undefined, error: undefined, builtAt: new Date().toISOString(), approved: false, article: rest, unread });
    return `Your profile is ready, from ${rest.references.length} source${rest.references.length === 1 ? "" : "s"}. Read it on Career › Profile; once it's right, mark it so Genesis can use it for your CVs.`;
  } catch (err) {
    writeBio({ ...readBio(), status: before.article ? "ready" : "failed", step: undefined, error: (err as Error).message });
    throw err;
  }
}

/** The article as plain text (for the crew, and Copy). */
export function articleText(a: Article): string {
  return [
    `${a.title}: ${a.shortDescription}`,
    a.infobox.map((r) => `${r.label}: ${r.value}`).join("\n"),
    a.lead.join("\n\n"),
    ...a.sections.map((s) => `${s.heading}\n${s.paragraphs.join("\n\n")}`),
    `References\n${a.references.map((r) => `[${r.n}] ${r.title}${r.url ? ` ${r.url}` : ""}`).join("\n")}`,
  ].filter(Boolean).join("\n\n");
}

/** For anything written for the owner: only once they've said it's right. Empty otherwise. */
export function bioText(): string {
  const b = readBio();
  if (!b.approved || !b.article) return "";
  return `A profile of ${config.owner} written from public sources, checked by them. Use it for context, emphasis, recognition and public work worth mentioning; never to add a company, role, date or project that isn't in the resume version you're using:\n<profile>\n${articleText(b.article).slice(0, 10_000)}\n</profile>`;
}
