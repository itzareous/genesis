// The 23 Nov morning digest failure, replayed: a run started during a dark wake, frozen by sleep, killed by its
// timer on wake, and its report lost because the network was down. Each part of the fix, checked.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { readFileSync, writeFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { config, DATA } from "../src/config.js";
import { addEmployee, enqueue, listRuns, newRun, readyForScheduledWork, removeEmployee, retryLater, scheduleTick, wakeForTests } from "../src/employees.js";

process.env.GENESIS_RETRY_SECONDS = "5";
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const settle = async (id: string, n = 1, secs = 120) => {
  for (let i = 0; i < secs && listRuns(id).filter((r) => !["queued", "running"].includes(r.status)).length < n; i++) await wait(1000);
  return listRuns(id);
};
const STATE = join(DATA, "employees", "schedule.json");
const created: string[] = [];
const quick = { role: "t", instructions: "Reply with one short line. Use no tools.", capabilities: [] as [] };

try {
  console.log("== 1. right after waking, or offline: scheduled work waits (and keeps its slot)");
  const hhmm = new Date(Date.now() - 3_600_000).toLocaleTimeString("en-GB", { timeZone: config.timezone, hour: "2-digit", minute: "2-digit" });
  const digest = addEmployee({ ...quick, name: "Wake tester", schedule: { kind: "daily", time: hhmm } });
  created.push(digest.id);
  const state = existsSync(STATE) ? JSON.parse(readFileSync(STATE, "utf8")) : {};
  state[digest.id] = new Date(Date.now() - 2 * 86_400_000).toISOString(); // last ran two days ago: today's slot is due
  writeFileSync(STATE, JSON.stringify(state, null, 2));
  wakeForTests.justWoke();
  wakeForTests.online(true);
  scheduleTick();
  check("just woke: not started", !readyForScheduledWork() && listRuns(digest.id).length === 0);
  wakeForTests.settled();
  wakeForTests.online(false);
  scheduleTick();
  check("awake but offline: not started", listRuns(digest.id).length === 0);
  check("…and the slot is kept for later", JSON.parse(readFileSync(STATE, "utf8"))[digest.id] === state[digest.id]);
  wakeForTests.online(true);
  scheduleTick();
  const ran = await settle(digest.id);
  check("awake and online: it runs", ran[0]?.status === "done", ran[0]?.status);
  wakeForTests.release();

  console.log("\n== 2. the Mac sleeps mid-run (engine frozen 65 s)");
  const sleeper = addEmployee({ ...quick, name: "Sleep tester", instructions: "Write a 250-word story about a lighthouse. Use no tools." });
  created.push(sleeper.id);
  enqueue(sleeper, "Write the story.", "schedule");
  for (let i = 0; i < 30 && listRuns(sleeper.id)[0]?.status !== "running"; i++) await wait(500);
  await wait(4000);
  const frozenUntil = Date.now() + 65_000;
  while (Date.now() < frozenUntil) {} // like sleep: nothing in this process runs
  const runs = await settle(sleeper.id, 2, 180);
  const [second, first] = runs;
  check("the first try is marked as the Mac sleeping, not as too slow", first?.status === "interrupted" && /went to sleep/.test(first.error ?? ""), first?.error);
  check("…kept quiet, and tried again", first?.notified === true && /Trying again/.test(first.summary ?? "") && second?.attempt === 2);
  check("…and the retry finished", second?.status === "done", second?.status);

  console.log("\n== 3. failures: passing ones are retried quietly up to three tries; real ones are told at once");
  const broken = addEmployee({ ...quick, name: "Broken tester", model: "claude-does-not-exist" });
  created.push(broken.id);
  enqueue(broken, "Reply ok.", "schedule");
  const [bad] = await settle(broken.id, 1, 60);
  await wait(7000); // longer than the retry delay: no second try should appear
  check("a failure in the work itself (a bad model) isn't retried", listRuns(broken.id).length === 1 && bad.status === "failed" && !bad.retryable, bad.error);
  check("…and is left for the owner to hear about", !listRuns(broken.id)[0].notified);
  const paused = addEmployee({ ...quick, name: "Retry tester", enabled: false }); // paused, so a scheduled retry doesn't really run
  created.push(paused.id);
  const flaky = (attempt: number) => ({ ...newRun(paused, "t", "schedule"), status: "interrupted" as const, retryable: true, attempt, summary: "The Mac went to sleep." });
  const early = flaky(2);
  retryLater(paused, early);
  check("a passing failure before the last try: quiet, trying again", early.notified === true && /Trying again/.test(early.summary ?? ""));
  const last = flaky(3);
  retryLater(paused, last);
  check("on the third try: no more retries, and the owner hears", !last.notified && !/Trying again/.test(last.summary ?? ""));
} finally {
  for (const id of created) removeEmployee(id);
}

console.log("\n== 4. a report while Telegram is unreachable stays queued");
const analyst = addEmployee({ ...quick, name: "Offline tester" });
const core = spawn("node", ["--import", "tsx", "src/core.ts"], {
  stdio: ["pipe", "pipe", "pipe"],
  env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "away", GENESIS_TELEGRAM_API: "http://127.0.0.1:9" },
});
let retries = 0;
createInterface({ input: core.stderr }).on("line", (l) => /couldn't reach Telegram/.test(l) && retries++);
createInterface({ input: core.stdout }).on("line", (l) => {
  if (JSON.parse(l).t === "ready") setTimeout(() => core.stdin.write(JSON.stringify({ t: "ask", text: "Ask the offline tester to say hello.", channel: "text" }) + "\n"), 6000);
});
try {
  for (let i = 0; i < 180 && retries < 2; i++) await wait(1000);
  const run = listRuns(analyst.id)[0];
  check("delivery retried while unreachable", retries >= 2, `${retries} tries`);
  check("…and the report isn't marked told (it's still waiting to go)", run?.status === "done" && !run.notified, `${run?.status}, notified ${run?.notified}`);
} finally {
  core.kill();
  removeEmployee(analyst.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
