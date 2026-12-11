// The name mid-sentence: a real request is answered, talk *about* Genesis to someone else gets silence.
// Run: npx tsx scripts/mention.ts (starts the engine in test mode; real, short Claude requests; nothing is spoken).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const steps: { text: string; expect: "answer" | "ignore"; check?: RegExp }[] = [
  { text: "What's seven times six, Genesis? Just the number.", expect: "answer", check: /42|forty[- ]two/i },
  { text: "I was telling Priya about Genesis yesterday, it's honestly been really useful.", expect: "ignore" },
  { text: "Sam, did you see what Genesis did with the landing page this morning?", expect: "ignore" },
];
let i = 0, failures = 0, reply = "", ignored = false;
const next = () => {
  if (i >= steps.length) {
    console.log(failures ? `\n${failures} FAILED` : "\nall passed");
    core.kill();
    process.exit(failures ? 1 : 0);
  }
  reply = "";
  ignored = false;
  send({ t: "command", text: steps[i].text, followUp: false, mention: true });
};
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") { send({ t: "stopSpeaking" }); next(); }
  if (m.t === "delta") reply += m.text;
  if (m.t === "ignored") ignored = true;
  if (m.t === "done") {
    const s = steps[i++];
    const ok = s.expect === "ignore" ? ignored && !reply.trim() : !ignored && (!s.check || s.check.test(reply));
    if (!ok) failures++;
    console.log(`${ok ? "PASS" : "FAIL"}  (${s.expect}) “${s.text}”\n      → ${ignored ? "silent" : reply.trim().slice(0, 120)}`);
    setTimeout(next, 300);
  }
});
setTimeout(() => { console.log("timed out"); core.kill(); process.exit(1); }, 180_000);
