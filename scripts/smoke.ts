// Smoke test: one text turn through the brain, prints the init details and the reply.
import { Brain } from "../src/brain.js";
const b = new Brain();
b.reset();
const prompt = process.argv[2] ?? "Say hi in one short sentence. Then list the MCP servers you can see, names only.";
const r = await b.ask(prompt, "text", {
  onText: (d) => process.stdout.write(d),
  onTool: (n) => console.log("\n[tool]", n),
});
console.log("\n---", JSON.stringify({ ok: r.ok, costUsd: r.costUsd, session: b.sessionId }));
