// A follow-up without the wake word: TV-like chatter should be ignored, a real follow-up answered.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const steps: [string, boolean][] = [
  ["What's the capital of Ghana? One short sentence.", false],
  ["And then the detective said, you'll never get away with this, Marcus.", true],
  ["What about Portugal?", true],
];
let i = 0;
let reply = "";
const next = () => {
  if (i >= steps.length) { core.kill(); process.exit(0); }
  const [text, followUp] = steps[i++];
  reply = "";
  console.log(`\n> ${followUp ? "(follow-up) " : ""}${text}`);
  send({ t: "command", text, followUp });
};
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") { send({ t: "stopSpeaking" }); next(); }
  if (m.t === "delta") reply += m.text;
  if (m.t === "ignored") console.log("  → ignored (silent)");
  if (m.t === "done") { if (reply) console.log("  → " + reply.trim()); setTimeout(next, 300); }
});
