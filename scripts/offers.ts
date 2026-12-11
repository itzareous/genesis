// Proactive crew (phase 12): once a day the crew looks for dropped threads (things the owner said they'd do, emails
// waiting on a reply, stalled crew work, meeting follow-ups) and offers to pick them up. Nothing runs until yes.
// Run: GENESIS_TEST=1 npx tsx scripts/offers.ts [--live]
//   (no flag)  with a stand-in for the model: what's offered and to whom, never twice, at most 3, yes / not now / no
//   --live     the real model looks at the real last week (Gmail and calendar read only) and says what it would offer;
//              data/offers.json is put back as it was afterwards, so nothing shows on the Crew page
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA, TEST } from "../src/config.js";
import { addEmployee, findRun, newRun, removeEmployee, saveRun } from "../src/employees.js";
import { saveProject, type Project } from "../src/projects.js";
import { acceptOffer, dismissOffer, MAX_OPEN, offersDue, offersLine, openOffers, scanForOffers, snoozeOffer, stalledWork } from "../src/offers.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/offers.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const FILE = join(DATA, "offers.json");
const backup = existsSync(FILE) ? readFileSync(FILE, "utf8") : null;
rmSync(FILE, { force: true });
const writer = addEmployee({ name: "Offer writer", role: "Drafts things", instructions: "x", capabilities: ["make"], model: "claude-haiku-5-5", limits: { runsPerDay: 0 } } as any);
const reader = addEmployee({ name: "Offer mail reader", role: "Reads email", instructions: "x", capabilities: ["gmail"], model: "claude-haiku-5-5", limits: { runsPerDay: 0 } } as any);
const projectId = `test-offers-${Date.now()}`;
const old = new Date(Date.now() - 3 * 86_400_000).toISOString();
let pendingRun = "";

try {
  console.log("== the crew's own stalled work, found without a model");
  const p: Project = { id: projectId, title: "Offer test project", goal: "g", status: "waiting", created: old, approvedAt: old,
    steps: [{ id: "s1", memberId: writer.id, memberName: writer.name, task: "t", deliverable: "d", status: "review", runIds: [] }] };
  saveProject(p);
  const r = { ...newRun(writer, "t", "dashboard"), status: "needs_approval" as const, endedAt: old,
    proposals: [{ id: "p1", tool: "mcp__claude_ai_Gmail__send_message", input: {}, detail: "Send the draft to sam@example.com", status: "pending" as const }] };
  saveRun(r);
  pendingRun = r.id;
  const stalled = stalledWork();
  check("a project waiting 3 days on your review", stalled.some((s) => /Offer test project” has waited 3 days.*check the hand-off/.test(s)), stalled.join(" | "));
  check("a request waiting 3 days for a yes", stalled.some((s) => /waited 3 days for a yes: Send the draft/.test(s)));

  console.log("\n== what's offered, and to whom (stand-in model)");
  let context = "";
  let tools: string[] = [];
  const reply = (offers: object[]) => async (_p: string, c: string, t: string[]) => { context = c; tools = t; return JSON.stringify({ offers }); };
  const o = (member: string, key: string, source = "said") => ({ member, thread: `Thread ${key} was dropped on Monday.`, offer: `Shall I pick up ${key}?`, task: `Pick up ${key} and report back.`, source, key });
  let added = await scanForOffers(reply([o(writer.id, "a"), o("nobody", "ghost"), o(writer.id, "mail", "email"), o(reader.id, "reply-sam", "email")]));
  check("only real members, and email only to one that can read it", added.map((x) => x.key).join() === "a,reply-sam", added.map((x) => x.key).join());
  check("the model saw the crew, the stalled work and the summaries; Gmail and calendar read only", context.includes("Offer writer") && context.includes("Offer test project") && tools.every((t) => /search_threads|get_thread|list_events/.test(t)) && tools.length > 0, tools.join(","));
  check("offersDue: once a day", !offersDue());
  added = await scanForOffers(reply([o(writer.id, "a"), o(writer.id, "b"), o(writer.id, "c"), o(writer.id, "d")]));
  check("never the same thread twice, never more than 3 open", added.map((x) => x.key).join() === "b" && openOffers().length === MAX_OPEN, `${added.map((x) => x.key)} · open ${openOffers().length}`);
  check("the morning line is one short clause", /crew offers: 3 waiting/.test(offersLine()));

  console.log("\n== yes, not now, no");
  const [first, second, third] = openOffers();
  const said = acceptOffer(first.id);
  const accepted = JSON.parse(readFileSync(FILE, "utf8")).find((x: any) => x.id === first.id);
  check("yes: the member starts on it, as an ordinary task", accepted.status === "accepted" && !!findRun(accepted.runId) && findRun(accepted.runId)!.task === first.task, said);
  snoozeOffer(second.id);
  check("not now: gone for now", !openOffers().some((x) => x.id === second.id));
  check("…and back after 3 days", openOffers(Date.now() + 3 * 86_400_000 + 1000).some((x) => x.id === second.id));
  dismissOffer(third.id);
  added = await scanForOffers(reply([o(writer.id, third.key), o(writer.id, "e")]));
  check("no: never offered again", !added.some((x) => x.key === third.key) && added.some((x) => x.key === "e"));

  if (process.argv.includes("--live")) {
    console.log("\n== live: the real last week (read only)");
    rmSync(FILE, { force: true });
    const real = await scanForOffers();
    check("it came back with at most 3, each for a real member", real.length <= MAX_OPEN && real.every((x) => x.memberId && x.task.length > 10), `${real.length} offers`);
    for (const x of real) console.log(`\n  ${x.memberName} (${x.source}): ${x.thread}\n    → ${x.offer}\n    task: ${x.task.slice(0, 220)}`);
  }
} finally {
  if (backup === null) rmSync(FILE, { force: true });
  else writeFileSync(FILE, backup);
  for (const e of [writer, reader]) removeEmployee(e.id);
  rmSync(join(DATA, "projects", `${projectId}.json`), { force: true });
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
