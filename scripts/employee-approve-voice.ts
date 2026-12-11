// Employees, slice 7: approving an employee's request by voice (read back, yes → done; no → nothing).
// Leaves "Employee approval test V1" on tomorrow's calendar (delete it after checking).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { setTimeout as wait } from "node:timers/promises";
import { addEmployee, listRuns, removeEmployee } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const booker = addEmployee({ name: "Test booker", role: "Keeps the owner's calendar.", instructions: "Book what you're asked. Just the owner, no invites.", capabilities: ["calendar"] });
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
let reply = "";
const replies: string[] = [];
const tools: string[][] = [[]];
let ready!: () => void;
const started = new Promise<void>((r) => (ready = r));
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") ready();
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") tools[tools.length - 1].push(m.detail.slice(0, 120));
  if (m.t === "done") {
    replies.push(reply.trim().replace(/\s+/g, " "));
    reply = "";
    tools.push([]);
  }
});
const nextReply = async (n: number) => {
  for (let i = 0; i < 400 && replies.length <= n; i++) await wait(500);
  for (const t of tools[n] ?? []) console.log(`    tool: ${t}`);
  console.log(`    Genesis: ${replies[n]}`);
  return replies[n] ?? "";
};
const say = (text: string) => {
  console.log(`  > ${text}`);
  core.stdin.write(JSON.stringify({ t: "ask", text, channel: "text" }) + "\n");
};
await started;
await wait(6000);
try {
  for (const [name, answer, approve] of [["V1", "Yes, go ahead.", true], ["V2", "No, leave it.", false]] as const) {
    console.log(`\n== ${name}: ${approve ? "yes" : "no"}`);
    const n = replies.length;
    say(`Ask the test booker to book 'Employee approval test ${name}' tomorrow from 17:00 to 17:30, just me.`);
    await nextReply(n);
    const asked = await nextReply(n + 1); // the report, unprompted, once the booker is done
    check("Genesis reads the request back and asks", /\?\s*$/.test(asked) && /17|five/i.test(asked), asked.slice(-80));
    const run = listRuns(booker.id)[0];
    check("held, not done yet", run?.proposals[0]?.status === "pending", run?.proposals[0]?.status);
    say(answer);
    await nextReply(n + 2);
    const after = listRuns(booker.id)[0];
    const want = approve ? "done" : "declined";
    check(`after "${answer}": request ${want}`, after?.proposals[0]?.status === want, `${after?.proposals[0]?.status}: ${after?.proposals[0]?.result ?? ""}`);
  }
} finally {
  core.kill();
  removeEmployee(booker.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
