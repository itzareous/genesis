// Calendar by voice: ask for a slot, hear the read-back, answer. Pass "no" (default: nothing is booked) or "yes".
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const answer = process.argv[2] ?? "No, leave it.";
const turns: [string, string][] = [
  ["ask", `Book me 30 minutes of focus time tomorrow afternoon, called '${process.argv[3] ?? "Genesis calendar test"}'. Just me, no invites.`],
  ["command", answer],
];
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
let i = 0, reply = "";
const next = () => {
  if (i >= turns.length) { core.kill(); process.exit(0); }
  const [kind, text] = turns[i];
  console.log(`\n> ${text}`);
  reply = "";
  send(kind === "ask" ? { t: "ask", text, channel: "voice" } : { t: "command", text, followUp: true });
};
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") setTimeout(next, 6000);
  if (m.t === "delta") reply += m.text;
  if (m.t === "tool") console.log("  tool:", m.detail.slice(0, 150));
  if (m.t === "approval") console.log("  (approval card shown)");
  if (m.t === "done") { console.log("  Genesis:", reply.trim().replace(/\s+/g, " ")); i++; setTimeout(next, 400); }
});
