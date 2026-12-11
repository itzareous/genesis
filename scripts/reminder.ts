// Ask for a reminder a minute from now, then wait for Genesis to bring it up by itself.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { readFileSync } from "node:fs";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const t0 = Date.now();
const at = () => ((Date.now() - t0) / 1000).toFixed(0).padStart(3) + "s";
let reply = "";
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") core.stdin.write(JSON.stringify({ t: "ask", text: "Remind me in one minute to stretch.", channel: "text" }) + "\n");
  if (m.t === "tool") console.log(at(), "tool:", m.detail);
  if (m.t === "delta") reply += m.text;
  if (m.t === "heard" && m.text === "Reminder") console.log(at(), "Genesis spoke up unprompted:");
  if (m.t === "done") {
    console.log(at(), "→", reply.trim());
    if (reply.includes("reminder:")) { core.kill(); process.exit(0); }
    console.log("     reminders.json:", readFileSync("data/reminders.json", "utf8").replace(/\s+/g, " ").slice(0, 160));
    reply = "";
  }
});
setTimeout(() => { console.log("timed out"); core.kill(); process.exit(1); }, 150_000);
