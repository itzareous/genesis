// Stop the Crew (phase 10): everything halts now. Running members stop (no retry), the queue is cleared, retries
// waiting to happen are cancelled, the Mac is let go, and a project's stopped step waits with Try again.
// Run: GENESIS_TEST=1 npx tsx scripts/crew-stop.ts   (real Haiku runs, stopped a few seconds in)
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { config, DATA, TEST } from "../src/config.js";
import { addEmployee, currentRuns, enqueue, onStopCrew, readRun, removeEmployee, stopCrew, wakeForTests } from "../src/employees.js";
import { holdingAwake } from "../src/awake.js";
import { approveProject, readProject, saveProject, startProjects, type Project } from "../src/projects.js";
import { commandReply } from "../src/phone.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/crew-stop.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const saved = { crew: (config as any).crew, usage: (config as any).usage };
const root = realpathSync(mkdtempSync(join(tmpdir(), "genesis-stop-"))); // the project's folder goes here, not in ~/Genesis Projects
(config as any).crew = { ...(saved.crew ?? {}), parallel: 2, keepAwake: true, projectsFolder: root };
(config as any).usage = { ...(saved.usage ?? {}), crewOneAtATimeAt: 101 };
wakeForTests.settled();
startProjects();
const m = [1, 2, 3].map((i) => addEmployee({ name: `Stop tester ${i}`, role: "Test member", instructions: "Do the task carefully.", capabilities: ["web"], model: "claude-haiku-5-5", limits: { maxTurns: 30, maxMinutes: 5, runsPerDay: 20 } } as any));
const slow = "Search the web for the history of the teapot, then the history of the kettle, then the history of tea in Japan, reading two pages for each, and write a long summary.";
const project = `test-stop-${Date.now()}`;
let hooked = false;
onStopCrew(() => { hooked = true; });

try {
  const p: Project = { id: project, title: "Stop test", goal: "g", status: "draft", created: new Date().toISOString(), reviewHandoffs: false,
    steps: [{ id: "s1", memberId: m[0].id, memberName: m[0].name, task: slow, deliverable: "a summary", status: "todo", runIds: [] }] };
  saveProject(p);
  approveProject(project);
  const r2 = enqueue(m[1], slow, "dashboard");
  const r3 = enqueue(m[2], slow, "dashboard"); // waits its turn (2 at once)
  for (let i = 0; i < 60 && currentRuns().length < 2; i++) await sleep(500);
  await sleep(6000); // let them get going
  const before = currentRuns().length;
  const r1id = readProject(project)!.steps[0].runIds.at(-1)!;
  check("two working, one waiting, the Mac held awake", before === 2 && readRun(m[2].id, r3.id)?.status === "queued" && holdingAwake());

  const said = commandReply("stop")!.text; // /stop on the phone
  check("/stop answers straight away, naming who's stopping", /Stopping the crew: .*Stop tester/.test(said), said);
  for (let i = 0; i < 60 && currentRuns().length; i++) await sleep(500);
  const a = readRun(m[0].id, r1id)!, b = readRun(m[1].id, r2.id)!, c = readRun(m[2].id, r3.id)!;
  check("the running ones stopped: “Stopped by you”", [a, b].every((r) => r.status === "interrupted" && r.summary === "Stopped by you."), `${a.status}/${a.summary} · ${b.status}/${b.summary}`);
  check("the waiting one never started", c.status === "interrupted" && !c.startedAt && /before it started/.test(c.summary ?? ""), c.summary);
  check("no retries for a stop", !a.willRetry && !b.willRetry);
  check("the Mac is let go", !holdingAwake());
  check("the stop hooks ran (browsers, screen)", hooked);
  const step = readProject(project)!.steps[0];
  check("the project waits with the step stopped (Try again)", readProject(project)!.status === "waiting" && step.status === "failed" && step.summary === "Stopped by you.", `${readProject(project)!.status}, ${step.status}`);
  await sleep(8000);
  check("nothing started again by itself", currentRuns().length === 0);
  const again = await stopCrew();
  check("stopping when idle says so", again.stopped.length === 0 && again.cleared === 0);
  for (const [e, r] of [[m[0], a], [m[1], b], [m[2], c]] as const) rmSync(join(DATA, "employees", e.id, "runs", `${r.id}.json`), { force: true });
} finally {
  (config as any).crew = saved.crew;
  (config as any).usage = saved.usage;
  for (const e of m) removeEmployee(e.id);
  rmSync(join(DATA, "projects", `${project}.json`), { force: true });
  rmSync(root, { recursive: true, force: true });
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
