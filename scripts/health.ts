// Item 3: problems are kept on the record (plain words, once per outage, capped), and failed employee runs land there.
// Run with GENESIS_TEST=1 (uses data/problems.test.jsonl).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { rmSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { DATA, TEST } from "../src/config.js";
import { Outage, problem, recentProblems } from "../src/health.js";
import { addEmployee, removeEmployee } from "../src/employees.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/health.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const FILE = join(DATA, "problems.test.jsonl");
rmSync(FILE, { force: true });

const tg = new Outage("telegram", "Telegram");
for (let i = 0; i < 5; i++) tg.failed("fetch failed");
tg.ok();
tg.ok();
const outage = recentProblems();
check("an outage is two lines (down, then back), not one per failed try", outage.length === 2 && /isn't reachable/.test(outage[0].summary) && outage[1].resolved === true, outage.map((p) => p.summary).join(" | "));

for (let i = 0; i < 800; i++) problem("engine", `filler ${i}`);
const kept = recentProblems(10_000);
check("the log is capped (newest kept)", kept.length <= 750 && kept.at(-1)?.summary === "filler 799", `${kept.length} lines`);

rmSync(FILE, { force: true });
const broken = addEmployee({ name: "Broken tester", role: "t", instructions: "", capabilities: [], model: "claude-does-not-exist" });
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
createInterface({ input: core.stdout }).on("line", (l) => {
  if (JSON.parse(l).t === "ready") core.stdin.write(JSON.stringify({ t: "runEmployee", id: broken.id, task: "Reply ok." }) + "\n");
});
try {
  for (let i = 0; i < 90 && !recentProblems().some((p) => p.source === "employee"); i++) await wait(1000);
  const p = recentProblems().find((x) => x.source === "employee");
  check("a failed employee run is on the record, with why", Boolean(p) && /Broken tester/.test(p!.summary) && /model/.test(p!.summary + (p!.detail ?? "")), p?.summary);
} finally {
  core.kill();
  removeEmployee(broken.id);
  rmSync(FILE, { force: true });
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
