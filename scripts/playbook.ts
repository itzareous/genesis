// Learning (phase 8): each crew member's "how you like it" playbook, learned from the owner's feedback (a change on a
// hand-off, why they declined something, telling Genesis) or written by them, and given to the member on every run.
// Run: GENESIS_TEST=1 npx tsx scripts/playbook.ts [--live]
//   (no flag)  quick checks with a stand-in for the model: storage, limits, Undo, the member's instructions, declines
//   --live     the real model judging real feedback: one-off fixes teach nothing; lasting preferences become rules
//   --projects the plan's check, with a real member (Haiku) and real projects: a lasting preference given as a change
//              on project A is applied, unprompted, on project B. Folders are made in a temporary projects folder.
import { mkdtempSync, readdirSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { config, DATA, TEST } from "../src/config.js";
import { approveProject, changeStep, readProject, saveProject, startProjects, waitForProject, type Project } from "../src/projects.js";
import { addEmployee, decideProposal, newRun, removeEmployee, saveRun, systemPrompt, findRun } from "../src/employees.js";
import { addRule, editRule, learn, MAX_RULES, onLesson, playbookText, readPlaybook, removeRules, teach, type Lesson } from "../src/playbook.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/playbook.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const member = addEmployee({ name: "Playbook tester", role: "Logo designer: makes logos as SVG files", instructions: "Make logos.", capabilities: [] });
const fake = (reply: object) => async () => JSON.stringify(reply);

try {
  console.log("== the owner's own rules");
  const a = addRule(member.id, "  Use   two colours at most. ");
  check("added, tidied, marked as theirs", readPlaybook(member.id)[0]?.text === "Use two colours at most." && a?.source === "edited");
  check("rewriting one keeps it theirs", editRule(member.id, a!.id, "Use three colours at most.") && readPlaybook(member.id)[0].text === "Use three colours at most.");
  check("an empty rule isn't saved", addRule(member.id, "   ") === undefined && readPlaybook(member.id).length === 1);

  console.log("\n== learning (stand-in model)");
  let l = await learn(member, "change", "make the leaf rounder", "logo", "Leaf", { ask: fake({ add: [], replace: [] }) });
  check("nothing to learn: nothing added", l.added.length === 0 && readPlaybook(member.id).length === 1);
  l = await learn(member, "change", "always give me a dark-background version too", "logo", "Leaf Tea Shop", { ask: fake({ add: ["Always include a version for dark backgrounds."], replace: [] }) });
  const dark = readPlaybook(member.id).find((r) => r.text.startsWith("Always include"));
  check("a lasting preference is kept, with where it came from", !!dark && dark.source === "change" && dark.from === "Leaf Tea Shop");
  l = await learn(member, "told", "dark version always", "", undefined, { ask: fake({ add: ["always include a version for dark backgrounds."], replace: [] }) });
  check("the same rule isn't added twice", l.added.length === 0 && readPlaybook(member.id).length === 2);
  l = await learn(member, "told", "only ever one colour now", "", undefined, { ask: fake({ add: [], replace: [{ n: 1, text: "Use one colour only." }] }) });
  check("a newer preference replaces the one it contradicts", readPlaybook(member.id)[0].text === "Use one colour only." && l.replaced[0]?.text === "Use three colours at most.");
  removeRules(member.id, l.added.map((r) => r.id), l.replaced);
  check("Undo removes it and brings back what it replaced", readPlaybook(member.id).some((r) => r.text === "Use three colours at most.") && !readPlaybook(member.id).some((r) => r.text === "Use one colour only."));
  l = await learn(member, "told", "x", "", undefined, { apply: false, ask: fake({ add: ["Never use gradients."], replace: [] }) });
  check("apply: false only reports", l.added.length === 1 && !readPlaybook(member.id).some((r) => r.text === "Never use gradients."));
  l = await learn(member, "change", "x", "", undefined, { ask: async () => "Sure! ```json\n{\"add\": [\"Name files after the brand.\", \"Add a PNG.\", \"Third one.\"]}\n```" });
  check("JSON inside a sentence or code fence is read; at most 2 rules at a time", l.added.length === 2);

  console.log("\n== limits");
  for (let i = 0; i < MAX_RULES + 3; i++) await learn(member, "change", "x", "", undefined, { ask: fake({ add: [`Learned rule ${i}.`], replace: [] }) });
  const rules = readPlaybook(member.id);
  check(`never more than ${MAX_RULES}`, rules.length === MAX_RULES, `${rules.length}`);
  check("the oldest learned go first; the owner's own rule stays", rules.some((r) => r.source === "edited") && !rules.some((r) => r.text === "Always include a version for dark backgrounds.") && rules.some((r) => r.text === `Learned rule ${MAX_RULES + 2}.`));

  console.log("\n== the member's instructions");
  const prompt = systemPrompt(member);
  check("the playbook is in them, above its own notes", prompt.includes(`How ${config.owner} likes your work`) && prompt.indexOf("likes your work") < prompt.indexOf("Your notes from earlier runs"));
  removeRules(member.id, readPlaybook(member.id).map((r) => r.id));
  check("with no rules there's no section", playbookText(member.id) === "" && !systemPrompt(member).includes("likes your work"));

  console.log("\n== teach() tells the app; a failed lesson doesn't break anything");
  const heard: Lesson[] = [];
  onLesson((x) => heard.push(x));
  const broken = await teach({ ...member, id: "missing/../nope" } as any, "told", ""); // empty feedback: nothing to ask
  check("empty feedback learns nothing and doesn't call the model", broken.added.length === 0 && heard.length === 0);

  console.log("\n== declining with a reason");
  const run = newRun(member, "Email the client the new logo", "dashboard");
  run.status = "needs_approval";
  run.proposals = [{ id: "p1", tool: "mcp__claude_ai_Gmail__send_message", input: {}, detail: "Send the logo to client@example.com", status: "pending" }];
  saveRun(run);
  const said = await decideProposal(run.id, "p1", "decline");
  check("without a reason: declined, nothing learned", said.startsWith("Declined:") && findRun(run.id)?.proposals[0].result === "Declined." && heard.length === 0);

  if (process.argv.includes("--live")) {
    console.log("\n== live: the real model's judgement");
    removeRules(member.id, readPlaybook(member.id).map((r) => r.id));
    const cases: [string, "change" | "decline" | "told", string, boolean][] = [
      ["one-off fix", "change", "make the leaf a bit rounder and 10% bigger", false],
      ["one-off date", "decline", "not this week, I'm travelling", false],
      ["lasting: dark version", "change", "always give me a version for dark backgrounds as well, I need it every time", true],
      ["lasting: format", "told", "I always want PNG exports alongside the SVGs", true],
      ["lasting: why declined", "decline", "never email clients before I've seen the file myself", true],
    ];
    for (const [label, kind, feedback, expect] of cases) {
      const r = await learn(member, kind, feedback, "Leaf Tea Shop logo", "Leaf Tea Shop");
      check(`${label}: ${expect ? "kept" : "nothing kept"}`, (r.added.length > 0) === expect, r.added.map((x) => x.text).join(" | ") || "nothing");
    }
    const run2 = newRun(member, "Email the client the new logo", "dashboard");
    run2.status = "needs_approval";
    run2.proposals = [{ id: "p2", tool: "mcp__claude_ai_Gmail__send_message", input: {}, detail: "Send the logo to client@example.com", status: "pending" }];
    saveRun(run2);
    const said2 = await decideProposal(run2.id, "p2", "decline", "don't send clients anything on weekends");
    check("declining with a reason teaches through the real flow", heard.length > 0 && said2.includes("will keep this in mind"), said2);
    console.log("\nPlaybook now:\n" + readPlaybook(member.id).map((r) => `  - ${r.text} [${r.source}]`).join("\n"));
  }

  if (process.argv.includes("--projects")) {
    console.log("\n== projects: learned on A, applied on B");
    const root = realpathSync(mkdtempSync(join(tmpdir(), "genesis-playbook-")));
    (config as any).crew = { ...((config as any).crew ?? {}), projectsFolder: root };
    startProjects();
    const designer = addEmployee({
      name: "Playbook logo designer", role: "Designs simple logos and marks as SVG files.", icon: "lightbulb",
      instructions: "Keep marks simple and legible at small sizes. Use two or three flat colours. Leave an SVG for each version and a short notes file with the exact colours and the idea behind it.",
      model: "claude-haiku-5-5", capabilities: ["make"], limits: { maxTurns: 30, maxMinutes: 15, runsPerDay: 20 },
    } as any);
    const made: string[] = [];
    const project = (title: string, task: string): Project => {
      const p: Project = {
        id: `test-${Date.now()}-${Math.random().toString(36).slice(2, 6)}`, title, goal: task, status: "draft", created: new Date().toISOString(),
        reviewHandoffs: true,
        steps: [{ id: "s1", memberId: designer.id, memberName: designer.name, task, deliverable: "The logo as SVG files and a short notes file", status: "todo", runIds: [] }],
      };
      saveProject(p);
      made.push(p.id);
      const r = approveProject(p.id);
      if (typeof r === "string") throw new Error(r);
      return r;
    };
    try {
      const a = project("Pebble Cafe", "Design a simple logo for Pebble Café, a neighbourhood coffee shop.");
      let end = await waitForProject(a.id, ["done", "failed", "stopped", "waiting"], 60 * 15);
      check("project A: first logo done", end?.status === "done", end?.status);
      const lessons: Lesson[] = [];
      onLesson((x) => { if (x.memberId === designer.id) lessons.push(x); });
      console.log("  " + changeStep(a.id, "Make the cup a little smaller. And from now on, whenever you make a logo, always give me a version for dark backgrounds too."));
      for (let i = 0; i < 90 && !lessons.length; i++) await new Promise((r) => setTimeout(r, 1000));
      check("the change taught a lasting rule", lessons.some((l) => l.added.some((r) => /dark/i.test(r.text))), lessons.flatMap((l) => l.added.map((r) => r.text)).join(" | "));
      check("the one-off part (a smaller cup) wasn't kept", !readPlaybook(designer.id).some((r) => /cup|smaller/i.test(r.text)), readPlaybook(designer.id).map((r) => r.text).join(" | "));
      end = await waitForProject(a.id, ["done", "failed", "stopped", "waiting"], 60 * 15);
      check("project A: changed version done", end?.status === "done", end?.status);

      const b = project("Juniper Books", "Design a simple logo for Juniper Books, an independent bookshop.");
      end = await waitForProject(b.id, ["done", "failed", "stopped", "waiting"], 60 * 15);
      check("project B: done", end?.status === "done", end?.status);
      const files = end?.folder ? readdirSync(end.folder) : [];
      const step = end?.steps[0];
      const darkFile = files.some((f) => /dark/i.test(f));
      check("project B: a dark-background version, without being asked", darkFile || /dark/i.test(step?.handoff?.done ?? ""), `files: ${files.join(", ")}`);
      console.log(`  B's hand-off: ${step?.handoff?.done ?? "(none)"}`);
    } finally {
      for (const id of made) rmSync(join(DATA, "projects", `${id}.json`), { force: true });
      if (!process.argv.includes("--keep")) rmSync(root, { recursive: true, force: true });
      else console.log(`  folders kept in ${root}`);
      removeEmployee(designer.id);
    }
  }
} finally {
  removeEmployee(member.id);
}
console.log(failures ? `\n${failures} failed` : "\nall passed");
process.exit(failures ? 1 : 0);
