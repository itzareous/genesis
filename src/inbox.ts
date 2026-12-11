import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { setTimeout as wait } from "node:timers/promises";
import { query, type SDKUserMessage } from "@anthropic-ai/claude-agent-sdk";
import { config, DATA, HOME } from "./config.js";
import { noteRateLimit } from "./usage.js";

/**
 * Inbox alerts: every so often, a short background look at new unread mail (its own throwaway session on a fast model,
 * separate from the conversation) picks out what genuinely needs the owner. Each email is reported once.
 */

const SEEN = join(DATA, "inbox-seen.json");
const GMAIL_READ = ["search_threads", "get_thread", "get_message"].map((t) => `mcp__claude_ai_Gmail__${t}`);

export interface Important {
  id: string;
  from: string;
  about: string;
}

interface InboxConfig {
  everyMinutes?: number;
  hours?: [number, number]; // local hours to check between, e.g. [7, 23]
  model?: string;
}
const cfg = (): InboxConfig => (config as unknown as { inbox?: InboxConfig }).inbox ?? {};
export const inboxEveryMinutes = () => cfg().everyMinutes ?? 30;

/** Within the hours it's worth interrupting the owner for email. */
export function inboxHours(now = new Date()): boolean {
  const [from, to] = cfg().hours ?? [7, 23];
  const hour = Number(now.toLocaleString("en-GB", { timeZone: config.timezone, hour: "2-digit", hour12: false }));
  return hour >= from && hour < to;
}

const instructions = () =>
  `Check ${config.owner}'s Gmail for unread mail from the last couple of hours: search ` +
  `"is:unread in:inbox newer_than:3h -category:promotions -category:social -category:updates -category:forums". ` +
  `For each result, decide whether it genuinely needs ${config.owner}: a real person writing to them who needs a reply ` +
  `or a decision, or something time-sensitive (a payment due, a meeting moved, a security alert about their own accounts). ` +
  `Newsletters, receipts, notifications and marketing don't count. Open a thread only if the snippet isn't enough to tell.\n` +
  `Reply with JSON only, exactly: {"important": [{"id": "<thread id>", "from": "<sender's first name or company>", ` +
  `"about": "<what they need, under 12 words>"}]}. Use an empty list if nothing needs them.`;

/** New unread mail that needs the owner, not reported before. */
export async function checkInbox({ record = true, trace }: { record?: boolean; trace?: (line: string) => void } = {}): Promise<Important[]> {
  // The claude.ai connectors (Gmail) load a few seconds after a session starts, so the question waits for them.
  async function* prompt(): AsyncIterable<SDKUserMessage> {
    await wait(6_000);
    yield { type: "user", message: { role: "user", content: instructions() }, parent_tool_use_id: null };
  }
  let reply = "";
  for await (const msg of query({
    prompt: prompt(),
    options: {
      cwd: HOME,
      model: cfg().model ?? "claude-haiku-5-5",
      settingSources: [],
      tools: [],
      allowedTools: GMAIL_READ,
      canUseTool: async () => ({ behavior: "deny", message: "Read-only inbox check." }),
      maxTurns: 8,
      persistSession: false,
    },
  })) {
    if (msg.type === "assistant") {
      for (const block of msg.message.content) if (block.type === "tool_use") trace?.(`tool ${block.name.split("__").pop()} ${JSON.stringify(block.input).slice(0, 140)}`);
    }
    if (msg.type === "rate_limit_event") noteRateLimit(msg.rate_limit_info);
    if (msg.type === "result") {
      if (msg.subtype === "success" && !msg.is_error) reply = msg.result;
      break;
    }
  }
  trace?.(`verdict ${reply.slice(0, 300)}`);
  const json = reply.match(/\{[\s\S]*\}/)?.[0];
  if (!json) return [];
  const found = ((JSON.parse(json) as { important?: Important[] }).important ?? []).filter((m) => m?.id && m.from);

  const seen: string[] = existsSync(SEEN) ? JSON.parse(readFileSync(SEEN, "utf8")) : [];
  const fresh = found.filter((m) => !seen.includes(m.id));
  if (record && fresh.length) writeFileSync(SEEN, JSON.stringify([...seen, ...fresh.map((m) => m.id)].slice(-500)));
  return fresh;
}
