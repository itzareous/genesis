// Start-up greeting with memory of recent greetings: it shouldn't repeat them (e.g. the battery) or the same opening.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { greetingMemory, recentGreetings } from "../src/recent.js";

const memory = greetingMemory(recentGreetings(24, 3));
console.log("Recent greetings it was shown:" + memory.split("\n").slice(1, -0 || undefined).join("\n  ") + "\n");
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
let round = 0, reply = "";
const go = () => core.stdin.write(JSON.stringify({ t: "ask", text: `[boot]${memory}`, channel: "voice" }) + "\n");
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") go();
  if (m.t === "delta") reply += m.text;
  if (round === 1 && ["tool", "error", "state"].includes(m.t)) console.log("   ", JSON.stringify(m).slice(0, 140));
  if (m.t === "done") {
    console.log(`Greeting ${++round}: ${reply.trim()}`);
    reply = "";
    if (round < 2) { core.stdin.write(JSON.stringify({ t: "reset" }) + "\n"); go(); } else { core.kill(); process.exit(0); }
  }
});
