// Interrupt a turn mid-thought, then cut a turn off with a new question: neither should surface an error.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const t0 = Date.now();
let errors = 0;
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "delta") return;
  if (m.t === "error") errors++;
  console.log(((Date.now() - t0) / 1000).toFixed(1), l.slice(0, 160));
});
const wait = (s: number) => new Promise((r) => setTimeout(r, s * 1000));
await wait(2);
send({ t: "ask", text: "Write me a 300 word story about city traffic.", channel: "text" });
await wait(1.5);
send({ t: "interrupt" });
await wait(3);
send({ t: "ask", text: "Write me a 300 word story about a generator.", channel: "text" });
await wait(1.5);
send({ t: "ask", text: "Just say: ready.", channel: "text" });
await wait(25);
console.log(errors ? `FAIL: ${errors} error(s)` : "PASS: no errors");
core.kill();
process.exit(0);
