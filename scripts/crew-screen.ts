// Crew members using the screen (phase 10): one at a time, only while the owner is away (and Genesis isn't using it),
// let go the moment the owner is back, asked once per task, and the app shows whose dots are where.
// Run: GENESIS_TEST=1 npx tsx scripts/crew-screen.ts <a jpeg to stand in for the screen>
//   A stand-in for the Mac app answers look/act/ownerIdle, so "away" and "back" can be set; the runs are real (Haiku).
import { copyFileSync, rmSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { config, DATA, TEST } from "../src/config.js";
import { attachApp, fromApp } from "../src/bridge.js";
import { releaseScreen, screenHolder, takeScreen } from "../src/crewScreen.js";
import { addEmployee, decideProposal, enqueue, listRuns, onRunUpdate, readRun, removeEmployee, SCREEN_GRANT, stopCrew, wakeForTests, type Run } from "../src/employees.js";
import { act } from "../src/tools/screen.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/crew-screen.ts <screen.jpg>");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const jpeg = process.argv[2];

// The stand-in app: the owner's idle time is ours to set; acts are recorded with whose hands they were.
let idle = 0;
const acts: { action: string; member?: string }[] = [];
let freed = 0;
attachApp((msg) => {
  const reply = (r: object) => setTimeout(() => fromApp({ id: msg.id, ...r }), 10);
  if (msg.t === "ownerIdle") return reply({ seconds: idle });
  if (msg.t === "look") {
    const path = join(DATA, `fake-${Date.now()}.jpg`);
    copyFileSync(jpeg, path);
    return reply({ path, width: 800, height: 542 });
  }
  if (msg.t === "act") { acts.push({ action: String(msg.action), member: msg.member as string | undefined }); return reply({ ok: true }); }
  if (msg.t === "elements") return reply({ app: "TextEdit", elements: [{ n: 0, role: "button", label: "New Document", x: 100, y: 100 }] });
  if (msg.t === "screenFree") freed++;
});

const saved = { usage: (config as any).usage, crew: (config as any).crew };
(config as any).usage = { ...(saved.usage ?? {}), crewOneAtATimeAt: 101 };
wakeForTests.settled();
const members = [1, 2].map((i) => addEmployee({ name: `Screen tester ${i}`, role: "Uses apps on the Mac", instructions: "Use the screen tools.", capabilities: ["screen"], model: "claude-haiku-5-5", limits: { maxTurns: 12, maxMinutes: 6, runsPerDay: 20 } } as any));
const ac = () => new AbortController().signal;

try {
  console.log("== the screen: one member, only while the owner is away");
  const notes: string[] = [];
  idle = 10;
  const a = takeScreen({ id: "run-a" }, "Screen tester 1", ac(), (w) => notes.push(String(w)));
  await sleep(500);
  check("the owner is at the Mac: it waits", !screenHolder() && notes[0] === "the owner is at the Mac", notes.join(" | "));
  idle = 500;
  check("the owner's away: it takes the screen", (await a) === null && screenHolder()?.runId === "run-a");
  const notes2: string[] = [];
  const b = takeScreen({ id: "run-b" }, "Screen tester 2", ac(), (w) => notes2.push(String(w)));
  await sleep(500);
  check("a second member waits its turn", screenHolder()?.runId === "run-a" && notes2[0] === "Screen tester 1 is using the screen", notes2.join(" | "));
  releaseScreen("run-a");
  check("when the first lets go, the second gets it", (await b) === null && screenHolder()?.runId === "run-b" && freed >= 1);
  releaseScreen("run-b");
  await act({ action: "click", x: 1, y: 1 }, ""); // Genesis itself acting (no member)
  const notes3: string[] = [];
  const stopper = new AbortController();
  const c = takeScreen({ id: "run-c" }, "Screen tester 1", stopper.signal, (w) => notes3.push(String(w)));
  await sleep(500);
  check("Genesis used the screen just now: members keep off", !screenHolder() && notes3[0] === "Genesis is using the screen", notes3.join(" | "));
  stopper.abort();
  check("stopping while waiting gives up", (await c) === "Stopped.");
  check("Genesis's own hands carry no member name", acts.at(-1)?.member === undefined);

  console.log("\n== a real run: asked once per task, then works only while you're away");
  await sleep(61_000); // Genesis's minute away from the screen
  idle = 500;
  const task = "Use the screen: look at it, then list TextEdit's controls and press the New Document button. Report what you did.";
  let r = enqueue(members[0], task, "dashboard");
  for (let i = 0; i < 120 && ["queued", "running"].includes(readRun(r.employeeId, r.id)?.status ?? ""); i++) await sleep(1000);
  r = readRun(r.employeeId, r.id)!;
  const grant = r.proposals.find((p) => p.tool === SCREEN_GRANT);
  check("its first screen action is held for a yes (once per task)", r.status === "needs_approval" && !!grant && acts.filter((x) => x.member).length === 0, `${r.status}: ${grant?.question}`);
  const said = await decideProposal(r.id, grant!.id, "approve");
  check("yes starts the task again, with the screen", /starts again, with the screen/.test(said), said);
  await sleep(500);
  const again = listRuns(members[0].id, 5).find((x) => x.resumeOf === r.id)!;
  const waits: string[] = [];
  onRunUpdate((x) => { if (x.id === again.id && x.screenWaiting) waits.push(x.screenWaiting); });
  // The owner comes back after its first action, then leaves again.
  let came = false;
  for (let i = 0; i < 180 && ["queued", "running"].includes(readRun(again.employeeId, again.id)?.status ?? ""); i++) {
    if (!came && acts.some((x) => x.member === members[0].name)) { idle = 0; came = true; setTimeout(() => (idle = 500), 8000); }
    await sleep(1000);
  }
  const end = readRun(again.employeeId, again.id)!;
  const mine = acts.filter((x) => x.member === members[0].name);
  check("it worked on the screen, its name on every action", end.status === "done" && mine.length > 0 && end.screenApproved === true, `${end.status}: ${end.summary} · ${mine.map((x) => x.action).join(",")}`);
  check("when the owner came back it waited, and carried on once they'd gone", came && waits.some((w) => /at the Mac/.test(w)), waits[0] ?? "never waited");
  check("the screen was let go at the end", !screenHolder());

  console.log("\n== Stop the Crew lets go of the screen");
  idle = 500;
  let r3 = enqueue(members[1], "Look at the screen every few seconds for a while with the look tool, ten times, then report.", "dashboard", { screenApproved: true } as Partial<Run>);
  for (let i = 0; i < 90 && screenHolder()?.runId !== r3.id; i++) await sleep(1000);
  const held = screenHolder()?.runId === r3.id;
  await stopCrew();
  for (let i = 0; i < 30 && readRun(r3.employeeId, r3.id)?.status === "running"; i++) await sleep(500);
  r3 = readRun(r3.employeeId, r3.id)!;
  check("it had the screen, and Stop let it go", held && !screenHolder() && r3.summary === "Stopped by you.", `${held} ${r3.summary}`);
} finally {
  (config as any).usage = saved.usage;
  for (const m of members) removeEmployee(m.id);
  for (const f of readdirSync(DATA).filter((f) => f.startsWith("fake-"))) rmSync(join(DATA, f), { force: true });
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
