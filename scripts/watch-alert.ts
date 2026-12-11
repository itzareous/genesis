// Change detection: the first run reports what's broken, an immediate second run reports nothing new.
// Then show how Genesis would say the first alert out loud.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { rmSync } from "node:fs";
import { watchOnce } from "../src/watch.js";
import { paths } from "../src/config.js";

rmSync(paths.watch, { force: true });
const first = await watchOnce();
console.log("run 1 broke:", first.broke.map((c) => c.name), "fixed:", first.fixed.map((c) => c.name));
const second = await watchOnce();
console.log("run 2 broke:", second.broke.map((c) => c.name), "fixed:", second.fixed.map((c) => c.name));

const text = first.broke.map((c) => `${c.name}: ${c.detail}`).join(". ");
const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
let reply = "";
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") core.stdin.write(JSON.stringify({ t: "ask", channel: "voice", text: `[system alert: tell the owner briefly, in one or two sentences, what changed. Don't list everything that's fine.]\n${text}` }) + "\n");
  if (m.t === "delta") reply += m.text;
  if (m.t === "done") { console.log("Genesis would say:", reply.trim()); core.kill(); process.exit(0); }
});
