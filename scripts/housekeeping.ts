// Item 6: temp files are swept, history is read from its tail, and run listings stay cheap.
import { readFileSync, utimesSync, writeFileSync, existsSync, mkdtempSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { paths } from "../src/config.js";
import { recentHistory } from "../src/recent.js";
import { sweep, tailLines } from "../src/util.js";
import { addEmployee, listRuns, newRun, removeEmployee, saveRun, usageToday } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

const dir = mkdtempSync(join(tmpdir(), "genesis-sweep-"));
for (const n of ["tts-old.wav", "tts-new.wav", "tg-voice-old.ogg", "keep-me.json"]) writeFileSync(join(dir, n), "x");
const hourAgo = new Date(Date.now() - 3_600_000);
for (const n of ["tts-old.wav", "tg-voice-old.ogg", "keep-me.json"]) utimesSync(join(dir, n), hourAgo, hourAgo);
const removed = sweep(dir, ["tts-", "tg-voice-", "tg-reply-"]);
check("old clips swept; new ones and other files kept", removed === 2 && existsSync(join(dir, "tts-new.wav")) && existsSync(join(dir, "keep-me.json")) && !existsSync(join(dir, "tts-old.wav")));

const all = readFileSync(paths.history, "utf8").trim().split("\n");
check("history tail = the end of the whole file", JSON.stringify(tailLines(paths.history).slice(-50)) === JSON.stringify(all.slice(-50)));
check("a small tail drops the half-cut first line", tailLines(paths.history, 2000).every((l) => l.startsWith("{")));
check("recent history unchanged", recentHistory(5).map((t) => t.at).join() === all.slice(-5).map((l) => JSON.parse(l).at).join());

const e = addEmployee({ name: "Listing tester", role: "t", instructions: "", capabilities: [] });
try {
  const stamp = (daysAgo: number, i: number) => {
    const r = newRun(e, `run ${daysAgo}/${i}`, "test");
    const d = new Date(Date.now() - daysAgo * 86_400_000);
    const p = (n: number) => String(n).padStart(2, "0");
    r.id = `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-12000${i}-t${daysAgo}${i}`;
    r.queuedAt = r.startedAt = r.endedAt = d.toISOString();
    r.status = "done";
    saveRun(r);
  };
  for (const days of [0, 0, 3, 9]) stamp(days, days * 10 + Math.round(Math.random() * 9));
  const before = usageToday().byEmployee[e.id];
  check("newest first, limited", listRuns(e.id, 2).length === 2 && listRuns(e.id, 2)[0].queuedAt >= listRuns(e.id, 2)[1].queuedAt);
  check("today's usage counts only today's runs", before === 2, String(before));
} finally {
  removeEmployee(e.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
