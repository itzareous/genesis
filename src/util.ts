import { closeSync, existsSync, openSync, readdirSync, readSync, rmSync, statSync } from "node:fs";
import { join } from "node:path";
/**
 * A failed Claude result in plain words. A usage limit comes back as subtype "success" with is_error set and the
 * limit message as the result, so check is_error, not just the subtype.
 */
export function failureText(result: { subtype: string; is_error?: boolean; result?: string }): string {
  const said = String(result.result ?? "").trim();
  if (/limit|quota|rate/i.test(said)) {
    const when = said.match(/resets?\s+(?:at\s+)?([^.|]+)/i)?.[1]?.trim();
    return `I've hit the Claude usage limit, so I can't answer right now. ${when ? `It resets at ${when.replace(/^at\s+/i, "")}.` : "Try again a bit later."}`;
  }
  if (said) return `Something went wrong on Claude's side: ${said.slice(0, 200)}`;
  return result.is_error ? "Claude sent back an error without saying why. Try again in a moment." : `Something went wrong (${result.subtype}).`;
}

/** One-line, human-readable summary of a tool call, e.g. "Bash: ls ~/Downloads". */
export function describeTool(name: string, input: any): string {
  const short = name.replace(/^mcp__/, "").replace(/^claude_ai_/, "").replace(/__/g, " · ");
  const detail =
    input?.command ?? input?.query ?? input?.url ?? input?.file_path ?? input?.pattern ?? input?.fact ??
    JSON.stringify(input ?? {});
  return `${short}: ${String(detail).slice(0, 160)}`;
}

/** Auto-approving the safe tools so they skip canUseTool is intentional, so hide the SDK's warning about it. */
let quiet = false;
export function quietSdkWarnings() {
  if (quiet) return;
  quiet = true;
  const emitWarning = process.emitWarning.bind(process);
  process.emitWarning = ((warning: string | Error, ...rest: any[]) => {
    if (String(warning).includes("canUseTool will not be invoked")) return;
    return (emitWarning as any)(warning, ...rest);
  }) as typeof process.emitWarning;
}

/**
 * Temporary files that outlived their use (a voice clip whose playback never confirmed: the app restarted, or a
 * test engine with no app). Removes files in `dir` starting with one of `prefixes` older than `olderThanMs`.
 */
export function sweep(dir: string, prefixes: string[], olderThanMs = 10 * 60_000): number {
  let removed = 0;
  for (const name of existsSync(dir) ? readdirSync(dir) : []) {
    if (!prefixes.some((p) => name.startsWith(p))) continue;
    const file = join(dir, name);
    try {
      if (Date.now() - statSync(file).mtimeMs > olderThanMs) {
        rmSync(file, { force: true });
        removed++;
      }
    } catch {
      // gone already
    }
  }
  return removed;
}

/** The last `bytes` of a file as complete lines (for append-only logs like history.jsonl, without reading it all). */
export function tailLines(file: string, bytes = 512 * 1024): string[] {
  if (!existsSync(file)) return [];
  const size = statSync(file).size;
  const start = Math.max(0, size - bytes);
  const buf = Buffer.alloc(size - start);
  const fd = openSync(file, "r");
  try {
    readSync(fd, buf, 0, buf.length, start);
  } finally {
    closeSync(fd);
  }
  const lines = buf.toString("utf8").split("\n").filter(Boolean);
  return start > 0 ? lines.slice(1) : lines; // the first line may be cut in half
}
