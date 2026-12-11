// Which claude.ai connectors load in Genesis's session, and with which Gmail tools.
import { query } from "@anthropic-ai/claude-agent-sdk";
import { ROOT } from "../src/config.js";

for await (const m of query({ prompt: "Say ok.", options: { cwd: ROOT, settingSources: [], persistSession: false, maxTurns: 1 } })) {
  if (m.type === "system" && m.subtype === "init") {
    const init = m as any;
    console.log("apiKeySource:", init.apiKeySource, "| mcp servers:", JSON.stringify(init.mcp_servers));
    const tools: string[] = init.tools ?? [];
    console.log("connector tools:", tools.filter((t) => t.startsWith("mcp__claude_ai")).length, "| gmail:", tools.filter((t) => /gmail/i.test(t)).map((t) => t.split("__").pop()).join(", ") || "none");
  }
  if (m.type === "result") break;
}
process.exit(0);
