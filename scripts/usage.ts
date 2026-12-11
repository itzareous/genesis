// Item 1: the Claude plan's usage. Unit checks, then a test engine that starts with usage at 92%.
// Run with GENESIS_TEST=1 (the script sets it for the engine; unit checks use data/usage.test.json).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { rmSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { DATA, TEST } from "../src/config.js";
import { busiest, employeesShouldWait, isLimited, modelFor, noteRateLimit, readUsage, takeWarning } from "../src/usage.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/usage.ts (keeps the real data/usage.json untouched)");
const FILE = join(DATA, "usage.test.json");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const soon = Math.round(Date.now() / 1000) + 3 * 3600;
const at = (five: number, extra: object = {}) =>
  noteRateLimit({ status: five >= 1 ? "rejected" : five >= 0.8 ? "allowed_warning" : "allowed", resetsAt: soon, rateLimitType: "five_hour", ...extra,
    unifiedWindows: { five_hour: { utilization: five, resetsAt: soon, status: "allowed" }, seven_day: { utilization: 0.04, resetsAt: soon + 86400 * 4, status: "allowed" } } });

rmSync(FILE, { force: true });
at(0.25);
check("a real-shaped event is read (5-hour 25%)", busiest()?.name === "five_hour" && busiest()?.percent === 25);
check("at 25%: employees work, Genesis on its usual model", !employeesShouldWait() && modelFor("claude-opus-5-5") === "claude-opus-5-5");
check("no warning at 25%", !takeWarning());
at(0.82);
check("at 82%: scheduled employees wait", /Paused to save/.test(employeesShouldWait() ?? ""), employeesShouldWait() ?? "");
check("…Genesis keeps its usual model", modelFor("claude-opus-5-5") === "claude-opus-5-5");
check("…one warning", Boolean(takeWarning()) && !takeWarning());
at(0.92);
check("at 92%: Genesis thinks lighter", modelFor("claude-opus-5-5") === "claude-sonnet-5-5");
at(1.0, { status: "rejected" });
check("refused: limited until it resets", isLimited() && /limit is reached/.test(employeesShouldWait() ?? ""));
noteRateLimit({ status: "allowed", unifiedWindows: { five_hour: { utilization: 0.01, resetsAt: soon + 18000 } } });
check("after a reset: back to normal", !isLimited() && modelFor("claude-opus-5-5") === "claude-opus-5-5" && busiest()?.percent === 4, `busiest ${busiest()?.name} ${busiest()?.percent}%`);

console.log("\n== engine starting with usage at 92%");
rmSync(FILE, { force: true });
at(0.92);
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
let model = "", switched = "", said = "", usageMsg: any, answered = false;
createInterface({ input: core.stderr }).on("line", (l) => {
  model ||= l.match(/session model: (\S+)/)?.[1] ?? "";
  switched ||= l.match(/model → (\S+)/)?.[1] ?? "";
});
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "usage") usageMsg ??= m; // the first one: from the seeded file at start-up
  if (m.t === "delta") said += m.text;
  if (m.t === "done" && /Heads up/.test(said) && !answered) answered = true;
});
// No question yet: a real request would report the real usage and replace the seeded 92%.
for (let i = 0; i < 60 && !(model && /Heads up/.test(said)); i++) await wait(1000);
check("the app is told (meter)", usageMsg?.percent === 92 && usageMsg?.lighter === true, JSON.stringify(usageMsg));
check("Genesis's session starts on the lighter model", model === "claude-sonnet-5-5", model);
check("it warns once, in a fixed line", /Heads up: you've used 92% of your 5-hour Claude allowance/.test(said), said.slice(0, 160));
// Now a real question: its real usage (well under 90%) comes back, and Genesis goes back to its usual model.
core.stdin.write(JSON.stringify({ t: "ask", text: "Reply with just the word ok.", channel: "text" }) + "\n");
for (let i = 0; i < 60 && !switched; i++) await wait(1000);
core.kill();
check("real usage back under the line → usual model again", switched === "claude-opus-5-5", switched || "(no switch)");
console.log("  usage file after the real turn:", JSON.stringify(readUsage().windows));
rmSync(FILE, { force: true });
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
