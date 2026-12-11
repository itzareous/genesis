// The email flow end to end, stopping before anything is sent: ask, hear the read-back, say "no".
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const turns = ["Email myself a one-line note saying: Genesis email flow test.", "No, don't send it."];
let i = 0, reply = "";
const next = () => {
  if (i >= turns.length) { core.kill(); process.exit(0); }
  reply = "";
  console.log(`\n> ${turns[i]}`);
  send(i === 0 ? { t: "ask", text: turns[i], channel: "voice" } : { t: "command", text: turns[i], followUp: true });
};
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") setTimeout(next, 6000);
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") console.log("  tool:", m.detail.slice(0, 100));
  if (m.t === "approval") console.log("  (approval prompt shown)");
  if (m.t === "done") { console.log("  Genesis:", reply.trim().replace(/\s+/g, " ")); i++; setTimeout(next, 500); }
});
