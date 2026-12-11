// Item 3: a fresh conversation (after a quiet spell, and each new day) that keeps what matters via a carry-over note.
// Uses the test engine's own history (data/history.test.jsonl), seeded with last night's exchanges.
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { randomUUID } from "node:crypto";
import { config, DATA } from "../src/config.js";

const HISTORY = join(DATA, "history.test.jsonl");
const NOTE = join(DATA, "carryover.test.json");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const ago = (h: number) => new Date(Date.now() - h * 3_600_000).toISOString();
const turn = (hoursAgo: number, prompt: string, reply: string) =>
  JSON.stringify({ id: randomUUID(), at: ago(hoursAgo), kind: "chat", channel: "voice", prompt, reply, tools: [], references: [], secs: 2, ok: true });
const seed = (latestHoursAgo: number) => {
  const base = latestHoursAgo;
  writeFileSync(HISTORY, [
    turn(base + 2, "I'm stuck on the maps server's DNS. The Namecheap records keep failing.", "Annoying. Want me to look at the records with you tomorrow morning?"),
    turn(base + 1.9, "Yes, let's look at it tomorrow morning.", "Done, first thing tomorrow."),
    turn(base + 1, "Remind me tomorrow to call Sam about the pricing deck.", "I'll remind you tomorrow at 10."),
    turn(base, "What's 2 plus 2?", "Four."),
  ].join("\n") + "\n");
};
const yesterday = new Intl.DateTimeFormat("en-CA", { timeZone: config.timezone }).format(new Date(Date.now() - 86_400_000));

async function run(label: string, env: Record<string, string>, waitFor: RegExp) {
  console.log(`\n== ${label}`);
  rmSync(NOTE, { force: true });
  const core = spawn("node", ["--import", "tsx", "src/core.ts"], { stdio: ["pipe", "pipe", "pipe"], env: { ...process.env, GENESIS_TEST: "1", GENESIS_PRESENCE: "here", ...env } });
  let log = "", reply = "", done = false;
  createInterface({ input: core.stderr }).on("line", (l) => (log += l + "\n"));
  createInterface({ input: core.stdout }).on("line", (l) => {
    const m = JSON.parse(l);
    if (m.t === "delta") reply += m.text;
    if (m.t === "done" && reply) done = true;
  });
  for (let i = 0; i < 90 && !(waitFor.test(log) && existsSync(NOTE)); i++) await wait(1000);
  await wait(3000);
  const note = existsSync(NOTE) ? JSON.parse(readFileSync(NOTE, "utf8")).text : "";
  console.log(`  carry-over note:\n${note.split("\n").map((l: string) => "    " + l).join("\n")}`);
  check("the note keeps the promises and the open thread", /sam\b/i.test(note) && /dns|maps|namecheap/i.test(note));
  check("…and drops the small talk", !/2 plus 2|four/i.test(note));
  console.log("  > Did I ask you to follow up on anything?");
  core.stdin.write(JSON.stringify({ t: "ask", text: "Did I ask you to follow up on anything?", channel: "text" }) + "\n");
  for (let i = 0; i < 120 && !done; i++) await wait(500);
  console.log(`    Genesis: ${reply.trim().replace(/\s+/g, " ")}`);
  check("the new conversation knows", /sam\b/i.test(reply) && /dns|maps|namecheap|records/i.test(reply));
  core.kill();
}

const saved = existsSync(HISTORY) ? readFileSync(HISTORY, "utf8") : null;
try {
  seed(5); // last spoke 5 hours ago
  await run("back after a quiet spell (restart)", {}, /./);
  seed(1); // last spoke an hour ago, conversation started yesterday
  await run("a new day while running", { GENESIS_SESSION_DAY: yesterday, GENESIS_FRESH_HOUR: "0" }, /fresh conversation \(new day\)/);
} finally {
  if (saved === null) rmSync(HISTORY, { force: true });
  else writeFileSync(HISTORY, saved);
  rmSync(NOTE, { force: true });
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
