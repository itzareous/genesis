// Employees, slice 2: schedules (incl. catch-up after sleep), the one-at-a-time queue, limits and restart recovery.
// Uses throwaway test employees with trivial tasks (no tools), removed at the end.
import { setTimeout as wait } from "node:timers/promises";
import {
  addEmployee, enqueue, latestSlot, listRuns, newRun, onRunUpdate, readRun, recoverRuns, removeEmployee, saveRun, scheduleTick,
} from "../src/employees.js";
import { config } from "../src/config.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const iso = (d: Date | null) => d?.toISOString() ?? "null";

// Pinned to a UTC+1 zone (no daylight saving in late November) so the maths below holds for everyone.
(config as { timezone: string }).timezone = "Africa/Algiers";
console.log("== slot maths (Africa/Algiers, UTC+1)");
const at = (s: string) => new Date(s);
check("daily 08:00 at 08:30 → today 08:00", iso(latestSlot({ kind: "daily", time: "08:00" }, at("2026-11-23T07:30:00Z"), undefined)) === "2026-11-23T07:00:00.000Z");
check("daily 08:00 at 07:30 → yesterday 08:00", iso(latestSlot({ kind: "daily", time: "08:00" }, at("2026-11-23T06:30:00Z"), undefined)) === "2026-11-22T07:00:00.000Z");
check("weekly Monday 09:00, on Sunday → last Monday", iso(latestSlot({ kind: "weekly", days: ["Monday"], time: "09:00" }, at("2026-11-29T10:00:00Z"), undefined)) === "2026-11-23T08:00:00.000Z");
check("every 30 min, 20 min after last → not due", latestSlot({ kind: "every", minutes: 30 }, at("2026-11-23T10:20:00Z"), at("2026-11-23T10:00:00Z")) === null);
check("every 30 min, 31 min after last → due", latestSlot({ kind: "every", minutes: 30 }, at("2026-11-23T10:31:00Z"), at("2026-11-23T10:00:00Z")) !== null);
check("manual → never", latestSlot({ kind: "manual" }, new Date(), undefined) === null);
check("daylight saving: New York 08:00 after the clocks change → 13:00Z", iso(latestSlot({ kind: "daily", time: "08:00" }, at("2026-11-02T14:00:00Z"), undefined, "America/New_York")) === "2026-11-02T13:00:00.000Z");

const trivial = { role: "Test helper.", instructions: "Reply with a one-line status. Use no tools.", capabilities: [] as [] };
const created: string[] = [];
const events: string[] = [];
onRunUpdate((r) => events.push(`${r.employee}:${r.status}`));

try {
  console.log("\n== catch-up after sleep (daily 08:00)");
  const sleeper = addEmployee({ ...trivial, name: "Sleep tester", schedule: { kind: "daily", time: "08:00" } });
  created.push(sleeper.id);
  scheduleTick(at("2026-11-21T08:00:00Z")); // first sighting (09:00 local on the 21st): note it, don't run
  check("new employee doesn't run a past slot", listRuns(sleeper.id).length === 0);
  scheduleTick(at("2026-11-23T20:30:00Z")); // asleep through the 22nd and 23rd 08:00; wakes 21:30 → 23rd's slot is 13.5 h old
  check("slot missed by more than 12 h is skipped", listRuns(sleeper.id).length === 0);
  scheduleTick(at("2026-11-24T09:00:00Z")); // wakes at 10:00 on the 24th: today's 08:00 is 2 h old → runs once
  check("recent missed slot runs once on wake", listRuns(sleeper.id).length === 1);
  scheduleTick(at("2026-11-24T09:05:00Z"));
  check("…and not again for the same slot", listRuns(sleeper.id).length === 1);

  console.log("\n== queue: one run at a time");
  const a = addEmployee({ ...trivial, name: "Queue tester A" });
  const b = addEmployee({ ...trivial, name: "Queue tester B" });
  created.push(a.id, b.id);
  const ra = enqueue(a, "Status?", "test");
  const rb = enqueue(b, "Status?", "test");
  check("second run waits while the first runs", readRun(b.id, rb.id)?.status === "queued");
  for (let i = 0; i < 90 && readRun(b.id, rb.id)?.status !== "done"; i++) await wait(1000);
  const fa = readRun(a.id, ra.id)!, fb = readRun(b.id, rb.id)!;
  check("both finished", fa.status === "done" && fb.status === "done", `${fa.status}/${fb.status}`);
  check("B started after A ended", Date.parse(fb.startedAt!) >= Date.parse(fa.endedAt!), `${fa.endedAt} → ${fb.startedAt}`);
  // the sleeper's catch-up run was queued first; wait for it too
  for (let i = 0; i < 60 && listRuns(sleeper.id)[0]?.status === "queued"; i++) await wait(1000);

  console.log("\n== limits: runs per day");
  const capped = addEmployee({ ...trivial, name: "Limit tester", limits: { runsPerDay: 1 } });
  created.push(capped.id);
  const r1 = enqueue(capped, "Status?", "test");
  for (let i = 0; i < 60 && !["done", "failed"].includes(readRun(capped.id, r1.id)!.status); i++) await wait(1000);
  const r2 = enqueue(capped, "Status?", "test");
  await wait(1500);
  const f2 = readRun(capped.id, r2.id)!;
  check("second run of the day is refused", f2.status === "over_budget", `${f2.status}: ${f2.summary}`);

  console.log("\n== restart recovery");
  const crashed = { ...newRun(capped, "Status?", "test"), status: "running" as const, startedAt: new Date().toISOString() };
  saveRun(crashed);
  const waiting = addEmployee({ ...trivial, name: "Recovery tester" });
  created.push(waiting.id);
  const left = newRun(waiting, "Status?", "test");
  saveRun(left);
  recoverRuns();
  check("a run cut off by a restart is marked interrupted", readRun(capped.id, crashed.id)?.status === "interrupted");
  for (let i = 0; i < 60 && readRun(waiting.id, left.id)?.status !== "done"; i++) await wait(1000);
  check("a run left in the queue runs after restart", readRun(waiting.id, left.id)?.status === "done");

  const usd = listRuns(undefined, 100).filter((r) => created.includes(r.employeeId)).reduce((s, r) => s + (r.costUsd ?? 0), 0);
  console.log(`\nevents: ${events.join(", ")}\nusage of these test runs: $${usd.toFixed(4)} (as the SDK measures it)`);
} finally {
  for (const id of created) removeEmployee(id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
