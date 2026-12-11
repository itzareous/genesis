// The Career page's Companies list and the map of the owner, by voice: what the crew found, a decision on a company,
// finding who to contact there (a crew run), and adding to the map ("I've picked up SwiftUI", "add that I'm good at…").
// Nothing here contacts anyone or leaves the Mac.
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";
import { ABOUT_KIND_IDS, ABOUT_KINDS, aboutText, addAbout, readAbout } from "../career/about.js";
import { COMPANY_STATUSES, companiesText, companyKey, markCompany, readCompanies, type CompanyStatus } from "../career/companies.js";
import { linksFor, setMyLink } from "../career/profile.js";
import { readProfile } from "../career/store.js";
import { enqueue, findEmployee, readEmployees, type Employee } from "../employees.js";

const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });

/** Listeners (core.ts) refresh the Career page. */
const listeners: (() => void)[] = [];
export const onCareerChange = (fn: () => void) => listeners.push(fn);
const changed = () => listeners.forEach((fn) => fn());

/** The member who researches companies: the scout by id, else any enabled member that can. */
function researcher(prefer: string): Employee | undefined {
  const e = findEmployee(prefer);
  if (e && e.enabled !== false && e.capabilities.includes("companies")) return e;
  return readEmployees().find((x) => x.enabled !== false && x.capabilities.includes("companies"));
}

/** Run the company scout now. */
export function runCompanyScout(): string {
  const e = researcher("company-scout");
  if (!e) return "No crew member researches companies yet: give one “Research companies” on the Crew page.";
  enqueue(e, "It's time for your scheduled run. Do your job as described in your instructions.", "dashboard");
  return `${e.name} is looking now.`;
}

/** Ask the crew to find who decides at a company, and their public emails. */
export function findPeople(site: string): string {
  const c = readCompanies().find((x) => x.id === companyKey(site));
  if (!c) return "That company isn't on the list any more.";
  const e = researcher("outreach-finder");
  if (!e) return "No crew member researches companies yet: give one “Research companies” on the Crew page.";
  const roles = c.apply.roles.map((r) => r.title).join(", ");
  enqueue(e,
    `Find who decides at ${c.name} (${c.website}; ${c.what}): the founders or CEO, and whoever leads the team ${config.owner} would join${roles ? ` (open roles: ${roles})` : ""}. ` +
      `For each, their title and an email published somewhere public, with where you found it; a pattern guess only if another real address at ${c.id} shows the pattern. ` +
      `Add them with company_people (website ${c.website}). Also check how to apply on their own site and update the company with company_save if you learn more.`,
    "dashboard");
  return `${e.name} is finding the people at ${c.name}.`;
}

/** The owner's call from the page or by voice; Interested also starts finding people if none have an email yet. */
export function decideCompany(site: string, status: CompanyStatus, feedback?: string): string {
  const said = markCompany(site, status, feedback);
  const c = readCompanies().find((x) => x.id === companyKey(site));
  const more = status === "interested" && c && !c.people.some((p) => p.email) ? ` ${findPeople(site)}` : "";
  changed();
  return said + more;
}

export const careerTools = [
  tool("career_companies",
    `The Companies list on the Career page: companies the crew found for ${config.owner} (just funded, new in YC), how to apply at each, and who to contact. Optionally one status.`,
    { status: z.enum(COMPANY_STATUSES as [CompanyStatus, ...CompanyStatus[]]).optional() },
    async ({ status }) => text(companiesText({ status, limit: 25 }))),
  tool("career_company",
    `Mark a company on the list (interested, reached out, replied, skipped, or new again), and/or have the crew find who decides there and their public emails. Interested also finds the people if none are listed yet.`,
    {
      company: z.string().min(2).describe("Its name or website"),
      status: z.enum(COMPANY_STATUSES as [CompanyStatus, ...CompanyStatus[]]).optional(),
      findPeople: z.boolean().optional(),
      why: z.string().optional().describe("Their reason, when they skip one"),
    },
    async ({ company, status, findPeople: find, why }) => {
      const q = company.trim().toLowerCase();
      const c = readCompanies().find((x) => x.id === companyKey(q)) ?? readCompanies().find((x) => x.name.toLowerCase() === q)
        ?? readCompanies().find((x) => x.name.toLowerCase().includes(q));
      if (!c) return text(`“${company}” isn't on the Companies list.`);
      const out: string[] = [];
      if (status) out.push(decideCompany(c.id, status, why));
      if (find && !(status === "interested" && out[0]?.includes("finding"))) out.push(findPeople(c.id));
      return text(out.join(" ") || "Nothing to do: give a status or ask to find people.");
    }),
  tool("about_me",
    `Add to ${config.owner}'s map on the Career page (used to tailor resumes, cover letters and notes): a strength, a skill (or one they're learning), how they work, personality, a value, a story worth telling (with the result), an interest, a goal. ` +
      `theySaidIt: true when ${config.owner} said it about themselves; false for something you noticed (it waits for them to keep it).`,
    {
      kind: z.enum(ABOUT_KIND_IDS), text: z.string().min(3).max(200),
      evidence: z.string().max(300).optional(), learned: z.string().optional().describe("For a new skill: YYYY-MM"),
      theySaidIt: z.boolean(),
    },
    async ({ theySaidIt, ...item }) => {
      const said = addAbout(item, theySaidIt ? "you" : config.name, theySaidIt);
      changed();
      return text(said);
    }),
  tool("about_me_list", `${config.owner}'s map (what they've kept), and how many suggestions are waiting on the Career page.`, {},
    async () => {
      const waiting = readAbout().items.filter((x) => !x.confirmed).length;
      return text(`${aboutText() || "The map is empty."}${waiting ? `\n\n${waiting} suggestions waiting under About you (${Object.values(ABOUT_KINDS).length} sections).` : ""}`);
    }),
  tool("my_links",
    `${config.owner}'s links on the Career page (LinkedIn, X, GitHub, portfolio, Dribbble…), used when the crew fills in job applications. ` +
      `With no label, lists them. With a label and url, adds or changes that one; with a label and an empty url, stops using it. Only links ${config.owner} gives you: never guess one.`,
    { label: z.string().max(40).optional().describe("LinkedIn, X, GitHub, Portfolio, Dribbble, Behance, or any name"), url: z.string().max(300).optional() },
    async ({ label, url }) => {
      if (!label?.trim()) {
        const p = readProfile();
        const links = linksFor(p.links, p.myLinks);
        return text(links.length ? links.map((l) => `${l.label}: ${l.url}`).join("\n") : "No links yet: add them on the Career page (Profile), or tell me.");
      }
      const said = setMyLink(label, url ?? "");
      changed();
      return text(said);
    }),
];
