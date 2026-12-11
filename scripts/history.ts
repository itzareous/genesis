// Ask something that needs a web search, then show the history record it leaves.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { readFileSync } from "node:fs";

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "ignore"], env: { ...process.env, GENESIS_TEST: "1" } });
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") send({ t: "ask", text: "Search the web: what is the latest stable version of Node.js? One sentence, cite the source.", channel: "text" });
  if (m.t === "tool") console.log("tool:", m.detail);
  if (m.t === "done") {
    const last = readFileSync("data/history.test.jsonl", "utf8").trim().split("\n").pop()!;
    console.log(JSON.stringify(JSON.parse(last), null, 2));
    core.kill();
    process.exit(0);
  }
});
