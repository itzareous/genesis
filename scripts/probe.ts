// Probe: print auth source and MCP servers seen at session init, for a given settingSources.
import { query } from "@anthropic-ai/claude-agent-sdk";
const sources = (process.argv[2] ?? "").split(",").filter(Boolean) as any;
const q = query({ prompt: "ok", options: { settingSources: sources, maxTurns: 1, persistSession: false, model: "claude-haiku-5-5" } });
for await (const m of q) {
  if (m.type === "system" && m.subtype === "init") {
    console.log(JSON.stringify({ sources, apiKeySource: m.apiKeySource, version: m.claude_code_version, mcp: m.mcp_servers.map((s) => `${s.name}:${s.status}`) }));
    await q.interrupt(); break;
  }
}
