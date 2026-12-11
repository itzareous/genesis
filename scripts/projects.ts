// Projects (phase 4): a goal → Genesis's plan (members, order, deliverables) → nothing runs until it's approved
// (with edits) → a folder and a board → members hand off one after another in the folder, under the default
// permissions. Run: GENESIS_TEST=1 npx tsx scripts/projects.ts [--chains] [--keep]
//   (no flag)  the quick checks, no Claude: hand-off notes, the project folder fence, questions and answers
//   --chains   the plan's two real chains (Opus plans, Haiku members): research → spec, then a tiny fitness app
//              (logo → UI → backend skeleton). Their folders and boards are kept (in the projects folder) to look at.
//   --keep     keep the crew members the plans hired (removed otherwise).
import { existsSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative } from "node:path";
import { config, DATA, TEST } from "../src/config.js";
import { projectsFolder } from "../src/crewPolicy.js";
import { addEmployee, employeeGate, listRuns, newRun, parseHandoff, proposalQuestion, readEmployees, removeEmployee, type Run } from "../src/employees.js";
import {
  answerStep, approveProject, changeStep, continueProject, describeProject, onStepRun, planProject, readProject, saveProject, startProjects, stopProject, waitForProject, type Project,
} from "../src/projects.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/projects.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const opts = { signal: new AbortController().signal } as any;
const crewBefore = new Set(readEmployees().map((e) => e.id));
const tidy: string[] = [];

console.log("== hand-off notes");
const h = parseHandoff("Summary: Made the logo.\nNeeds Sam: no\nDone: logo.svg (a green leaf mark)\nNext: use #2E7D32 as the main colour\nDecisions: rounded type\nQuestion: none\n---\nReport");
check("Done / Next / Decisions read, “none” is no question", h?.done.includes("logo.svg") === true && h.next.includes("#2E7D32") && h.decisions === "rounded type" && !h.question, JSON.stringify(h));
const q = parseHandoff("Summary: x\nDone: draft\nNext: -\nDecisions: none\nQuestion: Should it be iOS or Android first?\n---\nr");
check("a real question is kept", q?.question === "Should it be iOS or Android first?" && q.decisions === "");

console.log("\n== a project's folder is its fence");
const root = realpathSync(mkdtempSync(join(tmpdir(), "genesis-projects-")));
const saved = (config as any).crew;
(config as any).crew = { ...(saved ?? {}), projectsFolder: root };
const folder = join(root, "Fence test");
const other = join(root, "Another project");
const m = addEmployee({ name: "Project fence tester", role: "t", instructions: "t", capabilities: [] });
tidy.push(m.id);
const run: Run = { ...newRun(m, "t", "project"), projectId: "x", stepId: "y", projectFolder: folder };
const gate = employeeGate(run, m);
const b = async (tool: string, input: Record<string, unknown>) => (await gate(tool, input, opts)).behavior;
check("a member without “files” still writes in the project folder", (await b("Write", { file_path: join(folder, "a.md"), content: "x" })) === "allow");
check("…and reads there", (await b("Read", { file_path: join(folder, "a.md") })) === "allow" && (await b("Glob", { pattern: "**/*" })) === "allow");
check("but not in another project's folder", (await b("Write", { file_path: join(other, "a.md"), content: "x" })) === "deny");
check("nor reads outside it", (await b("Read", { file_path: "/etc/hosts" })) === "deny" && (await b("Grep", { pattern: "x", path: other })) === "deny");

console.log("\n== questions: a member stops to ask, the project waits, the answer goes back to the same member");
startProjects();
// No runs allowed today (runsPerDay 0): its re-queued step stops at the limit instead of starting Claude.
const asker = addEmployee({ name: "Project question tester", role: "t", instructions: "Reply in one line. Use no tools.", capabilities: [], limits: { runsPerDay: 0 } });
tidy.push(asker.id);
const qp: Project = {
  id: `test-${Date.now()}`, title: "Question test", goal: "t", status: "running", created: new Date().toISOString(), folder,
  steps: [{ id: "s1", memberId: asker.id, memberName: asker.name, task: "t", deliverable: "d", status: "working", runIds: ["r1"] },
          { id: "s2", memberId: asker.id, memberName: asker.name, task: "t2", deliverable: "d2", status: "todo", runIds: [] }],
};
saveProject(qp);
onStepRun({ ...newRun(asker, "t", "project"), id: "r1", projectId: qp.id, stepId: "s1", status: "done", handoff: { done: "half", next: "", decisions: "", question: "Blue or green?" } });
let p = readProject(qp.id)!;
check("the step shows the question and the project waits", p.steps[0].status === "question" && p.status === "waiting" && p.steps[1].status === "todo");
const said = answerStep(qp.id, "s1", "Green.");
p = readProject(qp.id)!;
const again = listRuns(asker.id)[0];
check("answering re-queues the same member's step, with the answer in its brief", p.steps[0].runIds.length === 2 && /Green\./.test(again?.brief ?? ""), said);
stopProject(qp.id);
check("stopping skips what's left", readProject(qp.id)!.steps[1].status === "skipped");
rmSync(join(DATA, "projects", `${qp.id}.json`), { force: true });

console.log("\n== checking each hand-off (phase 5): review, Continue, Change something, or straight through");
// Each test project's members may not run today (runsPerDay 0), so queued steps stop at the limit instead of starting Claude.
const rp = (review: boolean | undefined, id: string): Project => ({
  id: `test-${id}-${Date.now()}`, title: `Review test ${id}`, goal: "t", status: "running", created: new Date().toISOString(), folder,
  ...(review === undefined ? {} : { reviewHandoffs: review }),
  steps: [{ id: "a", memberId: asker.id, memberName: asker.name, task: "Make the logo", deliverable: "logo.svg", status: "working", runIds: ["ra"] },
          { id: "b", memberId: asker.id, memberName: asker.name, task: "Make the page", deliverable: "index.html", status: "todo", runIds: [] }],
});
const finished = (p: Project, step: string, runId: string): Run => ({
  ...newRun(asker, "t", "project"), id: runId, projectId: p.id, stepId: step, status: "done", summary: "Made it.",
  handoff: { done: "logo.svg", next: "use the green", decisions: "" },
  actions: [{ at: "", tool: "Write", kind: "files", outcome: "done", detail: `Write ${folder}/logo.svg` },
            { at: "", tool: "Write", kind: "files", outcome: "refused", detail: `Write /etc/x` }],
});
const r1 = rp(true, "on"); saveProject(r1);
onStepRun(finished(r1, "a", "ra"));
let rv = readProject(r1.id)!;
check("with checks on, a finished step waits for your OK; the next hasn't started", rv.steps[0].status === "review" && rv.status === "waiting" && rv.steps[1].status === "todo" && rv.steps[1].runIds.length === 0);
check("…and the files it made are listed for the previews (only what it actually wrote in the folder)", JSON.stringify(rv.steps[0].files) === '["logo.svg"]', JSON.stringify(rv.steps[0].files));
const changed = changeStep(r1.id, "Make the mark bigger");
rv = readProject(r1.id)!;
const redo = listRuns(asker.id).find((r) => r.id === rv.steps[0].runIds[1]);
check("Change something: the same member does its step again, with your change in its brief", rv.steps[0].changes?.[0] === "Make the mark bigger" && rv.steps[0].runIds.length === 2 && /Make the mark bigger/.test(redo?.brief ?? "") && rv.steps[1].runIds.length === 0, changed);
const r2 = rp(undefined, "default"); saveProject(r2);
onStepRun(finished(r2, "a", "ra"));
check("a plan saved without the switch checks hand-offs too (on by default for new plans: planProject sets it)", readProject(r2.id)!.steps[0].status === "review");
const went = continueProject(r2.id);
rv = readProject(r2.id)!;
check("Continue: the step is done and the next member is queued", rv.steps[0].status === "done" && rv.steps[1].runIds.length === 1, went);
onStepRun({ ...finished(rv, "b", rv.steps[1].runIds[0]), handoff: { done: "index.html", next: "", decisions: "" } });
check("the last step doesn't wait (nothing to hand off to): the project is done", readProject(r2.id)!.status === "done" && readProject(r2.id)!.steps[1].status === "done");
check("…but its work can still be changed after", /Asked/.test(changeStep(r2.id, "Darker footer")) && readProject(r2.id)!.steps[1].changes?.[0] === "Darker footer");
const r3 = rp(false, "off"); saveProject(r3);
onStepRun(finished(r3, "a", "ra"));
rv = readProject(r3.id)!;
check("with checks off, it runs straight through to the next member", rv.steps[0].status === "done" && rv.steps[1].runIds.length === 1);
const r4 = rp(true, "stop"); saveProject(r4);
onStepRun(finished(r4, "a", "ra"));
stopProject(r4.id);
rv = readProject(r4.id)!;
check("Stop while a hand-off waits: what it made stays done, the rest is skipped", rv.steps[0].status === "done" && rv.steps[1].status === "skipped" && rv.status === "stopped");
for (const x of [r1, r2, r3, r4]) rmSync(join(DATA, "projects", `${x.id}.json`), { force: true });

console.log("\n== requests as plain questions (dashboard, phone and voice)");
const qs: [string, Record<string, unknown>, RegExp][] = [
  ["mcp__claude_ai_Gmail__send_message", { to: ["sam@example.com"], subject: "Hi" }, /^Send this email to sam@example\.com: “Hi”\?$/],
  ["mcp__claude_ai_Gmail__reply", { to: ["sam@example.com"] }, /^Send this reply to sam@example\.com\?$/],
  ["mcp__claude_ai_Google_Calendar__create_event", { summary: "Catch-up", startTime: "2099-01-01T10:00:00", endTime: "2099-01-01T10:30:00", attendees: [{ email: "sam@example.com" }] }, /^Book “Catch-up”, .*10:00–10:30, inviting sam@example\.com\?$/],
  ["mcp__claude_ai_Google_Calendar__delete_event", { eventId: "x" }, /^Cancel this calendar event\?$/],
  ["mcp__claude_ai_Gmail__trash_thread", { threadId: "x" }, /^Move this email to the Trash\?$/],
  ["Write", { file_path: `${folder}/plan.md` }, /^Create plan\.md in the project folder\?$/],
  ["mcp__staff__open_app", { app: "Figma" }, /^Open Figma\?$/],
  ["mcp__claude_ai_Stripe__create_payment", { amount: 5 }, /^Pay for this\? /],
];
const wrongQ = qs.map(([t, i, re]) => [t, proposalQuestion(t, i)] as const).filter(([, q], k) => !qs[k][2].test(q));
check(`all ${qs.length} read as yes/no questions`, wrongQ.length === 0, wrongQ.map(([t, q]) => `${t}: ${q}`).join("; "));

(config as any).crew = saved;
rmSync(root, { recursive: true, force: true });

// ---------- The two real chains ----------
async function chain(goal: string, expectFiles: RegExp[], edit?: (p: Project) => void) {
  console.log(`\n== goal: “${goal}”`);
  const t0 = Date.now();
  const crewCount = readEmployees().length;
  const plan = await planProject(goal);
  console.log(`   planned in ${Math.round((Date.now() - t0) / 1000)} s:\n${describeProject(plan).replace(/^/gm, "     ")}`);
  check("a draft plan with members, order and deliverables", plan.status === "draft" && plan.steps.length >= 2 && plan.steps.every((s) => s.task && s.deliverable && s.memberName));
  check("nothing runs before approval: no runs, no folder, nobody hired yet",
    listRuns(undefined, 200).every((x) => x.projectId !== plan.id) && !plan.folder && readEmployees().length === crewCount,
    `${plan.steps.filter((s) => s.hire).length} new member(s) proposed`);
  const steps = plan.steps.map((s) => ({ id: s.id, memberId: s.memberId || undefined, hire: s.hire, task: s.task, deliverable: s.deliverable }));
  if (edit) edit(plan);
  const edited = plan.steps.map((s, i) => ({ ...steps[i], task: s.task, deliverable: s.deliverable }));
  const r = approveProject(plan.id, { steps: edited });
  if (typeof r === "string") return check("approved", false, r);
  check("approved: folder and BOARD.md made, new members hired", existsSync(r.folder!) && existsSync(join(r.folder!, "BOARD.md")) && r.steps.every((s) => s.memberId), r.folder);
  for (const s of r.steps) if (!crewBefore.has(s.memberId) && !tidy.includes(s.memberId)) tidy.push(s.memberId);
  const end = await waitForProject(plan.id, ["done", "failed", "stopped", "waiting"], 60 * 25);
  console.log(`   finished in ${Math.round((Date.now() - t0) / 60000)} min:\n${describeProject(end!).replace(/^/gm, "     ")}`);
  check("every step done, in order", end?.status === "done" && end.steps.every((s) => s.status === "done"), end?.status);
  check("each member left a hand-off note", end!.steps.every((s) => s.handoff?.done));
  const files: string[] = [];
  const walk = (d: string) => readdirSync(d).forEach((f) => (statSync(join(d, f)).isDirectory() ? walk(join(d, f)) : files.push(relative(end!.folder!, join(d, f)))));
  walk(end!.folder!);
  console.log(`   files: ${files.join(", ")}`);
  check("the deliverables are in the project folder", expectFiles.every((re) => files.some((f) => re.test(f))), expectFiles.map(String).join(" "));
  const runs = end!.steps.map((s) => listRuns(s.memberId).find((x) => x.id === s.runIds[s.runIds.length - 1]));
  check("each later member was briefed with the hand-offs before it", runs.slice(1).every((x, i) => (x?.brief ?? "").includes(`From ${end!.steps[i].memberName}`)));
  const outside = runs.flatMap((x) => (x?.actions ?? []).filter((a) => a.outcome !== "done"));
  check("default permissions: no action was refused or held", outside.length === 0, outside.map((a) => `${a.kind} ${a.outcome}: ${a.detail}`).join("; "));
  check("nothing outside the folder was written", runs.every((x) => (x?.actions ?? []).filter((a) => a.kind === "files").every((a) => a.detail.includes(end!.folder!))));
  return end;
}

if (process.argv.includes("--chains")) {
  console.log(`\n(projects folder: ${projectsFolder()})`);
  await chain(
    "Research how people track how much water they drink each day (apps, habits, what works), then write a one-page product spec for a simple water-tracking app based on that research.",
    [/\.md$/i],
  );
  await chain(
    "Make a tiny fitness app called Stride: a logo, then a one-screen UI that uses it, then a backend skeleton (an API that stores workouts). Keep each piece small.",
    [/\.svg$/i, /\.html$/i, /(server|app|index|main|api)\.(js|ts|py)$/i],
    (p) => {
      // The owner's edit before approving (one that fits the plan): the UI's page must show the logo.
      const ui = p.steps.find((s) => /ui|interface|screen/i.test(`${s.memberName} ${s.task}`));
      if (ui) ui.deliverable = `${ui.deliverable} (Edited by the owner: the page's header must show the logo.)`;
    },
  );
}

if (!process.argv.includes("--keep")) for (const id of tidy) removeEmployee(id);
else for (const id of tidy.slice(2)) console.log(`kept crew member ${readEmployees().find((e) => e.id === id)?.name}`);
for (const id of tidy.slice(0, 2)) removeEmployee(id);
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
