// Employees, slice 7: a request with Approve/Decline buttons on Telegram, and a button press routed to the decision.
// Sends real messages to the paired chat. The press is simulated (same update Telegram would deliver);
// the real buttons stay under the message (tapping them later just says it was already done).
// Leaves "Employee approval test T" on tomorrow's calendar (delete it after checking).
import { addEmployee, decideProposal, execute, findRun, newRun, removeEmployee } from "../src/employees.js";
import { readSetup, Telegram } from "../src/telegram.js";

const setup = readSetup();
if (!setup.token || !setup.ownerId) throw new Error("Telegram isn't paired");
const booker = addEmployee({ name: "Test booker", role: "Keeps the owner's calendar.", instructions: "Book what you're asked. Just the owner, no invites.", capabilities: ["calendar"] });
const tg = new Telegram({ ask: async () => "", employeeDecision: decideProposal });
try {
  const run = await execute(booker, newRun(booker, "Book 'Employee approval test T' tomorrow from 18:00 to 18:30 on my calendar.", "test"));
  const p = run.proposals[0];
  console.log("run:", run.status, "|", p?.detail);
  const sent = await tg.notify(`👤 *${run.employee}*: ${run.summary}\n\n🙋 *Wants your yes:* ${p.detail}`, [
    [{ text: "✅ Approve", data: `ea:${run.id}:${p.id}` }, { text: "✖️ Decline", data: `ed:${run.id}:${p.id}` }],
  ]);
  console.log("message with buttons sent:", sent);
  const update = { callback_query: { id: "simulated", from: { id: setup.ownerId }, data: `ea:${run.id}:${p.id}`, message: { chat: { id: setup.ownerId }, message_id: 0 } } };
  await (tg as any).handle(setup.token, update, console.log);
  const after = findRun(run.id)!;
  console.log(after.proposals[0].status === "done" ? "PASS" : "FAIL", " button press → request", after.proposals[0].status, "|", after.proposals[0].result);
} finally {
  removeEmployee(booker.id);
}
process.exit(0);
