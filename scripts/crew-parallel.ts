// Several at once (phase 9): members work in parallel within a usage budget, the Mac stays awake while they work
// (on power only), and work cut off by sleep or a restart picks up again once the Mac is awake.
// Run: GENESIS_TEST=1 npx tsx scripts/crew-parallel.ts
//   The rules are checked directly; parallel runs, keeping awake and resuming after a restart use tiny real Haiku runs.
import { execFileSync } from "node:child_process";
import { rmSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, TEST } from "../src/config.js";
import {
  addEmployee, crewCapacity, crewWork, currentRuns, enqueue, newRun, onRunUpdate, readRun, recoverRuns, removeEmployee, saveRun, shouldNotify,
  systemPrompt, wakeForTests, willRetry, type Run,
} from "../src/employees.js";
import { awakePid } from "../src/awake.js";
import { onStepRun, readProject, saveProject, startProjects, type Project } from "../src/projects.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/crew-parallel.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const crew = (config as any).crew;
const setCrew = (c: object) => ((config as any).crew = { ...(crew ?? {}), ...c });
const usage = (percent: number) => ({ updatedAt: "", windows: { seven_day: { utilization: percent / 100, resetsAt: Date.now() / 1000 + 3600 } } }) as any;
const assertions = () => execFileSync("pmset", ["-g", "assertions"], { encoding: "utf8" });
// Genesis's own hold (other apps may run caffeinate too): its process, asserting PreventSystemSleep.
let lastPid: number | undefined;
const holding = () => {
  lastPid = awakePid() ?? lastPid;
  return lastPid !== undefined && assertions().split("\n").some((l) => l.includes(`pid ${lastPid}(caffeinate)`) && l.includes("PreventSystemSleep"));
};
const members = [1, 2, 3].map((i) => addEmployee({ name: `Parallel tester ${i}`, role: "Test member", instructions: "Answer briefly.", capabilities: [], model: "claude-haiku-5-5", limits: { maxTurns: 3, maxMinutes: 5, runsPerDay: 20 } } as any));
const tidyProjects: string[] = [];

try {
  console.log("== the rules");
  setCrew({ parallel: undefined, keepAwake: undefined });
  check("defaults: 2 at once, keep awake on", crewWork().parallel === 2 && crewWork().keepAwake === true);
  setCrew({ parallel: 9 });
  check("never more than 4 at once", crewWork().parallel === 4);
  setCrew({ parallel: 2 });
  check("below 60% usage: several at once", crewCapacity(usage(59)) === 2);
  check("from 60%: one at a time", crewCapacity(usage(60)) === 1 && crewCapacity(usage(85)) === 1);

  const base = { ...newRun(members[0], "t", "dashboard"), retryable: true, status: "interrupted" as const };
  check("cut off by sleep: another go (asked-for work too)", willRetry({ ...base, error: "The Mac went to sleep while it was working." }));
  check("stopped at its time limit: no", !willRetry({ ...base, retryable: false, error: "Stopped after 10 minutes (its limit)." }));
  check("after 3 tries: no", !willRetry({ ...base, attempt: 3 }));
  check("no network, scheduled: another go later", willRetry({ ...base, status: "failed", trigger: "schedule", error: "fetch failed" }));
  check("no network, asked for: no (as before)", !willRetry({ ...base, status: "failed", error: "fetch failed" }));
  check("no notice for a run that's about to go again", !shouldNotify({ ...base, trigger: "telegram", willRetry: true }));
  const resumed = systemPrompt(members[0], { ...base, resumeOf: "x", projectFolder: "/tmp/p" } as Run);
  check("a resumed run is told to check what's there and carry on", /cut off before it finished[^\n]*carry on from there/.test(resumed));

  console.log("\n== a project step carries on across a resume");
  startProjects();
  const old = { ...newRun(members[0], "Write a line", "project"), projectId: "", stepId: "s1" } as Run;
  const p: Project = { id: `test-resume-${Date.now()}`, title: "Resume test", goal: "g", status: "running", created: new Date().toISOString(), reviewHandoffs: false,
    steps: [{ id: "s1", memberId: members[0].id, memberName: members[0].name, task: "t", deliverable: "d", status: "working", runIds: [old.id] }] };
  old.projectId = p.id;
  tidyProjects.push(p.id);
  saveProject(p);
  onStepRun({ ...old, status: "interrupted", willRetry: true, error: "The Mac went to sleep while it was working." });
  check("cut off with another go coming: the step stays working", readProject(p.id)?.steps[0].status === "working" && readProject(p.id)?.status === "running");
  const next = { ...newRun(members[0], "Write a line", "project"), projectId: p.id, stepId: "s1", resumeOf: old.id } as Run;
  onStepRun(next);
  check("the new run joins the step", readProject(p.id)?.steps[0].runIds.at(-1) === next.id && readProject(p.id)?.steps[0].status === "queued");
  onStepRun({ ...old, id: "other", status: "failed" } as Run);
  check("an unrelated old run doesn't touch it", readProject(p.id)?.steps[0].status === "queued");

  console.log("\n== real runs: 2 at once, never the same member twice, the Mac kept awake");
  setCrew({ parallel: 2, keepAwake: true });
  const usageLines = (config as any).usage;
  (config as any).usage = { ...(usageLines ?? {}), crewOneAtATimeAt: 101 }; // the real usage may already be past 60%
  wakeForTests.settled();
  let most = 0;
  let sameMemberTwice = false;
  let awakeWhileWorking = false;
  const ours = new Set<string>();
  const stop = setInterval(() => {
    const now = currentRuns().filter((r) => ours.has(r.id));
    most = Math.max(most, now.length);
    if (new Set(now.map((r) => r.employeeId)).size < now.length) sameMemberTwice = true;
    if (now.length && holding()) awakeWhileWorking = true;
  }, 300);
  const task = "Reply with just the word OK. Don't use any tools.";
  const runs = [enqueue(members[0], task, "dashboard"), enqueue(members[1], task, "dashboard"), enqueue(members[2], task, "dashboard"), enqueue(members[0], task, "dashboard")];
  runs.forEach((r) => ours.add(r.id));
  for (let i = 0; i < 240 && runs.some((r) => ["queued", "running"].includes(readRun(r.employeeId, r.id)?.status ?? "")); i++) await sleep(1000);
  clearInterval(stop);
  const ended = runs.map((r) => readRun(r.employeeId, r.id)!);
  check("all four finished", ended.every((r) => r.status === "done"), ended.map((r) => r.status).join(", "));
  check("two worked at the same time, never more", most === 2, `most at once: ${most}`);
  check("a member never had two runs at once", !sameMemberTwice);
  const [a, b] = ended;
  check("the first two overlapped in time", a.startedAt! < b.endedAt! && b.startedAt! < a.endedAt!);
  check("the Mac was kept awake while they worked (PreventSystemSleep, caffeinate)", awakeWhileWorking);
  await sleep(500);
  check("and let go when they finished", !holding());

  console.log("\n== keeping awake can be turned off");
  setCrew({ keepAwake: false });
  let held = false;
  const r5 = enqueue(members[1], task, "dashboard");
  for (let i = 0; i < 120 && ["queued", "running"].includes(readRun(r5.employeeId, r5.id)?.status ?? ""); i++) {
    if (currentRuns().length && holding()) held = true;
    await sleep(500);
  }
  check("off: no assertion while working", !held && awakePid() === undefined && readRun(r5.employeeId, r5.id)?.status === "done");
  (config as any).usage = usageLines;
  setCrew({ keepAwake: true });

  console.log("\n== a restart mid-run: it picks up again on its own");
  const cut = { ...newRun(members[2], task, "dashboard"), status: "running" as const, startedAt: new Date().toISOString() };
  saveRun(cut);
  const resumedRuns: Run[] = [];
  onRunUpdate((r) => { if (r.resumeOf === cut.id && !resumedRuns.some((x) => x.id === r.id)) resumedRuns.push(r); });
  recoverRuns();
  const after = readRun(cut.employeeId, cut.id)!;
  check("marked interrupted, with another go coming", after.status === "interrupted" && after.willRetry === true && /picks up again/.test(after.summary ?? ""), after.summary);
  for (let i = 0; i < 180 && !(resumedRuns[0] && readRun(cut.employeeId, resumedRuns[0].id)?.status === "done"); i++) await sleep(1000);
  const again = resumedRuns[0] && readRun(cut.employeeId, resumedRuns[0].id);
  check("a new run picked it up and finished", again?.status === "done" && again.attempt === 2, again ? `${again.status}, attempt ${again.attempt}` : "none");
  for (const r of [...ended, r5, cut, ...(again ? [again] : [])]) rmSync(join(DATA, "employees", r.employeeId, "runs", `${r.id}.json`), { force: true });
} finally {
  (config as any).crew = crew;
  for (const m of members) removeEmployee(m.id);
  for (const id of tidyProjects) rmSync(join(DATA, "projects", `${id}.json`), { force: true });
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
