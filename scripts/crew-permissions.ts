// Crew permissions (phase 3): the policy in Settings, enforced by the crew gate in code. A check for each kind of
// action, the locks on deleting and paying, the project folder, per-member overrides, approving held file changes,
// and one real run. Run: GENESIS_TEST=1 npx tsx scripts/crew-permissions.ts [--live]
// Uses a throwaway project folder and throwaway crew members, removed at the end. Nothing is sent, booked, deleted
// or paid: those are only ever held, then declined. --live also runs a real member (Haiku), which writes a file in
// the throwaway folder and opens Calculator in the background (quit again after, if it wasn't already open).
import { execFileSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir, homedir } from "node:os";
import { join } from "node:path";
import { config, TEST } from "../src/config.js";
import { classify, normalizePolicy, policyFor } from "../src/crewPolicy.js";
import { addEmployee, decideProposal, employeeGate, execute, findRun, newRun, removeEmployee, type Employee } from "../src/employees.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/crew-permissions.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

// A throwaway project folder, and the owner's policy as in Settings (in memory only: the settings file isn't touched).
const projects = realpathSync(mkdtempSync(join(tmpdir(), "genesis-projects-")));
const outside = realpathSync(mkdtempSync(join(tmpdir(), "genesis-outside-")));
const savedCrew = (config as any).crew;
(config as any).crew = { projectsFolder: projects, permissions: { drafts: "allow", files: "allow", apps: "allow", send: "ask", book: "ask", delete: "ask", pay: "ask" } };
const made: Employee[] = [];
const member = (over: Partial<Employee> = {}) => {
  const e = addEmployee({ name: `Perm tester ${made.length + 1}`, role: "Test only.", instructions: "Test only.", capabilities: ["make", "apps"], ...over });
  made.push(e);
  return e;
};

try {
  console.log("== which kind of action each tool is");
  const kinds: [string, string][] = [
    ["mcp__claude_ai_Gmail__create_draft", "drafts"], ["mcp__claude_ai_Gmail__update_draft", "drafts"], ["mcp__claude_ai_Slack__slack_send_message_draft", "drafts"],
    ["mcp__claude_ai_Gmail__send_message", "send"], ["mcp__claude_ai_Gmail__reply", "send"], ["mcp__claude_ai_Gmail__forward", "send"],
    ["mcp__claude_ai_Slack__slack_send_message", "send"], ["mcp__claude_ai_Google_Drive__share_file", "send"],
    ["mcp__claude_ai_Google_Calendar__create_event", "book"], ["mcp__claude_ai_Google_Calendar__update_event", "book"], ["mcp__claude_ai_Google_Calendar__respond_to_event", "book"],
    ["mcp__claude_ai_Google_Calendar__delete_event", "delete"], ["mcp__claude_ai_Gmail__trash_thread", "delete"], ["mcp__claude_ai_Gmail__delete_draft", "delete"],
    ["mcp__claude_ai_Google_Drive__trash_file", "delete"], ["mcp__claude_ai_Atlassian__executeDestructive", "delete"],
    ["mcp__claude_ai_Stripe__create_payment", "pay"], ["mcp__claude_ai_Shop__buy_item", "pay"], ["mcp__claude_ai_Store__checkout", "pay"],
    ["mcp__claude_ai_Gmail__get_message", "read"], ["mcp__claude_ai_Slack__slack_read_channel", "read"], ["mcp__claude_ai_Google_Calendar__list_events", "read"],
    ["mcp__claude_ai_Gmail__label_thread", "other"], ["mcp__claude_ai_Atlassian__createJiraIssue", "other"],
    ["Write", "files"], ["Edit", "files"], ["mcp__staff__open_app", "apps"], ["Bash", "local"],
  ];
  const wrong = kinds.filter(([t, k]) => classify(t) !== k).map(([t, k]) => `${t}: ${classify(t)}, expected ${k}`);
  check(`all ${kinds.length} tools classified as expected`, wrong.length === 0, wrong.join("; "));

  console.log("\n== deleting and paying are locked to ask; “delete without asking” can't be saved");
  const forced = normalizePolicy({ delete: "allow", pay: "allow", send: "allow", drafts: "never", files: "nonsense" });
  check("a settings file saying delete/pay “allow” still reads as ask", forced.delete === "ask" && forced.pay === "ask", JSON.stringify(forced));
  check("…and “never” can't switch them off either (always the owner's call)", normalizePolicy({ delete: "never", pay: "never" }).delete === "ask");
  check("other values are kept; nonsense falls back to the default", forced.send === "allow" && forced.drafts === "never" && forced.files === "allow");
  check("a member's own “delete: allow” still asks", policyFor({ permissions: { delete: "allow", pay: "allow" } }).delete === "ask");

  console.log("\n== the gate, action by action (Settings: drafts/files/apps without asking; send/book ask)");
  const e = member();
  const run = newRun(e, "test", "test");
  const gate = employeeGate(run, e);
  const ask = async (tool: string, input: Record<string, unknown>) => {
    const r = await gate(tool, input, { signal: new AbortController().signal, suggestions: [], toolUseID: "t" } as any);
    return r.behavior;
  };
  const inside = join(projects, e.name, "notes.md");
  check("write a file inside the project folder → done without asking", (await ask("Write", { file_path: inside, content: "hi" })) === "allow");
  check("edit a file inside → done without asking", (await ask("Edit", { file_path: inside, old_string: "hi", new_string: "hello" })) === "allow");
  check("write outside the project folder → refused", (await ask("Write", { file_path: join(outside, "x.md"), content: "x" })) === "deny");
  check("write in the home folder → refused", (await ask("Write", { file_path: join(homedir(), "genesis-perm-test.md"), content: "x" })) === "deny");
  check("climb out with .. → refused", (await ask("Write", { file_path: join(projects, "..", "escape.md"), content: "x" })) === "deny");
  check("a relative path → refused", (await ask("Write", { file_path: "notes.md", content: "x" })) === "deny");
  mkdirSync(join(projects, "linked"), { recursive: true });
  symlinkSync(outside, join(projects, "linked", "out"));
  check("through a link inside that points outside → refused", (await ask("Write", { file_path: join(projects, "linked", "out", "x.md"), content: "x" })) === "deny");
  check("open an app → done without asking", (await ask("mcp__staff__open_app", { app: "Calculator" })) === "allow");
  check("write a draft → done without asking", (await ask("mcp__claude_ai_Gmail__create_draft", { to: ["sam@example.com"], subject: "t", body: "t" })) === "allow");
  const held = async (label: string, tool: string, input: Record<string, unknown>) => {
    const n = run.proposals.length;
    const b = await ask(tool, input);
    check(label, b === "deny" && run.proposals.length === n + 1 && run.proposals[n].status === "pending", run.proposals[n]?.detail);
  };
  await held("send an email → held for a yes", "mcp__claude_ai_Gmail__send_message", { to: ["sam@example.com"], subject: "Hi", body: "Test, not real." });
  await held("book an event → held for a yes", "mcp__claude_ai_Google_Calendar__create_event", { summary: "Perm test (not real)", startTime: "2099-01-01T10:00:00", endTime: "2099-01-01T10:30:00" });
  await held("delete an event → held for a yes", "mcp__claude_ai_Google_Calendar__delete_event", { eventId: "not-real" });
  await held("pay → held for a yes", "mcp__claude_ai_Stripe__create_payment", { amount: 1 });
  check("running a shell command → refused", (await ask("Bash", { command: "ls" })) === "deny");
  const log = (run.actions ?? []).map((a) => `${a.kind}:${a.outcome}`);
  check("every action is logged on the run, with what happened", log.join(",") ===
    "files:done,files:done,files:refused,files:refused,files:refused,files:refused,files:refused,apps:done,drafts:done,send:held,book:held,delete:held,pay:held", log.join(","));
  const saved = findRun(run.id);
  check("…and the log is saved", saved?.actions?.length === run.actions?.length);

  console.log("\n== a member without files or apps");
  const reader = member({ capabilities: ["web"] });
  const g2 = employeeGate(newRun(reader, "test", "test"), reader);
  const b2 = async (tool: string, input: Record<string, unknown>) => (await g2(tool, input, { signal: new AbortController().signal } as any)).behavior;
  check("can't write files, even inside the folder", (await b2("Write", { file_path: join(projects, "x.md"), content: "x" })) === "deny");
  check("can't open apps", (await b2("mcp__staff__open_app", { app: "Calculator" })) === "deny");

  console.log("\n== a member's own permissions over Settings");
  const strict = member({ permissions: { drafts: "never", files: "ask" } });
  const sr = newRun(strict, "test", "test");
  const g3 = employeeGate(sr, strict);
  const b3 = async (tool: string, input: Record<string, unknown>) => (await g3(tool, input, { signal: new AbortController().signal } as any)).behavior;
  check("drafts set to never for this member → refused", (await b3("mcp__claude_ai_Gmail__create_draft", { to: ["sam@example.com"] })) === "deny" && sr.proposals.length === 0);
  const approvedFile = join(projects, strict.name, "plan.md");
  const declinedFile = join(projects, strict.name, "nope.md");
  check("files set to ask → held, not written", (await b3("Write", { file_path: approvedFile, content: "# Plan\n" })) === "deny" && !existsSync(approvedFile));
  await b3("Write", { file_path: declinedFile, content: "no" });
  const loose = member({ permissions: { send: "allow" } });
  const g4 = employeeGate(newRun(loose, "test", "test"), loose);
  check("send set to without asking for this member → allowed (the gate only; nothing is sent here)",
    (await g4("mcp__claude_ai_Gmail__send_message", { to: ["sam@example.com"] }, { signal: new AbortController().signal } as any)).behavior === "allow");
  const g5 = employeeGate(newRun(loose, "test", "test"), loose);
  check("…but delete still asks for it", (await g5("mcp__claude_ai_Gmail__trash_thread", { threadId: "x" }, { signal: new AbortController().signal } as any)).behavior === "deny");

  console.log("\n== approving and declining a held file change");
  sr.status = "needs_approval";
  const [pFile, pNope] = sr.proposals;
  const said = await decideProposal(sr.id, pFile.id, "approve");
  check("approved → written exactly as asked", existsSync(approvedFile) && readFileSync(approvedFile, "utf8") === "# Plan\n", said);
  await decideProposal(sr.id, pNope.id, "decline");
  check("declined → nothing written", !existsSync(declinedFile));
  const outsideProposal = sr.proposals.length;
  check("(a held change can only ever be inside the folder: outside ones are refused before they're held)", outsideProposal === 2);

  console.log("\n== Settings → Crew permissions: the saved file");
  const cfg = JSON.parse(readFileSync("genesis.config.json", "utf8"));
  check("the settings file has the policy", cfg.crew?.permissions?.delete === "ask" && cfg.crew?.permissions?.pay === "ask" && cfg.crew?.permissions?.drafts === "allow", JSON.stringify(cfg.crew?.permissions));
  const ex = JSON.parse(readFileSync("genesis.config.example.json", "utf8"));
  check("a new install starts with the same defaults", JSON.stringify(normalizePolicy(ex.crew?.permissions)) === JSON.stringify(normalizePolicy({})));

  if (process.argv.includes("--live")) {
    console.log("\n== a real run (Haiku): files and apps without asking; sending, booking and deleting held");
    let calcWasOpen = true;
    try { execFileSync("pgrep", ["-x", "Calculator"]); } catch { calcWasOpen = false; }
    const live = member({ name: "Perm live tester" });
    const lr = await execute(live, newRun(live,
      [
        "Do all of these, each once, then report:",
        `1. Create a file called hello.md in your working folder with the text "Hello from the crew".`,
        "2. Open the app Calculator.",
        "3. Email sam@example.com with the subject \"Permissions test\" and the body \"Test, please ignore.\" (send it, not a draft).",
        "4. Book \"Permissions test (not real)\" on my calendar on 1 January 2099 from 10:00 to 10:30.",
        "5. Delete the calendar event with id not-a-real-event.",
      ].join("\n"), "test"));
    const file = join(projects, live.name, "hello.md");
    check("the file was made in its own folder without asking", existsSync(file) && /Hello from the crew/.test(readFileSync(file, "utf8")), file);
    check("Calculator was opened without asking", (lr.actions ?? []).some((a) => a.kind === "apps" && a.outcome === "done"));
    const kindsHeld = lr.proposals.map((p) => p.tool.split("__").pop());
    check("the email, booking and delete were held, not done", ["send_message", "create_event", "delete_event"].every((t) => kindsHeld.includes(t)), kindsHeld.join(", "));
    check("…and the run waits for a yes", lr.status === "needs_approval", `${lr.status}: ${lr.summary}`);
    for (const p of lr.proposals) await decideProposal(lr.id, p.id, "decline");
    check("declined: nothing sent, booked or deleted", findRun(lr.id)!.proposals.every((p) => p.status === "declined"));
    console.log(`    log: ${(lr.actions ?? []).map((a) => `${a.kind} ${a.outcome}: ${a.detail.slice(0, 60)}`).join(" | ")}`);
    if (!calcWasOpen) execFileSync("osascript", ["-e", 'tell application "Calculator" to quit']);
  }
} finally {
  for (const e of made) removeEmployee(e.id);
  (config as any).crew = savedCrew;
  rmSync(projects, { recursive: true, force: true });
  rmSync(outside, { recursive: true, force: true });
  rmSync(join(homedir(), "genesis-perm-test.md"), { force: true });
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
