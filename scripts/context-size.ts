// Genesis's conversation stays small: the claude.ai connectors' tools (~130k tokens) load only when needed, its own
// tools are always there, a Calendar question still works, and replies start quickly. Run with GENESIS_TEST=1.
// Real Genesis turns (a few short questions and one Calendar read), nothing is changed.
import { TEST } from "../src/config.js";
import { Brain } from "../src/brain.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/context-size.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};

const brain = new Brain();
brain.reset();
brain.warm();
await new Promise((r) => setTimeout(r, 12_000)); // connectors load in the background after a session starts
const u = await (brain as any).session.q.getContextUsage({ detail: "full" });
const row = (id: string) => u.categories.find((c: any) => c.id === id)?.tokens ?? 0;
check("a new conversation starts small (under 30k tokens)", u.totalTokens < 30_000, `${u.totalTokens} tokens`);
check("the connectors' tools wait until they're needed", row("mcp_tools_deferred") > 50_000, `${row("mcp_tools_deferred")} deferred`);
const mine = (u.mcpTools ?? []).filter((t: any) => t.serverName === "genesis").length;
check("Genesis's own tools (look, click, remind…) are always loaded", mine > 20, `${mine} loaded`);

const timed = async (q: string) => {
  const t0 = Date.now();
  let first = 0;
  const tools: string[] = [];
  const r = await brain.ask(q, "voice", {
    onText: () => void (first ||= Date.now() - t0),
    onTool: (name) => void tools.push(name),
    canUseTool: async (_n, input) => ({ behavior: "allow", updatedInput: input }),
  });
  return { ...r, first, total: Date.now() - t0, tools };
};
const a = await timed("Say just: hello.");
const b = await timed("What's seven times six? Just the number.");
check("quick replies start within 4 s", a.first < 4000 && b.first < 4000, `${a.first} ms, ${b.first} ms`);
const cal = await timed("What's on my calendar tomorrow? One short sentence.");
const usedCalendar = cal.tools.some((t) => /Google_Calendar/.test(t));
check("a Calendar question still finds and uses the Calendar tools", usedCalendar && cal.ok, `${cal.tools.join(", ")} | ${cal.total} ms | ${cal.text.replace(/\s+/g, " ").slice(0, 90)}`);
check("…and the conversation's size is tracked", brain.contextTokens > 10_000, `${brain.contextTokens} tokens`);

console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
