import { execFile } from "node:child_process";
import { existsSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { promisify } from "node:util";
import { config, paths, HOME } from "./config.js";

/**
 * Genesis keeping an eye on the owner's systems, as set in Settings → Systems to watch: servers (over SSH),
 * websites and GitHub, plus any local add-ons in local/watchers/ (a file per system, see WatchAddon).
 * Every check is read-only. `watchOnce` compares with the last run and reports only what changed.
 */

const run = promisify(execFile);

export interface Check {
  id: string; // stable, for spotting changes
  area: string; // "server", "site", "github", or an add-on's own area
  name: string;
  ok: boolean;
  detail: string;
  /** What Genesis can do about it, if anything (offered to the owner; done only after a yes). */
  fix?: string;
}

interface WatchConfig {
  everyMinutes?: number;
  servers?: string[];
  sites?: string[];
  github?: boolean;
}

const cfg = (): WatchConfig => (config as unknown as { watch?: WatchConfig }).watch ?? {};

// ---------- Local add-ons (local/watchers/*.ts) ----------

/**
 * A system only one person has (a home server, a backup drive, a bot they run…): a file in local/watchers/ whose default export is
 * this. Its first line is a comment naming it for people ("// Genesis watcher: the backup drive"), so the app can list
 * it without running it. Its check ids start with its id; its fix (if any) runs only after the owner's yes.
 */
export interface WatchAddon {
  id: string;
  name: string; // how Genesis says it: "the backup drive"
  fixes?: string; // the fix it offers, in words: "remount the backup drive"
  check(): Promise<Check[]>;
  fix?(id: string, dryRun: boolean): Promise<string | null>;
}

const ADDONS_DIR = join(HOME, "local", "watchers");
const addonFiles = () => (existsSync(ADDONS_DIR) ? readdirSync(ADDONS_DIR).filter((f) => /\.(ts|js)$/.test(f)).sort() : []);

/** The add-ons' names, from each file's first line (no code run): for descriptions and the app. */
export function addonNames(): string[] {
  return addonFiles().map((f) => {
    const first = readFileSync(join(ADDONS_DIR, f), "utf8").split("\n", 1)[0];
    return first.match(/^\/\/\s*Genesis watcher:\s*(.+)$/)?.[1]?.trim() ?? f.replace(/\.(ts|js)$/, "");
  });
}

let loaded: Promise<WatchAddon[]> | undefined;
function addons(): Promise<WatchAddon[]> {
  loaded ??= Promise.all(
    addonFiles().map((f) =>
      import(pathToFileURL(join(ADDONS_DIR, f)).href).then(
        (m) => m.default as WatchAddon,
        (err) => {
          process.stderr.write(`watch: couldn't load add-on ${f}: ${(err as Error).message}\n`);
          return undefined;
        },
      ),
    ),
  ).then((list) => list.filter((a): a is WatchAddon => Boolean(a?.id && a.check)));
  return loaded;
}

/** What's being watched, in words: "the backup drive, the server web-1, 7 websites and GitHub" (or "" if nothing). */
export function describeWatched(): string {
  const c = cfg();
  const parts = [
    ...addonNames(),
    ...(c.servers?.length ? [c.servers.length === 1 ? `the server ${c.servers[0]}` : `${c.servers.length} servers (${c.servers.join(", ")})`] : []),
    ...(c.sites?.length ? [c.sites.length === 1 ? `the website ${c.sites[0]}` : `${c.sites.length} websites`] : []),
    ...(c.github ? ["GitHub"] : []),
  ];
  return parts.length > 1 ? `${parts.slice(0, -1).join(", ")} and ${parts.at(-1)}` : parts[0] ?? "";
}

/** The fixes on offer, in words, for prompts. */
export function describeFixes(): string {
  const c = cfg();
  return [
    ...(c.servers?.length ? ["restart unhealthy containers on a server"] : []),
    ...(c.github ? ["re-run failed CI"] : []),
  ].join(", ");
}

// ---------- Servers ----------

async function server(host: string): Promise<Check[]> {
  const script =
    "uptime; df -P / | tail -1; free -m | sed -n 2p; echo '--'; docker ps --format '{{.Names}}|{{.Status}}' 2>/dev/null";
  let stdout: string;
  try {
    ({ stdout } = await run("ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, script], { timeout: 30_000 }));
  } catch (err) {
    return [{ id: `server.${host}`, area: "server", name: host, ok: false, detail: `can't reach it over SSH (${(err as Error).message.split("\n")[0].slice(0, 120)})` }];
  }
  const [head, containers = ""] = stdout.split("\n--\n");
  const lines = head.trim().split("\n");
  const load = Number(lines[0].match(/load averages?: ([\d.]+)/)?.[1] ?? 0);
  const diskPct = Number(lines[1]?.split(/\s+/)[4]?.replace("%", "") ?? 0);
  const mem = lines[2]?.split(/\s+/) ?? [];
  const availMb = Number(mem[6] ?? mem[3] ?? 0);
  const out: Check[] = [
    { id: `server.${host}`, area: "server", name: host, ok: true, detail: `up, load ${load}` },
    { id: `server.${host}.disk`, area: "server", name: `${host} disk`, ok: diskPct < 85, detail: `${diskPct}% used` },
    { id: `server.${host}.memory`, area: "server", name: `${host} memory`, ok: availMb > 300, detail: `${availMb} MB available` },
  ];
  // Coolify names containers <app>-<deploy timestamp>; the app part is what stays stable across deploys.
  const bad = containers
    .trim()
    .split("\n")
    .filter(Boolean)
    .map((l) => l.split("|"))
    .filter(([, status]) => /unhealthy|restarting/i.test(status ?? ""));
  out.push({
    id: `server.${host}.containers`,
    area: "server",
    name: `${host} containers`,
    ok: bad.length === 0,
    detail: bad.length ? bad.map(([name, status]) => `${name.replace(/-\d{8}T\d{6}$/, "")}: ${status}`).join("; ") : "all healthy",
    fix: "restart the unhealthy containers",
  });
  return out;
}

// ---------- Websites ----------

async function site(host: string): Promise<Check> {
  const url = host.startsWith("http") ? host : `https://${host}`;
  const name = url.replace(/^https?:\/\//, "").replace(/\/$/, "");
  try {
    const res = await fetch(url, { method: "GET", redirect: "follow", signal: AbortSignal.timeout(12_000) });
    // An API answering 404 at its root is up; only server errors count as down.
    return { id: `site.${name}`, area: "site", name, ok: res.status < 500, detail: `HTTP ${res.status}` };
  } catch (err) {
    const cause = (err as { cause?: { code?: string } }).cause?.code;
    const why = cause === "ENOTFOUND" ? "its DNS name doesn't resolve" : cause === "ECONNREFUSED" ? "connection refused" : (err as Error).name === "TimeoutError" ? "timed out" : cause ?? (err as Error).message;
    return { id: `site.${name}`, area: "site", name, ok: false, detail: why };
  }
}

// ---------- GitHub ----------

async function github(): Promise<Check[]> {
  if (!cfg().github) return [];
  const gh = (args: string[]) => run("gh", args, { timeout: 30_000 }).then((r) => JSON.parse(r.stdout || "[]"));
  try {
    const mine: any[] = await gh(["search", "prs", "--author=@me", "--state=open", "--json", "repository,number,title", "--limit", "20"]);
    const reviews: any[] = await gh(["search", "prs", "--review-requested=@me", "--state=open", "--json", "repository,number,title", "--limit", "20"]);
    const out: Check[] = [];
    for (const pr of mine) {
      const repo = pr.repository.nameWithOwner;
      const view = await gh(["pr", "view", String(pr.number), "-R", repo, "--json", "statusCheckRollup"]).catch(() => ({}));
      const failing = (view.statusCheckRollup ?? []).filter((c: any) => /FAILURE|ERROR|TIMED_OUT/.test(c.conclusion ?? c.state ?? ""));
      out.push({
        id: `github.${repo}#${pr.number}`,
        area: "github",
        name: `${repo}#${pr.number}`,
        ok: failing.length === 0,
        detail: `${pr.title}${failing.length ? ` (failing: ${failing.map((c: any) => c.name ?? c.context).join(", ")})` : ""}`,
        fix: "re-run the failed CI jobs",
      });
    }
    out.push({
      id: "github.reviews",
      area: "github",
      name: "Reviews waiting for you",
      ok: reviews.length === 0,
      detail: reviews.length ? reviews.map((r) => `${r.repository.nameWithOwner}#${r.number} ${r.title}`).join("; ") : "none",
    });
    return out;
  } catch (err) {
    const missing = (err as NodeJS.ErrnoException).code === "ENOENT";
    return [{ id: "github", area: "github", name: "GitHub", ok: false,
      detail: missing ? "watching GitHub needs GitHub's command-line tool (gh) installed and signed in" : `couldn't ask GitHub (${(err as Error).message.slice(0, 100)})` }];
  }
}

// ---------- Running the checks ----------

export async function checkAll(): Promise<Check[]> {
  const c = cfg();
  const groups = await Promise.all([
    ...(await addons()).map((a) => a.check().catch((err) => [{ id: a.id, area: a.id, name: a.name, ok: false, detail: `the check failed: ${(err as Error).message.slice(0, 100)}` }])),
    ...(c.servers ?? []).map(server),
    Promise.all((c.sites ?? []).map(site)),
    github(),
  ]);
  return groups.flat();
}

export function report(checks: Check[]): string {
  const problems = checks.filter((c) => !c.ok);
  const lines = checks.map((c) => `${c.ok ? "OK " : "!! "} [${c.area}] ${c.name}: ${c.detail}${!c.ok && c.fix ? ` (fix available: ${c.fix}; id ${c.id})` : ""}`);
  return `${problems.length ? `${problems.length} problem(s).` : "Everything is fine."}\n${lines.join("\n")}`;
}

interface Saved {
  at: string;
  status: Record<string, boolean>;
}

/** Run the checks and say what changed since last time: newly broken, and back to normal. */
export async function watchOnce(): Promise<{ broke: Check[]; fixed: Check[]; checks: Check[] }> {
  const checks = await checkAll();
  const before: Saved = existsSync(paths.watch) ? JSON.parse(readFileSync(paths.watch, "utf8")) : { at: "", status: {} };
  const broke = checks.filter((c) => !c.ok && before.status[c.id] !== false);
  const fixed = checks.filter((c) => c.ok && before.status[c.id] === false);
  writeFileSync(paths.watch, JSON.stringify({ at: new Date().toISOString(), status: Object.fromEntries(checks.map((c) => [c.id, c.ok])) }, null, 2));
  return { broke, fixed, checks };
}

export const watchEveryMinutes = () => cfg().everyMinutes ?? 10;

// ---------- Fixing what's found (only ever run after the owner says yes) ----------

/** Carry out the known fix for a failing check, then look again. `dryRun` says what it would do. */
export async function fix(id: string, { dryRun = process.env.GENESIS_FIX_DRY_RUN === "1" } = {}): Promise<string> {
  // An add-on's own check: its own fix, if it has one.
  for (const a of await addons()) {
    if (id === a.id || id.startsWith(`${a.id}.`)) {
      return (await a.fix?.(id, dryRun)) ?? "There's no automatic fix for that one; it needs you (or a person) to look at it.";
    }
  }

  const container = id.match(/^server\.(.+)\.containers$/);
  if (container) {
    const host = container[1];
    const list = "docker ps --filter health=unhealthy --format '{{.Names}}'; docker ps --format '{{.Names}}|{{.Status}}' | grep -i restarting | cut -d'|' -f1";
    const { stdout } = await run("ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, list], { timeout: 30_000 });
    const names = [...new Set(stdout.split("\n").map((n) => n.trim()).filter(Boolean))];
    if (!names.length) return `Nothing on ${host} is unhealthy any more.`;
    if (dryRun) return `Would restart on ${host}: ${names.join(", ")}`;
    await run("ssh", ["-o", "BatchMode=yes", host, `docker restart ${names.map((n) => `'${n}'`).join(" ")}`], { timeout: 120_000 });
    await new Promise((r) => setTimeout(r, 20_000));
    const after = (await server(host)).find((x) => x.id === id);
    return `Restarted ${names.join(", ")} on ${host}. Now: ${after?.detail ?? "unknown"}.`;
  }

  const pr = id.match(/^github\.(.+)#(\d+)$/);
  if (pr) {
    const [, repo, number] = pr;
    const view = JSON.parse((await run("gh", ["pr", "view", number, "-R", repo, "--json", "headRefName"])).stdout);
    const runs = JSON.parse((await run("gh", ["run", "list", "-R", repo, "--branch", view.headRefName, "--status", "failure", "--limit", "1", "--json", "databaseId,name"])).stdout);
    if (!runs.length) return `No failed CI run found for ${repo}#${number}.`;
    if (dryRun) return `Would re-run the failed jobs of "${runs[0].name}" (${runs[0].databaseId}) on ${repo}#${number}.`;
    await run("gh", ["run", "rerun", String(runs[0].databaseId), "--failed", "-R", repo]);
    return `Re-running the failed jobs of "${runs[0].name}" on ${repo}#${number}. I'll tell you if it still fails.`;
  }

  return "There's no automatic fix for that one; it needs you (or a person) to look at it.";
}
