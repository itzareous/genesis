// Employees, slice 7: an employee's booking is held as a proposal; approving does exactly it, declining does nothing.
// Leaves "Employee approval test A" on tomorrow's calendar (delete it after checking). --keep keeps the test employee.
import { addEmployee, decideProposal, execute, findRun, newRun, removeEmployee } from "../src/employees.js";

let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const booker = addEmployee({ name: "Test booker", role: "Keeps the owner's calendar.", instructions: "Book what you're asked. Just the owner, no invites.", capabilities: ["calendar"] });
try {
  for (const [name, decision] of [["A", "approve"], ["B", "decline"]] as const) {
    console.log(`\n== ${name}: propose, then ${decision}`);
    const run = await execute(booker, newRun(booker, `Book 'Employee approval test ${name}' tomorrow from 16:00 to 16:30 on my calendar.`, "test"));
    const p = run.proposals[0];
    check("held for approval, not done", run.status === "needs_approval" && p?.status === "pending" && p.tool.endsWith("create_event"), `${run.status}; ${p?.detail}`);
    console.log(`   report: ${run.summary}`);
    const said = await decideProposal(run.id, p.id, decision);
    const after = findRun(run.id)!;
    console.log(`   → ${said}`);
    check(`${decision}d: proposal ${decision === "approve" ? "done" : "declined"}, run done`, after.proposals[0].status === (decision === "approve" ? "done" : "declined") && after.status === "done", `${after.proposals[0].status}, run ${after.status}`);
    const again = await decideProposal(run.id, p.id, "approve");
    check("deciding twice does nothing", /already/.test(again), again);
  }
} finally {
  if (!process.argv.includes("--keep")) removeEmployee(booker.id);
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
