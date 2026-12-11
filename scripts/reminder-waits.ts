// A reminder that comes due while you're talking to Genesis waits until you've finished (and Genesis leaves a moment
// for your reply after it speaks). Run: GENESIS_TEST=1 npx tsx scripts/reminder-waits.ts
// Uses the test data (reminders.test.json); nothing is spoken (no app), no Claude requests.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { TEST } from "../src/config.js";
import { readReminders, writeReminders } from "../src/tools/reminders.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/reminder-waits.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const saved = readReminders();
writeReminders([...saved.filter((r) => !r.done), { id: "waits-test", at: new Date(Date.now() - 1000).toISOString(), text: "stretch" }]);

const core = spawn("node", ["--import", "tsx", "src/core.ts"], {
  stdio: ["pipe", "pipe", "ignore"],
  env: { ...process.env, GENESIS_TEST: "1", GENESIS_IDLE_SECONDS: "0", GENESIS_PROACTIVE_MS: "1000" },
});
const send = (m: object) => core.stdin.write(JSON.stringify(m) + "\n");
const t0 = Date.now();
let spokeAt = 0;
let stoppedTalkingAt = 0;
createInterface({ input: core.stdout }).on("line", (l) => {
  const m = JSON.parse(l);
  if (m.t === "ready") {
    send({ t: "attending", on: true }); // you started talking to Genesis
    setTimeout(() => {
      stoppedTalkingAt = Date.now();
      send({ t: "attending", on: false }); // …and finished 8 s later
    }, 8000);
  }
  if (m.t === "heard" && m.text === "Reminder" && !spokeAt) spokeAt = Date.now();
});
const done = () => {
  check("the reminder didn't cut in while you were talking", spokeAt === 0 || spokeAt >= stoppedTalkingAt,
    spokeAt ? `spoke ${((spokeAt - t0) / 1000).toFixed(1)} s in` : "never spoke");
  check("…and came once you'd finished", spokeAt > 0 && spokeAt - stoppedTalkingAt < 4000,
    spokeAt ? `${((spokeAt - stoppedTalkingAt) / 1000).toFixed(1)} s after` : "never");
  core.kill();
  writeReminders(saved);
  console.log(failures ? `\n${failures} FAILED` : "\nall passed");
  process.exit(failures ? 1 : 0);
};
setTimeout(done, 16_000);
