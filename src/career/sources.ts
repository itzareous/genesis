// Where jobs come from: public job-board feeds, fetched once a day (their terms ask for no more than a few requests a
// day, a link back to the job on their site, and their name shown as the source; the Career page does both).
// Every feed is turned into the same Job shape; a feed that's down is skipped and noted, the rest carry on.
import { createHash } from "node:crypto";

export interface FoundJob {
  id: string;
  source: string; // "remotive", "greenhouse:vercel", "web"…
  sourceName: string; // shown as "via …"
  title: string;
  company: string;
  location: string;
  remote: boolean;
  type?: string; // full-time, contract, freelance…
  salary?: string;
  url: string; // the job on the board (linked back)
  applyUrl?: string;
  posted?: string; // ISO
  description: string; // plain text, trimmed
  tags: string[];
}

const UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) GenesisCareer/1.0 (personal job search)";
const DESCRIPTION_MAX = 6000;

export const jobId = (url: string, company = "", title = "") =>
  createHash("sha1").update(url ? url.toLowerCase().replace(/[?#].*$/, "") : `${company}|${title}`.toLowerCase()).digest("hex").slice(0, 12);

/** HTML to readable text (descriptions come as HTML). */
export function plain(html: string): string {
  return String(html ?? "")
    // Some feeds send their HTML escaped (&lt;p&gt;): unescape it first so the tags come out too.
    .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&amp;/g, "&")
    .replace(/<(br|\/p|\/li|\/h\d|\/div)[^>]*>/gi, "\n")
    .replace(/<li[^>]*>/gi, "• ")
    .replace(/<[^>]+>/g, " ")
    .replace(/&nbsp;/g, " ").replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&#39;|&#x27;|&rsquo;/g, "'")
    .replace(/&[a-z]+;/gi, " ")
    .replace(/[ \t]+/g, " ")
    .replace(/\n\s*\n+/g, "\n")
    .trim()
    .slice(0, DESCRIPTION_MAX);
}

async function getJson(url: string): Promise<any> {
  const res = await fetch(url, { headers: { "User-Agent": UA, Accept: "application/json" }, signal: AbortSignal.timeout(45_000) });
  if (!res.ok) throw new Error(`${res.status} from ${new URL(url).host}`);
  return res.json();
}

async function getText(url: string): Promise<string> {
  const res = await fetch(url, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(45_000) });
  if (!res.ok) throw new Error(`${res.status} from ${new URL(url).host}`);
  return res.text();
}

const iso = (v: unknown): string | undefined => {
  if (v === undefined || v === null || v === "") return undefined;
  const n = Number(v);
  const d = Number.isFinite(n) && String(v).length >= 9 ? new Date(n < 1e12 ? n * 1000 : n) : new Date(String(v));
  return Number.isNaN(d.getTime()) ? undefined : d.toISOString();
};

const list = (v: unknown): string[] => (Array.isArray(v) ? v.map(String).filter(Boolean) : v ? [String(v)] : []);

function make(j: Omit<FoundJob, "id" | "description" | "tags"> & { description?: string; tags?: unknown }): FoundJob {
  return {
    ...j,
    title: j.title.trim(),
    company: j.company.trim(),
    url: j.url.replace(/&amp;/g, "&"),
    applyUrl: j.applyUrl?.replace(/&amp;/g, "&"),
    location: (j.location || (j.remote ? "Remote" : "")).trim(),
    id: jobId(j.url, j.company, j.title),
    description: plain(j.description ?? ""),
    tags: list(j.tags).slice(0, 20),
  };
}

// ---------- The feeds ----------

async function remotive(): Promise<FoundJob[]> {
  const d = await getJson("https://remotive.com/api/remote-jobs");
  return (d.jobs ?? []).map((j: any) => make({
    source: "remotive", sourceName: "Remotive", title: j.title, company: j.company_name, location: j.candidate_required_location || "Remote",
    remote: true, type: j.job_type, salary: j.salary || undefined, url: j.url, posted: iso(j.publication_date), description: j.description, tags: j.tags,
  }));
}

async function remoteOk(): Promise<FoundJob[]> {
  const d = await getJson("https://remoteok.com/api");
  return (Array.isArray(d) ? d.slice(1) : []).filter((j: any) => j.position).map((j: any) => make({
    source: "remoteok", sourceName: "Remote OK", title: j.position, company: j.company, location: j.location || "Remote", remote: true,
    salary: Number(j.salary_min) > 0 ? `$${Math.round(j.salary_min / 1000)}k–$${Math.round(j.salary_max / 1000)}k` : undefined,
    url: j.url, applyUrl: j.apply_url, posted: iso(j.date), description: j.description, tags: j.tags,
  }));
}

async function himalayas(): Promise<FoundJob[]> {
  const out: FoundJob[] = [];
  let cursor = "";
  for (let page = 0; page < 4; page++) {
    const d = await getJson(`https://himalayas.app/jobs/api?limit=100${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`);
    for (const j of d.jobs ?? []) {
      const where = list(j.locationRestrictions);
      out.push(make({
        source: "himalayas", sourceName: "Himalayas", title: j.title, company: j.companyName, location: where.length ? where.join(", ") : "Remote, worldwide",
        remote: true, type: j.employmentType,
        salary: j.minSalary ? `${j.currency ?? ""} ${j.minSalary}${j.maxSalary ? `–${j.maxSalary}` : ""} ${j.salaryPeriod ?? ""}`.trim() : undefined,
        url: j.applicationLink || j.guid, posted: iso(j.pubDate), description: j.description || j.excerpt, tags: [...list(j.categories), ...list(j.seniority)],
      }));
    }
    cursor = d.nextCursor ?? "";
    if (!cursor) break;
  }
  return out;
}

async function jobicy(): Promise<FoundJob[]> {
  const d = await getJson("https://jobicy.com/api/v2/remote-jobs?count=100");
  return (d.jobs ?? []).map((j: any) => make({
    source: "jobicy", sourceName: "Jobicy", title: j.jobTitle, company: j.companyName, location: j.jobGeo || "Remote", remote: true,
    type: list(j.jobType).join(", "), salary: j.annualSalaryMin ? `${j.salaryCurrency ?? ""} ${j.annualSalaryMin}–${j.annualSalaryMax ?? ""}`.trim() : undefined,
    url: j.url, posted: iso(j.pubDate), description: j.jobDescription || j.jobExcerpt, tags: [...list(j.jobIndustry), j.jobLevel].filter(Boolean),
  }));
}

async function arbeitnow(): Promise<FoundJob[]> {
  const out: FoundJob[] = [];
  for (let page = 1; page <= 3; page++) {
    const d = await getJson(`https://www.arbeitnow.com/api/job-board-api?page=${page}`);
    for (const j of d.data ?? []) {
      out.push(make({
        source: "arbeitnow", sourceName: "Arbeitnow", title: j.title, company: j.company_name,
        location: `${j.location ?? ""}${j.remote ? " (remote)" : ""}`.trim(), remote: Boolean(j.remote), type: list(j.job_types).join(", "),
        url: j.url, posted: iso(j.created_at), description: j.description,
        tags: [...list(j.tags), ...(j.visa_sponsorship ? ["visa sponsorship"] : [])],
      }));
    }
    if (!d.links?.next) break;
  }
  return out;
}

async function weWorkRemotely(): Promise<FoundJob[]> {
  const xml = await getText("https://weworkremotely.com/remote-jobs.rss");
  const tag = (item: string, name: string) => {
    const m = item.match(new RegExp(`<${name}>(?:<!\\[CDATA\\[)?([\\s\\S]*?)(?:\\]\\]>)?</${name}>`));
    return m ? m[1].trim() : "";
  };
  return [...xml.matchAll(/<item>([\s\S]*?)<\/item>/g)].map(([, item]) => {
    const full = plain(tag(item, "title"));
    const [company, ...rest] = full.split(": ");
    return make({
      source: "weworkremotely", sourceName: "We Work Remotely", title: rest.join(": ") || full, company: rest.length ? company : "",
      location: plain(tag(item, "region")) || "Remote", remote: true, type: plain(tag(item, "type")) || undefined,
      url: tag(item, "link") || tag(item, "guid"), posted: iso(tag(item, "pubDate")), description: tag(item, "description"), tags: [plain(tag(item, "category"))],
    });
  });
}

// ---------- Companies the owner follows (their own job boards) ----------

/** "greenhouse:vercel", "ashby:linear", "lever:plaid": a company's own board, checked every run. */
export async function companyBoard(board: string): Promise<FoundJob[]> {
  const [kind, slug] = board.split(":").map((s) => s.trim());
  if (!slug) throw new Error(`"${board}" isn't kind:company`);
  if (kind === "greenhouse") {
    const d = await getJson(`https://boards-api.greenhouse.io/v1/boards/${encodeURIComponent(slug)}/jobs?content=true`);
    return (d.jobs ?? []).map((j: any) => make({
      source: board, sourceName: `${slug} (Greenhouse)`, title: j.title, company: j.company_name ?? slug, location: j.location?.name ?? "",
      remote: /remote/i.test(j.location?.name ?? ""), url: j.absolute_url, applyUrl: j.absolute_url, posted: iso(j.updated_at ?? j.first_published),
      description: plain(String(j.content ?? "").replace(/&lt;/g, "<").replace(/&gt;/g, ">")), tags: (j.departments ?? []).map((x: any) => x.name),
    }));
  }
  if (kind === "ashby") {
    const d = await getJson(`https://api.ashbyhq.com/posting-api/job-board/${encodeURIComponent(slug)}`);
    return (d.jobs ?? []).filter((j: any) => j.isListed !== false).map((j: any) => make({
      source: board, sourceName: `${slug} (Ashby)`, title: j.title, company: slug, location: j.location ?? "", remote: Boolean(j.isRemote),
      type: j.employmentType, url: j.jobUrl, applyUrl: j.applyUrl ?? j.jobUrl, posted: iso(j.publishedAt), description: j.descriptionPlain ?? j.descriptionHtml,
      tags: [j.department, j.team].filter(Boolean),
    }));
  }
  if (kind === "lever") {
    const d = await getJson(`https://api.lever.co/v0/postings/${encodeURIComponent(slug)}?mode=json`);
    return (Array.isArray(d) ? d : []).map((j: any) => make({
      source: board, sourceName: `${slug} (Lever)`, title: j.text, company: slug, location: j.categories?.location ?? "",
      remote: /remote/i.test(`${j.categories?.location ?? ""} ${j.workplaceType ?? ""}`), type: j.categories?.commitment,
      url: j.hostedUrl, applyUrl: j.applyUrl ?? j.hostedUrl, posted: iso(j.createdAt), description: j.descriptionPlain ?? j.description,
      tags: [j.categories?.team, j.categories?.department].filter(Boolean),
    }));
  }
  throw new Error(`unknown board kind "${kind}" (greenhouse, ashby or lever)`);
}

export const FEEDS: Record<string, { name: string; fetch: () => Promise<FoundJob[]> }> = {
  remotive: { name: "Remotive", fetch: remotive },
  remoteok: { name: "Remote OK", fetch: remoteOk },
  himalayas: { name: "Himalayas", fetch: himalayas },
  jobicy: { name: "Jobicy", fetch: jobicy },
  weworkremotely: { name: "We Work Remotely", fetch: weWorkRemotely },
  arbeitnow: { name: "Arbeitnow (Europe, visa sponsorship)", fetch: arbeitnow },
};

/** Every feed and followed company, at once. A feed that fails is reported in `errors`; the others still count. */
export async function fetchAll(companies: string[] = []): Promise<{ jobs: FoundJob[]; errors: string[]; counts: Record<string, number> }> {
  const tasks: [string, () => Promise<FoundJob[]>][] = [
    ...Object.entries(FEEDS).map(([k, f]) => [k, f.fetch] as [string, () => Promise<FoundJob[]>]),
    ...companies.map((c) => [c, () => companyBoard(c)] as [string, () => Promise<FoundJob[]>]),
  ];
  const results = await Promise.allSettled(tasks.map(([, f]) => f()));
  const jobs: FoundJob[] = [];
  const errors: string[] = [];
  const counts: Record<string, number> = {};
  const seen = new Set<string>();
  results.forEach((r, i) => {
    const name = tasks[i][0];
    if (r.status === "rejected") return void errors.push(`${name}: ${(r.reason as Error).message}`);
    counts[name] = r.value.length;
    for (const j of r.value) {
      // The same job on two boards: keep the first (company + title, case and punctuation aside).
      const key = `${j.company}|${j.title}`.toLowerCase().replace(/[^a-z0-9|]+/g, "");
      if (!j.url || !j.title || seen.has(j.id) || seen.has(key)) continue;
      seen.add(j.id);
      seen.add(key);
      jobs.push(j);
    }
  });
  return { jobs, errors, counts };
}
