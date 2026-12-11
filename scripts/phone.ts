// Item 5: Telegram commands (/usage, /employees, /waiting, /health), answered without Claude.
// Run with GENESIS_TEST=1. Sends the replies to the paired chat (the "Run now" in it is a stub here).
import { rmSync } from "node:fs";
import { join } from "node:path";
import { DATA, TEST } from "../src/config.js";
import { addEmployee, newRun, removeEmployee, saveRun } from "../src/employees.js";
import { COMMANDS, commandReply, employeesReply, healthReply, usageReply, waitingReply } from "../src/phone.js";
import { readSetup, Telegram } from "../src/telegram.js";
import { noteRateLimit } from "../src/usage.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/phone.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const soon = Math.round(Date.now() / 1000) + 2 * 3600;
rmSync(join(DATA, "usage.test.json"), { force: true });
noteRateLimit({ status: "allowed", unifiedWindows: { five_hour: { utilization: 0.55, resetsAt: soon }, seven_day: { utilization: 0.22, resetsAt: soon + 3 * 86400 } } });

const u = usageReply().text;
check("/usage: each window, busiest first, with resets", /5-hour: \*55%\*/.test(u) && /weekly: \*22%\*/.test(u) && u.indexOf("5-hour") < u.indexOf("weekly"), u.split("\n").slice(1, 3).join(" / "));
check("/usage: says which model and whether employees work", /thinking with Opus/.test(u) && /working normally/.test(u));
const e = employeesReply();
check("/employees: your two, and the built-ins", /Research analyst/.test(e.text) && /Morning inbox digest/.test(e.text) && /Systems watcher/.test(e.text));
check("/employees: a Run-now button for the scheduled one only", e.buttons?.length === 1 && e.buttons[0][0].data === "er:morning-inbox-digest", JSON.stringify(e.buttons));
check("/waiting with nothing pending", /Nothing is waiting/.test(waitingReply().text));
const booker = addEmployee({ name: "Phone tester", role: "t", instructions: "", capabilities: ["calendar"] });
try {
  saveRun({ ...newRun(booker, "t", "test"), status: "needs_approval", proposals: [{ id: "p1", tool: "x", input: {}, detail: "Book “Phone test”, Tue 24 Nov, 19:00–19:30", status: "pending" }] });
  const w = waitingReply();
  check("/waiting lists it with Approve/Decline buttons", /Phone test/.test(w.text) && w.buttons?.[0]?.[0].data.startsWith("ea:") && w.buttons?.[0]?.[1].data.startsWith("ed:"));
  check("/health answers", /Genesis health/.test(healthReply().text));
  check("not a command → null (goes to Genesis)", commandReply("weather") === null);

  console.log("\n== through Telegram (replies go to your chat)");
  const s = readSetup();
  let asked = "";
  let ran = "";
  const tg = new Telegram({
    ask: async (t) => ((asked = t), "ok"),
    command: commandReply,
    commands: COMMANDS,
    employeeRun: async (id) => ((ran = id), `▶️ (test) would run ${id} now`),
  });
  const msg = (text: string) => ({ message: { chat: { id: s.ownerId, type: "private" }, from: { id: s.ownerId }, text } });
  for (const c of ["/usage", "/employees", "/waiting", "/health"]) await (tg as any).handle(s.token, msg(c), console.log);
  await (tg as any).handle(s.token, { callback_query: { id: "x", from: { id: s.ownerId }, data: "er:morning-inbox-digest", message: { chat: { id: s.ownerId }, message_id: 0 } } }, console.log);
  check("▶️ Run now reaches the engine", ran === "morning-inbox-digest");
  await (tg as any).handle(s.token, msg("/weather in Lisbon"), console.log);
  await (tg as any).queue;
  check("an unknown /command still goes to Genesis", asked === "/weather in Lisbon", asked);
  const menu: any = await (await fetch(`https://api.telegram.org/bot${s.token}/setMyCommands`, { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ commands: COMMANDS }) })).json();
  const got: any = await (await fetch(`https://api.telegram.org/bot${s.token}/getMyCommands`)).json();
  check("the command menu is registered with Telegram", menu.ok && got.result?.map((c: any) => c.command).join() === COMMANDS.map((c) => c.command).join(), got.result?.map((c: any) => "/" + c.command).join(" "));
} finally {
  removeEmployee(booker.id);
  rmSync(join(DATA, "usage.test.json"), { force: true });
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
