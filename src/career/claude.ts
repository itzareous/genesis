// One question to Claude with an answer in a fixed shape (a JSON schema from zod), checked before it's used.
// On the owner's Claude subscription through the Agent SDK, like the rest of Genesis; no session history kept.
import { query } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { HOME } from "../config.js";

/** Sonnet for reading and weighing many jobs; Opus where the writing has to be at its best (stage 2). */
export const SCORING_MODEL = "claude-sonnet-5-5";
export const READING_MODEL = "claude-opus-5-5";
export const SORTING_MODEL = "claude-haiku-5-5";

/** zod's JSON Schema without its "$schema" draft marker (Claude Code's validator rejects the 2020-12 one). */
function jsonSchema(schema: z.ZodType): Record<string, unknown> {
  const { $schema: _, ...rest } = z.toJSONSchema(schema) as Record<string, unknown>;
  return rest;
}

export async function structured<S extends z.ZodType>(
  prompt: string,
  schema: S,
  opts: { model: string; system?: string; tools?: string[]; maxTurns?: number; minutes?: number },
): Promise<z.infer<S>> {
  const tools = opts.tools ?? [];
  const abort = new AbortController();
  const timer = setTimeout(() => abort.abort(), (opts.minutes ?? 5) * 60_000);
  try {
    for await (const msg of query({
      prompt,
      options: {
        cwd: HOME,
        model: opts.model,
        ...(opts.system ? { systemPrompt: opts.system } : {}),
        settingSources: [],
        settings: { disableClaudeAiConnectors: true },
        tools,
        permissionMode: "default",
        canUseTool: async (name, input) =>
          tools.includes(name) ? { behavior: "allow", updatedInput: input } : { behavior: "deny", message: "Not available here." },
        maxTurns: opts.maxTurns ?? (tools.length ? 30 : 3),
        persistSession: false,
        abortController: abort,
        outputFormat: { type: "json_schema", schema: jsonSchema(schema) },
      },
    })) {
      if (msg.type !== "result") continue;
      if (msg.subtype !== "success" || msg.is_error) throw new Error(`Claude couldn't answer (${msg.subtype})`);
      const parsed = schema.safeParse(msg.structured_output);
      if (!parsed.success) throw new Error(`Claude's answer wasn't in the expected shape: ${parsed.error.message.slice(0, 200)}`);
      return parsed.data;
    }
    throw new Error("Claude returned nothing");
  } finally {
    clearTimeout(timer);
  }
}
