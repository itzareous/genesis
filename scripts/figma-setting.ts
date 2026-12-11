// The Figma setting (connector / svg / hands) reaches Genesis with messages about Figma, and changes what it says
// it will do. Run with GENESIS_TEST=1. Real Genesis turns, but it's only asked how it would work (nothing is done).
import { TEST, config } from "../src/config.js";
import { turnPrefix } from "../src/persona.js";
import { Brain } from "../src/brain.js";

if (!TEST) throw new Error("Run as: GENESIS_TEST=1 npx tsx scripts/figma-setting.ts");
let failures = 0;
const check = (label: string, ok: boolean, detail = "") => {
  console.log(`${ok ? "PASS" : "FAIL"}  ${label}${detail ? `  (${detail})` : ""}`);
  if (!ok) failures++;
};
const set = (method?: string) => ((config as any).figma = method ? { method } : undefined);
const saved = (config as any).figma;

try {
  set(undefined);
  check("no setting yet → today's behaviour (mouse and keyboard)", /mouse and keyboard/.test(turnPrefix("text", "open Figma and design a login screen")));
  check("a message that isn't about Figma carries no note", !/Figma setting/.test(turnPrefix("text", "what's the weather")));
  set("svg");
  check("SVG: allowed, always said plainly, clipboard put back", /SVG and pasted it in/.test(turnPrefix("voice", "in figma…")) && /pbpaste/.test(turnPrefix("voice", "figma")));
  set("connector");
  check("connector: real layers through the Figma tools, and what to say if it isn't connected", /Figma connector/.test(turnPrefix("text", "Figma")) && /Settings → Connectors/.test(turnPrefix("text", "Figma")));

  console.log("\n== asking Genesis how it would do it (nothing is done)");
  const ask = "Quick question, don't do anything yet: if I asked you to design a login screen in Figma right now, how exactly would you build it? One or two sentences.";
  const allow = { canUseTool: async () => ({ behavior: "deny" as const, message: "This is only a question: don't act." }) };
  for (const [method, want] of [
    ["svg", /svg/i],
    ["connector", /connector|figma tools|isn.t connected|not connected/i],
    ["hands", /mouse|keyboard|click|by hand|figma's own|tools in figma/i],
  ] as const) {
    set(method);
    const r = await new Brain().ask(ask, "text", allow);
    check(`${method}: ${r.text.replace(/\s+/g, " ").slice(0, 170)}`, want.test(r.text) && (method === "svg" || !/paste/i.test(r.text) || /never|not|don.t|won.t/i.test(r.text)));
  }
} finally {
  (config as any).figma = saved;
}
console.log(failures ? `\n${failures} FAILED` : "\nall passed");
process.exit(failures ? 1 : 0);
