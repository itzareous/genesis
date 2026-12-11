// Item 4: the start-up hello / morning briefing mentions what employees did overnight that nobody's been told about.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { existsSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { DATA } from "../src/config.js";
import { addEmployee, findRun, newRun, removeEmployee, saveRun } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
rmSync(join(DATA, "history.test.jsonl"), { force: true }); // no recent test greetings, so it says hello
rmSync(join(DATA, "reminders.test.json"), { force: true });
const digest = addEmployee({ name: "Digest tester", role: "Morning inbox digest.", instructions: "", capabilities: ["gmail"], schedule: { kind: "daily", time: "07:30" } });
const now = new Date().toISOString();
const run = { ...newRun(digest, "It's time for your scheduled run. Do your job as described in your instructions.", "schedule"),
  status: "done" as const, startedAt: now, endedAt: now, needsOwner: true,
  summary: "3 emails need replies: Sam about the pricing deck (urgent, due today), Maya about an invoice, and a bank card alert." };
saveRun(run);
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
let said = "", done = false, afterHello = "";
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") core.stdin.write(JSON.stringify({ t: "boot", ear: false }) + "\n");
  if (m.t === "delta") said += m.text;
  if (m.t === "tool" && process.argv.includes("--verbose")) console.log("    tool:", m.detail.slice(0, 90), said ? "(after speaking)" : "");
  if (m.t === "done" && said) done = true;
  if (m.t === "delta" && done) afterHello += m.text;
});
try {
  for (let i = 0; i < 240 && !done; i++) await wait(500);
  for (let i = 0; i < 40 && !findRun(run.id)?.notified; i++) await wait(500); // the briefing marks it once the hello is over
  console.log(`  hello: ${said.trim().replace(/\s+/g, " ")}`);
  check("the hello mentions the digest's most important item", /sam|repl|email/i.test(said));
  check("it doesn't read the whole list", !(/maya/i.test(said) && /bank card/i.test(said)));
  check("the run is marked told (not reported again)", findRun(run.id)?.notified === true);
  check("the hello doesn't talk about reminders", !/remind/i.test(said));
  const file = join(DATA, "reminders.test.json");
  for (let i = 0; i < 120 && !(existsSync(file) && JSON.parse(readFileSync(file, "utf8")).length); i++) await wait(1000);
  const set = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : [];
  check("…the heads-up reminders are still set, silently, afterwards", set.length > 0 && !afterHello.trim(), `${set.length} set; spoken after hello: "${afterHello.trim().slice(0, 60)}"`);
} finally {
  core.kill();
  removeEmployee(digest.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
