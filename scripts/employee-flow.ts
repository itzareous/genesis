// Employees, slice 3: ask Genesis to hand a task to an employee, wait for it, then ask what it found.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { setTimeout as wait } from "node:timers/promises";
import { addEmployee, listRuns, removeEmployee } from "../src/employees.js";

const analyst = addEmployee({
  name: "Test analyst",
  role: "Research analyst: looks things up and reports back with sources.",
  instructions: "Short reports with source links.",
  capabilities: ["web"],
});
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, GENESIS_TEST: "1" } });
createInterface({ input: core.stderr }).on("line", (l) => process.argv.includes("--verbose") && console.log("    [stderr]", l.slice(0, 200)));
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
let reply = "", tools: string[] = [], waiting: ((r: string) => void) | undefined;
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") ready();
  if (process.argv.includes("--verbose") && !["delta", "state"].includes(m.t)) console.log("    [engine]", l.slice(0, 200));
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") tools.push(m.detail.slice(0, 160));
  if (m.t === "done") waiting?.(reply.trim().replace(/\s+/g, " "));
});
let ready!: () => void;
await new Promise<void>((r) => (ready = r));
await wait(6000);
const ask = async (text: string) => {
  reply = "";
  tools = [];
  console.log(`\n> ${text}`);
  const done = new Promise<string>((r) => (waiting = r));
  send({ t: "ask", text, channel: "text" });
  const answer = await done;
  for (const t of tools) console.log("  tool:", t);
  console.log("  Genesis:", answer);
  return answer;
};
try {
  await ask("Ask the test analyst to find the current price of a PlayStation 5 (standard, disc) in the UK, in pounds.");
  const run = listRuns(analyst.id)[0];
  console.log(`\n  run: ${run?.status}, trigger ${run?.trigger}, task: ${run?.task}`);
  for (let i = 0; i < 300 && !["done", "failed", "interrupted", "over_budget"].includes(listRuns(analyst.id)[0]?.status); i++) await wait(1000);
  const finished = listRuns(analyst.id)[0];
  console.log(`  run finished: ${finished?.status} in ${finished?.endedAt && finished.startedAt ? Math.round((Date.parse(finished.endedAt) - Date.parse(finished.startedAt)) / 1000) : "?"} s: ${finished?.summary}`);
  await ask("What did the test analyst find?");
} finally {
  core.kill();
  removeEmployee(analyst.id);
}
process.exit(0);
