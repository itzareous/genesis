// Weekly review end to end: a test engine with the review forced due. It writes the week up, sends it to Telegram
// (if paired) and, if you're at the Mac, says the gist. Run it, then check Telegram.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA, paths } from "../src/config.js";

const HISTORY = join(DATA, "history.test.jsonl"); // the test engine records here

const PROACTIVE = join(DATA, "proactive.test.json"); // the test engine's own
const state = existsSync(PROACTIVE) ? JSON.parse(readFileSync(PROACTIVE, "utf8")) : {};
const before = state.lastReview;
delete state.lastReview; // let today's test run even if one already ran
writeFileSync(PROACTIVE, JSON.stringify(state, null, 2));

const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_REVIEW_NOW: "1" } });
let reply = "";
const stop = (why: string) => {
  console.log(why);
  core.kill();
  const s = JSON.parse(readFileSync(PROACTIVE, "utf8"));
  console.log(`lastReview: ${before ?? "(none)"} → ${s.lastReview}`);
  process.exit(0);
};
createInterface({ input: core.stderr }).on("line", (l) => /review|telegram/i.test(l) && console.log("  [engine]", l));
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "heard") reply = "";
  if (m.t === "delta") reply += m.text;
  if (m.t === "done" && reply.trim()) console.log("  Genesis:", reply.trim().replace(/\s+/g, " "));
});
const start = Date.now();
setInterval(() => {
  if (!existsSync(HISTORY)) return;
  const last = readFileSync(HISTORY, "utf8").trim().split("\n").pop()!;
  const entry = JSON.parse(last);
  if (entry.prompt === "Weekly review" && Date.parse(entry.at) > start) stop(`recorded in history (${entry.secs}s)`);
}, 3000);
setTimeout(() => stop("(timed out after 4 min; away from the Mac means Telegram only, no speech)"), 240_000);
