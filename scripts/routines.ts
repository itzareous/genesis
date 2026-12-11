// Teach by watching (phase 11): a recording (clicks, typing, never passwords, a few screenshots, what was said) becomes
// a draft routine the owner reviews; saving or discarding deletes the recording; routines can then be done on request.
// Run: GENESIS_TEST=1 npx tsx scripts/routines.ts [--live]
//   (no flag)  with a stand-in for the model: describing a recording, drafting, review, deleting, filling in details
//   --live     the real model writes a routine from a realistic recording (an invoice sent from a web app)
import { existsSync, mkdirSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA, TEST } from "../src/config.js";
import { describeRecording, discardRoutine, draftRoutine, findRoutine, keepRoutine, readRoutine, routineTask } from "../src/routines.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/routines.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

// A recording like the app writes, on a made-up day (so the narration comes from a test transcript, not today's).
const day = "2001-02-03";
const startedAt = `${day}T10:00:00.000Z`, endedAt = `${day}T10:02:30.000Z`;
const events = [
  { t: 0, type: "start", app: "Safari" },
  { t: 2.1, type: "click", app: "Safari", window: "Billing — Sign in", role: "text field", name: "Email" },
  { t: 3.5, type: "typed", app: "Safari", field: "Email", text: "owner@example.com" },
  { t: 5.0, type: "click", app: "Safari", window: "Billing — Sign in", role: "secure text field", name: "Password", password_field: true },
  { t: 6.2, type: "typed", app: "Safari", field: "Password", text: "[password: not recorded]" },
  { t: 7.0, type: "key", app: "Safari", keys: "Return" },
  { t: 12.4, type: "click", app: "Safari", window: "Billing — Invoices", role: "button", name: "New invoice", shot: "shot-1.jpg" },
  { t: 15.0, type: "click", app: "Safari", window: "Billing — New invoice", role: "text field", name: "Client" },
  { t: 16.1, type: "typed", app: "Safari", field: "Client", text: "Acme Ltd" },
  { t: 19.0, type: "click", app: "Safari", window: "Billing — New invoice", role: "text field", name: "Amount" },
  { t: 20.0, type: "typed", app: "Safari", field: "Amount", text: "1200" },
  { t: 24.0, type: "click", app: "Safari", window: "Billing — New invoice", role: "button", name: "Send invoice", shot: "shot-2.jpg" },
  { t: 30.0, type: "stop" },
];
const said = [
  { at: `${day}T10:00:13.000Z`, end: `${day}T10:00:15.000Z`, text: "Every month I bill Acme for the retainer.", by: "you" },
  { at: `${day}T10:00:20.000Z`, end: `${day}T10:00:22.000Z`, text: "That's the TV, ignore this.", by: "other" },
];
const recDir = (id: string) => join(DATA, "recordings", id);
function makeRecording(id: string) {
  mkdirSync(recDir(id), { recursive: true });
  writeFileSync(join(recDir(id), "recording.json"), JSON.stringify({ id, startedAt, endedAt, events, shots: 0 }));
  return recDir(id);
}
mkdirSync(join(DATA, "days"), { recursive: true });
writeFileSync(join(DATA, "days", `${day}.jsonl`), said.map((s) => JSON.stringify(s)).join("\n") + "\n");
const made: string[] = [];

try {
  console.log("== describing a recording for the model");
  const text = describeRecording(events as any);
  check("clicks say the app, window and what was clicked", /click button “New invoice”\s+\[Safari · “Billing — Invoices” window\]/.test(text));
  check("a password is only ever “not recorded”", text.includes("[password: not recorded]") && !/hunter|secret/i.test(text));

  console.log("\n== drafting (stand-in model), and the narration it gets");
  let prompt = "";
  const fake = async (p: string) => { prompt = p; return 'Here: {"title":"Send monthly invoice","when":"Each month for a retainer client.","inputs":[{"name":"client","example":"Acme Ltd"},{"name":"amount","example":"1200"}],"steps":["Open Billing in Safari and sign in (ask the owner to sign in if needed).","Click New invoice.","Type {client} in Client and {amount} in Amount.","Click Send invoice."],"apps":["Safari"],"needs":["browser"]}'; };
  const id1 = "rec-test-1";
  makeRecording(id1);
  const r1 = await draftRoutine(recDir(id1), fake);
  made.push(r1.id);
  check("a draft, with what changes each time", r1.status === "draft" && r1.inputs.map((i) => i.name).join() === "client,amount" && r1.recording === id1);
  check("the model heard the owner, not the TV", prompt.includes("Every month I bill Acme") && !prompt.includes("That's the TV"));
  check("the recording is kept while it's a draft", existsSync(recDir(id1)));

  console.log("\n== review: save keeps it and deletes the recording");
  const kept = keepRoutine(r1.id, { title: "Monthly invoice", steps: [...r1.steps, "  "] });
  check("saved with the edits (empty steps dropped)", typeof kept !== "string" && kept.status === "saved" && kept.title === "Monthly invoice" && kept.steps.length === 4);
  check("the recording and its screenshots are gone", !existsSync(recDir(id1)));
  check("found by name", findRoutine("monthly invoice routine")?.id === r1.id);
  const task = routineTask(readRoutine(r1.id)!, { client: "Globex" });
  check("doing it fills in the details and flags what's missing", task.includes("Type Globex in Client") && /Not given: amount/.test(task));

  console.log("\n== discard, failures, and the folder guard");
  const id2 = "rec-test-2";
  makeRecording(id2);
  const r2 = await draftRoutine(recDir(id2), async () => "not json");
  made.push(r2.id);
  check("a reply that isn't a routine: failed, with why", r2.status === "failed" && /JSON/.test(r2.error ?? ""));
  discardRoutine(r2.id);
  check("discard deletes the routine and its recording", !readRoutine(r2.id) && !existsSync(recDir(id2)));
  const outside = await draftRoutine("/etc", fake);
  made.push(outside.id);
  check("a folder outside data/recordings is refused", outside.status === "failed" && /isn't there/.test(outside.error ?? ""));

  if (process.argv.includes("--live")) {
    console.log("\n== live: the real model writes it up");
    const id3 = "rec-test-3";
    makeRecording(id3);
    const r3 = await draftRoutine(recDir(id3));
    made.push(r3.id);
    const all = JSON.stringify(r3);
    check("a draft with steps", r3.status === "draft" && r3.steps.length >= 3, r3.error ?? r3.title);
    check("the client and amount are inputs, not fixed", r3.inputs.some((i) => /client/i.test(i.name)) && r3.inputs.some((i) => /amount/i.test(i.name)), r3.inputs.map((i) => i.name).join(", "));
    check("no password anywhere; it says to ask for the sign-in", !/hunter|\[password/i.test(all) && /sign.?in|log.?in/i.test(r3.steps.join(" ")));
    console.log(`\n  ${r3.title}: ${r3.when}\n${r3.steps.map((s, i) => `  ${i + 1}. ${s}`).join("\n")}`);
  }
} finally {
  for (const id of made) discardRoutine(id);
  rmSync(join(DATA, "days", `${day}.jsonl`), { force: true });
  for (const d of ["rec-test-1", "rec-test-2", "rec-test-3"]) rmSync(recDir(d), { recursive: true, force: true });
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
