// Ask about something said earlier today; Genesis should use recall and answer with a time.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const question = process.argv[2] ?? "Earlier today, what did I say when I was talking to you about a video?";
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
let reply = "";
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") core.stdin.write(JSON.stringify({ t: "ask", text: question, channel: "text" }) + "\n");
  if (m.t === "tool") console.log("tool:", m.detail);
  if (m.t === "delta") reply += m.text;
  if (m.t === "done") {
    console.log(reply.trim());
    core.kill();
    process.exit(0);
  }
});
