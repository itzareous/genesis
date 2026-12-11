// Dashboard check: a test employee with one real run (or --remove to take it away again).
import { addEmployee, execute, findEmployee, newRun, removeEmployee } from "../src/employees.js";

if (process.argv.includes("--remove")) {
  const e = findEmployee("Test analyst");
  if (e) removeEmployee(e.id);
  console.log(e ? "removed" : "nothing to remove");
} else {
  const e = addEmployee({
    name: "Test analyst",
    role: "Research analyst: looks things up for the owner and reports back with sources.",
    icon: "magnifyingglass",
    instructions: "Keep reports short, with source links. Prices in pounds.",
    capabilities: ["web"],
    schedule: { kind: "weekly", days: ["Monday", "Thursday"], time: "09:00" },
    limits: { runsPerDay: 4, maxMinutes: 8 },
  });
  const run = await execute(e, newRun(e, "What's the cheapest current price for an iPhone 17 (128GB) in the UK, in pounds?", "dashboard"));
  console.log(run.status, run.summary);
}
process.exit(0);
