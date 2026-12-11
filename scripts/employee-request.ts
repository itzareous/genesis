// Dashboard check: a test employee with one request waiting for a yes (--remove to take the employee away).
import { addEmployee, execute, findEmployee, newRun, removeEmployee } from "../src/employees.js";

const existing = findEmployee("Test booker");
if (process.argv.includes("--remove")) {
  if (existing) removeEmployee(existing.id);
  console.log(existing ? "removed" : "nothing to remove");
} else {
  const booker = existing ?? addEmployee({ name: "Test booker", role: "Keeps the owner's calendar.", icon: "calendar", instructions: "Book what you're asked. Just the owner, no invites.", capabilities: ["calendar"] });
  const title = process.argv[2] ?? "Employee approval test D";
  const run = await execute(booker, newRun(booker, `Book '${title}' tomorrow from 19:00 to 19:30 on my calendar.`, "test"));
  console.log(run.id, run.status, "|", run.proposals[0]?.detail);
}
process.exit(0);
