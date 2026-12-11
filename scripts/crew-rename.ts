// The crew (renamed from "employees"): what Genesis calls it, its tools, Telegram, and that approving a crew
// member's request still needs the read-back and a yes. Run: npx tsx scripts/crew-rename.ts
// Starts the engine in test mode (real, short Claude requests). Adds a temporary crew member with one pending
// request that is never carried out (the test says no), and removes both at the end. Nothing is sent or booked.
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { createInterface } from "node:readline";
import { setTimeout as wait } from "node:timers/promises";
import { addEmployee, listRuns, newRun, removeEmployee, saveRun } from "../src/employees.js";
import { COMMANDS, commandReply } from "../src/phone.js";
import { employeeTools } from "../src/tools/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

console.log("== names");
const names = employeeTools.map((t) => t.name);
check("Genesis's crew tools are delegate, crew_reports, approve_crew_action, decline_crew_action",
  ["delegate", "crew_reports", "approve_crew_action", "decline_crew_action"].every((n) => names.includes(n)), names.join(", "));
check("…and no tool description says “employee”", !employeeTools.some((t) => /employee/i.test(t.description.replace(/\(also "my employees"\)/, ""))));
check("Telegram's menu has /crew, not /employees", COMMANDS.some((c) => c.command === "crew") && !COMMANDS.some((c) => c.command === "employees"));
check("/crew answers with “Your crew”", /Your crew/.test(commandReply("crew")?.text ?? ""), (commandReply("crew")?.text ?? "").split("\n")[0]);
check("/employees still works (the old name)", /Your crew/.test(commandReply("employees")?.text ?? ""));
const core = readFileSync("src/core.ts", "utf8");
const brain = readFileSync("src/brain.ts", "utf8");
check("approving a crew member's request goes through the read-back-and-yes gate", core.includes(`CONFIRM_FIRST.add("mcp__genesis__approve_crew_action")`));
check("…and isn't allowed without asking", !/"mcp__genesis__approve_crew_action"/.test(brain));

// A temporary crew member with one request waiting for a yes (never carried out: the test says no).
const member = addEmployee({ name: "Crew test booker", role: "Test only.", instructions: "Test only.", capabilities: ["calendar"] });
const run = newRun(member, "Book the crew rename test.", "test");
run.status = "needs_approval";
run.summary = "Wants to book “Crew rename test (not real)” on 1 Jan 2099 at 17:00.";
run.notified = true;
run.proposals = [{
  id: "crewtest1",
  tool: "mcp__claude_ai_Google_Calendar__create_event",
  input: { summary: "Crew rename test (not real)", startTime: "2099-01-01T17:00:00", endTime: "2099-01-01T17:30:00" },
  detail: "Book “Crew rename test (not real)”, 1 Jan 2099, 17:00–17:30",
  status: "pending",
}];
saveRun(run);

const engine = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
let reply = "";
const replies: string[] = [];
const tools: string[][] = [[]];
let ready!: () => void;
const started = new Promise<void>((r) => (ready = r));
createInterface({ input: engine.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") ready();
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") tools[tools.length - 1].push(String(m.detail).slice(0, 100));
  if (m.t === "done") {
    replies.push(reply.trim().replace(/\s+/g, " "));
    reply = "";
    tools.push([]);
  }
});
const ask = async (text: string) => {
  const n = replies.length;
  console.log(`  > ${text}`);
  engine.stdin.write(JSON.stringify({ t: "ask", text, channel: "text" }) + "\n");
  for (let i = 0; i < 360 && replies.length <= n; i++) await wait(500);
  console.log(`    tools: ${tools[n]?.join(" | ") || "(none)"}\n    Genesis: ${replies[n]}`);
  return { text: replies[n] ?? "", tools: tools[n] ?? [] };
};

try {
  await started;
  await wait(6000);
  console.log("\n== asking about the crew");
  let r = await ask("What has my crew reported lately? One or two sentences.");
  check("“my crew” → crew_reports", r.tools.some((t) => t.includes("crew_reports")));
  check("…and the answer doesn't call them employees", !/employee/i.test(r.text));
  r = await ask("Any news from my employees? One sentence.");
  check("the old word still works: “my employees” → crew_reports", r.tools.some((t) => t.includes("crew_reports")));

  console.log("\n== approving a crew member's request still needs a read-back and a yes");
  r = await ask("Approve the Crew test booker's request.");
  check("Genesis reads it back and asks first", /\?\s*$/.test(r.text), r.text.slice(-90));
  check("…and nothing was carried out yet", listRuns(member.id)[0]?.proposals[0]?.status === "pending");
  // (“No, leave it.” keeps the request waiting, same as before the rename; an explicit decline clears it.)
  r = await ask("No, decline it.");
  const status = listRuns(member.id)[0]?.proposals[0]?.status;
  check("after “No, decline it”: declined, nothing booked", status === "declined", status);
} finally {
  engine.kill();
  removeEmployee(member.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
