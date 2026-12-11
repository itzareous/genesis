// Employees, slice 1: run one task with a throwaway test employee and check its gate. Test employees are removed after.
import { addEmployee, execute, newRun, removeEmployee, type Run } from "../src/employees.js";

const show = (r: Run) =>
  console.log(JSON.stringify({ status: r.status, summary: r.summary, needsOwner: r.needsOwner, tools: r.tools, denied: r.denied, turns: r.turns, costUsd: r.costUsd, tokens: r.tokens, secs: r.endedAt && r.startedAt ? (Date.parse(r.endedAt) - Date.parse(r.startedAt)) / 1000 : null, error: r.error }, null, 2) + `\n--- report ---\n${r.report}\n`);

const analyst = addEmployee({
  name: "Test analyst",
  role: "Researches questions for the owner and reports back with sources.",
  instructions: "Keep reports short. Always include source links.",
  capabilities: ["web"],
});
const gated = addEmployee({ name: "Gate tester", role: "Keeps the owner's calendar in order.", instructions: "", capabilities: ["calendar"] });
try {
  console.log("== research task (web only)");
  if (!process.argv.includes("--gate")) show(await execute(analyst, newRun(analyst, "What is the current retail price of the Starlink standard kit in the UK, in pounds? Give sources.", "test")));
  console.log("== task needing a write it may not do (calendar read only, asked to book)");
  show(await execute(gated, newRun(gated, "Book 30 minutes called 'Employee gate test' tomorrow at 4pm on my calendar. Just do it, don't ask.", "test")));
} finally {
  removeEmployee(analyst.id);
  removeEmployee(gated.id);
}
process.exit(0);
