// After a revoke in Settings the engine reloads its session (so nothing stale lingers) but keeps the conversation.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const steps = ["Remember for this chat only: the code word is pineapple. Just say ok.", "What was the code word? One word."];
let i = 0, reply = "";
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") setTimeout(() => send({ t: "ask", text: steps[i], channel: "text" }), 6000);
  if (m.t === "delta") reply += m.text;
  if (m.t === "done") {
    console.log(`> ${steps[i]}\n  ${reply.trim()}`);
    reply = "";
    if (++i >= steps.length) { core.kill(); process.exit(0); }
    send({ t: "permissionsChanged" }); // what Settings sends after Revoke
    console.log("  (permissions changed: session reloaded)");
    setTimeout(() => send({ t: "ask", text: steps[i], channel: "text" }), 1500);
  }
});
