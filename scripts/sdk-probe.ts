// Is Claude answering? One tiny question; prints the raw result (subtype, is_error, text). Use when Genesis goes quiet.
import { query } from "@anthropic-ai/claude-agent-sdk";

for await (const m of query({ prompt: "Say hi in two words.", options: { model: process.argv[2] ?? "claude-haiku-5-5", settingSources: [], tools: [], maxTurns: 1, persistSession: false } })) {
  if (m.type === "assistant") console.log("assistant:", JSON.stringify(m.message.content).slice(0, 300));
  if (m.type === "result") console.log(JSON.stringify({ subtype: m.subtype, is_error: m.is_error, result: (m as any).result, errors: (m as any).errors, outputTokens: m.usage?.output_tokens }));
}
process.exit(0);
