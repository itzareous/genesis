// Employees, slice 6: who gets told about a finished run, and how (out loud at the Mac, or Telegram when away).
// The "away" part sends one real Telegram message to the paired chat.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { DATA } from "../src/config.js";
import { addEmployee, listRuns, removeEmployee, shouldNotify, type Employee, type Run } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

console.log("== who gets told");
const base: Run = { id: "x", employeeId: "e", employee: "E", task: "t", trigger: "schedule", status: "done", queuedAt: "", tools: [], denied: [], proposals: [] };
const emp = (notify: Employee["notify"]) => ({ notify }) as Employee;
check("asked by voice → told", shouldNotify({ ...base, trigger: "voice" }, emp("never")));
check("asked on Telegram → told", shouldNotify({ ...base, trigger: "telegram" }, emp("never")));
check("from the dashboard → not told", !shouldNotify({ ...base, trigger: "dashboard" }, emp("always")));
const pendingRequest = { id: "p", tool: "t", input: {}, detail: "d", status: "pending" as const };
check("dashboard run that needs approval → told", shouldNotify({ ...base, trigger: "dashboard", status: "needs_approval", proposals: [pendingRequest] }, emp("never")));
check("scheduled, 'always' → told", shouldNotify(base, emp("always")));
check("scheduled, 'never' → not told", !shouldNotify(base, emp("never")));
check("scheduled, 'important', nothing for them → not told", !shouldNotify(base, emp("important")));
check("scheduled, 'important', needs them → told", shouldNotify({ ...base, needsOwner: true }, emp("important")));
check("scheduled, 'important', failed → told", shouldNotify({ ...base, status: "failed" }, emp("important")));
const decided = { id: "p", tool: "t", input: {}, detail: "d", status: "done" as const, decidedAt: "now" };
check("you already approved something on it → not told again", !shouldNotify({ ...base, trigger: "voice", status: "done", proposals: [decided] }, emp("always")));
check("needs approval but nothing left pending → not told", !shouldNotify({ ...base, trigger: "dashboard", status: "needs_approval", proposals: [{ ...decided, status: "approved", decidedAt: undefined }] }, emp("never")));
check("already told → not again", !shouldNotify({ ...base, trigger: "voice", notified: true }, emp("always")));

const HISTORY = join(DATA, "history.test.jsonl");
const lines = () => (existsSync(HISTORY) ? readFileSync(HISTORY, "utf8").trim().split("\n").filter(Boolean) : []);

async function session(presence: "here" | "away") {
  const analyst = addEmployee({ name: "Test analyst", role: "Answers quick questions.", instructions: "Answer in one line. Use no tools.", capabilities: [] });
  const core = spawn("node", ["--import", "tsx", "src/core.ts"], {
    stdio: ["pipe", "pipe", "pipe"],
    env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: presence },
  });
  createInterface({ input: core.stderr }).on("line", (l) => /telegram|reports/.test(l) && !/not polling/.test(l) && console.log("    [engine]", l.slice(0, 160)));
  let reply = "";
  const replies: string[] = [];
  let ready!: () => void;
  const started = new Promise<void>((r) => (ready = r));
  createInterface({ input: core.stdout }).on("line", (l) => {
    const m = JSON.parse(l);
    if (m.t === "ready") ready();
    if (m.t === "delta") reply += m.text;
    if (m.t === "done") {
      replies.push(reply.trim().replace(/\s+/g, " "));
      reply = "";
    }
  });
  const ask = async (text: string) => {
    const n = replies.length;
    console.log(`  > ${text}`);
    core.stdin.write(JSON.stringify({ t: "ask", text, channel: "text" }) + "\n");
    for (let i = 0; i < 120 && replies.length === n; i++) await wait(500);
    console.log(`    Genesis: ${replies[n]}`);
  };
  await started;
  await wait(6000);
  const before = lines().length;
  try {
    await ask("Ask the test analyst what the capital of Portugal is.");
    for (let i = 0; i < 90 && !listRuns(analyst.id)[0]?.notified; i++) await wait(1000);
    const run = listRuns(analyst.id)[0];
    check(`${presence}: run finished and was marked told`, run?.status === "done" && run.notified === true, `${run?.status}, notified ${run?.notified}`);
    if (presence === "here") {
      for (let i = 0; i < 60 && replies.length < 2; i++) await wait(500);
      console.log(`    Genesis (unprompted): ${replies[1]}`);
      const recorded = lines().slice(before).map((l) => JSON.parse(l));
      check("here: Genesis said it out loud, recorded as a report", recorded.some((r) => r.prompt === "Report from Test analyst" && r.kind === "alert" && r.channel === "voice"));
      await ask("What exactly did it say?");
      check("here: Genesis can answer from the report", /lisbon/i.test(replies[2] ?? ""), replies[2]);
    } else {
      const recorded = lines().slice(before).map((l) => JSON.parse(l));
      check("away: nothing said out loud", !recorded.some((r) => r.prompt === "Report from Test analyst"));
    }
  } finally {
    core.kill();
    removeEmployee(analyst.id);
  }
}

if (process.argv.includes("--policy")) {
  console.log(failures ? `\n${failures} FAILED` : "\nall passed");
  process.exit(failures ? 1 : 0);
}
console.log("\n== at the Mac: Genesis tells you");
await session("here");
console.log("\n== away: Telegram (sends one real message)");
await session("away");
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
