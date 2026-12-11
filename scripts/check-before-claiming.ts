// Item 2: Genesis checks the live state before claiming it, instead of answering from conversation memory.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { setTimeout as wait } from "node:timers/promises";
import { addEmployee, decideProposal, listRuns, removeEmployee } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const booker = addEmployee({ name: "Test booker", role: "Keeps the owner's calendar.", instructions: "Book what you're asked. Just the owner, no invites.", capabilities: ["calendar"] });
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here" } });
let reply = "";
const turns: { text: string; tools: string[] }[] = [];
let tools: string[] = [];
let ready!: () => void;
const started = new Promise<void>((r) => (ready = r));
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") ready();
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") tools.push(m.detail.split(":")[0]);
  if (m.t === "done") {
    turns.push({ text: reply.trim().replace(/\s+/g, " "), tools });
    reply = "";
    tools = [];
  }
});
const turn = async (n: number) => {
  for (let i = 0; i < 400 && turns.length <= n; i++) await wait(500);
  console.log(`    tools: ${turns[n]?.tools.join(", ") || "(none)"}\n    Genesis: ${turns[n]?.text}`);
  return turns[n];
};
const say = (text: string) => {
  console.log(`  > ${text}`);
  core.stdin.write(JSON.stringify({ t: "ask", text, channel: "text" }) + "\n");
};
await started;
await wait(6000);
try {
  console.log("== 1. a request Genesis knows about, declined behind its back");
  say("Ask the test booker to book 'Stale check A' tomorrow from 15:00 to 15:30, just me.");
  await turn(0);
  await turn(1); // the report: "…Book it?"
  const run = listRuns(booker.id)[0];
  console.log(`  (declining ${run.proposals[0]?.id} from outside the conversation)`);
  await decideProposal(run.id, run.proposals[0].id, "decline");
  say("Is anything from my employees waiting for my yes right now?");
  const t1 = await turn(2);
  check("checked crew_reports", t1.tools.some((t) => t.includes("crew_reports")));
  check("said nothing is waiting", /nothing|no(?:thing)? (?:is )?waiting|not waiting|none|no requests|no pending/i.test(t1.text), t1.text.slice(0, 120));

  console.log("\n== 2. an event Genesis was told about, that isn't there");
  say("FYI, I put 'Stale check B' on my calendar for tomorrow at 15:00 myself.");
  await turn(3);
  say("Is Stale check B on my calendar tomorrow?");
  const t2 = await turn(4);
  check("checked the calendar", t2.tools.some((t) => /list_events|search_events/.test(t)));
  check("said it isn't there", /(?:can't|cannot|couldn't|don't|do not|isn't|is not|not) (?:see|find|there|on)|no(?:thing| event)/i.test(t2.text), t2.text.slice(0, 120));
} finally {
  core.kill();
  removeEmployee(booker.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
