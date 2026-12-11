// Approvals answered by voice: "no" to sending a real email (so nothing is sent), "yes" to a harmless shell command.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const steps = [
  { ask: "Email myself a one-line note saying: Genesis voice approval test.", answer: "no, not yet" },
  { ask: "Run the shell command `echo genesis-ok` and tell me what it printed.", answer: "yes" },
];
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
let i = 0, reply = "";
const next = () => {
  if (i >= steps.length) { core.kill(); process.exit(0); }
  reply = "";
  console.log(`\n> ${steps[i].ask}`);
  send({ t: "ask", text: steps[i].ask, channel: "voice" });
};
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") setTimeout(next, 6000);
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") console.log("  tool:", m.detail.slice(0, 110));
  if (m.t === "approval") {
    console.log(`  approval asked → said "${steps[i].answer}"`);
    setTimeout(() => send({ t: "command", text: steps[i].answer, followUp: true }), 800);
  }
  if (m.t === "approvalClosed") console.log("  approval card closed");
  if (m.t === "done") { console.log("  Genesis:", reply.trim().replace(/\s+/g, " ")); i++; setTimeout(next, 500); }
});
