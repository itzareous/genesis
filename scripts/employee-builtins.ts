// Employees, slice 8: the built-in watchers. Switch, work log, outside employee limits, and Genesis can ask about them.
// Writes one clearly-labelled test entry to the Systems watcher's log (--cleanup removes it and resets the switches).
import { existsSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA } from "../src/config.js";
import { builtinEnabled, listRuns, recordBuiltinRun, usageToday } from "../src/employees.js";
import { delegateTool, employeeReportsTool } from "../src/tools/employees.js";

const FILE = join(DATA, "builtins.json");
const runsDir = join(DATA, "employees", "builtin-systems", "runs");
if (process.argv.includes("--cleanup")) {
  // Only the entries this test wrote (their summary starts "TEST:"); real alerts stay.
  for (const f of existsSync(runsDir) ? readdirSync(runsDir) : []) {
    if (JSON.parse(readFileSync(join(runsDir, f), "utf8")).summary?.startsWith("TEST:")) rmSync(join(runsDir, f));
  }
  rmSync(FILE, { force: true });
  console.log("cleaned up");
  process.exit(0);
}
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const call = async (t: any, args: object) => (await t.handler(args, {})).content[0].text as string;

check("on by default", builtinEnabled("inbox") && builtinEnabled("systems"));
writeFileSync(FILE, JSON.stringify({ inbox: { enabled: false } }));
check("switched off in data/builtins.json → off", !builtinEnabled("inbox") && builtinEnabled("systems"));
writeFileSync(FILE, JSON.stringify({ inbox: { enabled: true } }));

const usage = usageToday().runs;
const run = recordBuiltinRun("systems", "TEST: Broke: backup drive", "- ⚠️ **backup drive** (TEST entry): last backup 2 days ago (fix available: restart the backup)");
check("what it found is logged as a run, already told", listRuns("builtin-systems")[0]?.id === run.id && run.notified === true);
check("doesn't count towards employee limits", usageToday().runs === usage, `${usage} → ${usageToday().runs}`);
const reports = await call(employeeReportsTool, { member: "systems watcher" });
check("Genesis can ask the systems watcher what it found", reports.includes("TEST: Broke: backup drive"), reports.split("\n")[1]);
const roster = await call(employeeReportsTool, {});
check("…and the roster lists both built-ins", roster.includes("Inbox watcher (built in)") && roster.includes("Systems watcher (built in)"));
const task = await call(delegateTool, { member: "inbox watcher", task: "Do something else" });
check("built-ins can't be given tasks", /built in/.test(task), task);
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
