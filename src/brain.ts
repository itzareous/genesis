import { existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import {
  query,
  createSdkMcpServer,
  type CanUseTool,
  type Query,
  type SDKMessage,
  type SDKUserMessage,
} from "@anthropic-ai/claude-agent-sdk";
import { config, paths, HOME, TEST } from "./config.js";
import { systemPrompt, turnPrefix, type Channel } from "./persona.js";
import { rememberTool, forgetTool } from "./tools/memory.js";
import { systemTools } from "./tools/system.js";
import { muteTool } from "./tools/mute.js";
import { recallTool } from "./tools/day.js";
import { remindTool, remindersTool, cancelReminderTool } from "./tools/reminders.js";
import { screenTools } from "./tools/screen.js";
import { showTool } from "./tools/show.js";
import { employeeTools } from "./tools/employees.js";
import { crewEditTools } from "./tools/crew.js";
import { careerTools } from "./tools/career.js";
import { followUpTools } from "./tools/followups.js";
import { projectTools } from "./tools/projects.js";
import { routineTools } from "./tools/routines.js";
import { describeTool, failureText, quietSdkWarnings } from "./util.js";
import { modelFor, noteLimited, noteRateLimit } from "./usage.js";
import { dayOf } from "./tools/day.js";
import { imageTools } from "./tools/images.js";
import { report } from "./health.js";

quietSdkWarnings();

const genesisServer = createSdkMcpServer({
  name: "genesis",
  version: "2.0.0",
  alwaysLoad: true, // Genesis's own tools are always at hand; claude.ai connectors load on demand (ToolSearch)
  tools: [rememberTool, forgetTool, recallTool, remindTool, remindersTool, cancelReminderTool, ...systemTools, muteTool, ...screenTools, showTool, ...employeeTools, ...crewEditTools, ...careerTools, ...followUpTools, ...projectTools, ...routineTools, ...imageTools],
});

/** Built-in Claude Code tools Genesis may use at all. */
// ToolSearch keeps the claude.ai connectors' tools (Gmail, Calendar, Drive, Slack… ~130k tokens) out of every request
// until one is needed. Without it they're all sent each turn, and replies slow down.
const TOOLS = ["Read", "Glob", "Grep", "Bash", "Write", "Edit", "WebSearch", "WebFetch", "ToolSearch"];
/** Tools that run without asking. Everything else (Bash, Write, Edit, connectors) goes through canUseTool. */
const AUTO_ALLOWED = [
  "ToolSearch",
  "Read",
  "Glob",
  "Grep",
  "WebSearch",
  "WebFetch",
  "mcp__genesis__remember",
  "mcp__genesis__forget",
  "mcp__genesis__recall",
  "mcp__genesis__remind",
  "mcp__genesis__reminders",
  "mcp__genesis__cancel_reminder",
  // Follow-ups only watch (a window's text, a crew run, a web address) and wake Genesis; the command kind
  // (follow_up_command) is approved by the owner when it's set.
  "mcp__genesis__follow_up",
  "mcp__genesis__follow_ups",
  "mcp__genesis__cancel_follow_up",
  // Projects: planning only drafts, and the rest reads or passes an answer on. Approving is read back first (core.ts).
  "mcp__genesis__plan_project",
  // Crew members by voice: drafting saves nothing; apply_crew_change goes through the read-back-and-yes gate (core.ts).
  "mcp__genesis__draft_crew_change",
  // Career: the Companies list and the owner's map are on this Mac only; nothing here contacts anyone.
  "mcp__genesis__career_companies",
  "mcp__genesis__career_company",
  "mcp__genesis__about_me",
  "mcp__genesis__about_me_list",
  "mcp__genesis__my_links",
  "mcp__genesis__projects",
  "mcp__genesis__answer_project_question",
  "mcp__genesis__continue_project",
  // Passing on how the owner likes a member's work: their own request, shown on the Crew page with Undo.
  "mcp__genesis__teach_crew_member",
  // Stopping the crew only halts work: always safe to do when asked.
  "mcp__genesis__stop_crew",
  // Routines: watching only starts when asked (and shows it's watching); doing one is Genesis's own screen work.
  "mcp__genesis__watch_me",
  "mcp__genesis__stop_watching",
  "mcp__genesis__routines",
  "mcp__genesis__run_routine",
  // Crew offers: listing them, and passing on the owner's answer.
  "mcp__genesis__crew_offers",
  "mcp__genesis__answer_offer",
  // Eyes and hands: Genesis just does it. Outward-facing steps (send, post, buy, delete) it confirms out loud first.
  "mcp__genesis__look",
  "mcp__genesis__screen_elements",
  "mcp__genesis__press",
  "mcp__genesis__set_text",
  "mcp__genesis__screen_text",
  "mcp__genesis__list_windows",
  "mcp__genesis__type_into",
  "mcp__genesis__wait",
  "mcp__genesis__send_screenshot",
  // Images sent on Telegram: list, keep, and delete on the owner's ask (to the Trash, so it can be undone).
  "mcp__genesis__telegram_images",
  "mcp__genesis__keep_image",
  "mcp__genesis__delete_images",
  "mcp__genesis__click",
  "mcp__genesis__type_text",
  "mcp__genesis__press_keys",
  "mcp__genesis__scroll",
  "mcp__genesis__weather",
  "mcp__genesis__mac_status",
  "mcp__genesis__system_status",
  "mcp__genesis__fix_problem", // only after a spoken or typed yes (persona)
  "mcp__genesis__show",
  "mcp__genesis__open_app",
  "mcp__genesis__open_url",
  "mcp__genesis__set_volume",
  "mcp__genesis__mute_genesis", // its own voice: on or off, when asked
  "mcp__genesis__media",
  // Crew members only read and research, so handing one a task is safe; anything they'd send waits for the owner.
  "mcp__genesis__delegate",
  "mcp__genesis__crew_reports",
  "mcp__genesis__decline_crew_action",
  // approve_crew_action is deliberately not here: it goes through the read-back-and-yes gate (core.ts).
  // Reading the claude.ai connectors is safe, so it shouldn't need a click. Sending, creating and deleting still ask.
  ...[
    "Google_Calendar__list_events", "Google_Calendar__list_calendars", "Google_Calendar__get_event",
    "Google_Calendar__search_events", "Google_Calendar__suggest_time",
    "Gmail__search_threads", "Gmail__get_thread", "Gmail__get_message", "Gmail__list_labels", "Gmail__list_drafts", "Gmail__get_draft",
    "Google_Drive__search_files", "Google_Drive__read_file_content", "Google_Drive__get_file_metadata", "Google_Drive__list_recent_files",
    // Drafts are harmless. Sending email and changing the calendar are gated in the engine (core.ts confirmGate):
    // they go through only after Genesis read it back and the owner said yes.
    "Gmail__create_draft", "Gmail__update_draft",
  ].map((t) => `mcp__claude_ai_${t}`),
];

/** A picture sent with a message (a Telegram photo), base64. */
export interface ImageInput {
  mediaType: "image/jpeg" | "image/png" | "image/gif" | "image/webp";
  data: string;
}

export interface AskHooks {
  onText?: (delta: string) => void;
  onTool?: (name: string, input: unknown) => void;
  canUseTool?: CanUseTool;
}

/** Something Genesis looked at while answering: a web page, a file, or an app/page it opened. */
export interface Reference {
  url: string;
  title?: string;
  /** Genesis linked it in the answer (vs only came across it while searching). */
  cited?: boolean;
}

export interface AskResult {
  text: string;
  ok: boolean;
  costUsd?: number;
  /** One-line summaries of the tools used, in order. */
  tools: string[];
  references: Reference[];
}

const URL_RE = /https?:\/\/[^\s"'<>)\]}]+/g;

/** Pull links (with titles where the tool gives them) out of a tool result. */
function referencesIn(text: string): Reference[] {
  const found: Reference[] = [];
  // WebSearch lists results as {"title":"...","url":"..."}.
  for (const m of text.matchAll(/"title"\s*:\s*"((?:[^"\\]|\\.)*)"\s*,\s*"url"\s*:\s*"([^"]+)"/g)) {
    found.push({ title: m[1].replace(/\\"/g, '"'), url: m[2] });
  }
  if (!found.length) for (const m of text.matchAll(URL_RE)) found.push({ url: m[0].replace(/[.,;:]+$/, "") });
  return found;
}

function toolResultText(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) return content.map((c: any) => (c?.type === "text" ? c.text : "")).join("\n");
  return "";
}

interface State {
  sessionId?: string;
  /** The local day the conversation started (a new one starts each day, with a carry-over note). */
  sessionDay?: string;
  sessionStarted?: string;
  /** How big the conversation has got (tokens sent with the latest request): a long one is started afresh. */
  contextTokens?: number;
}

/** Messages waiting to go into the live session, as the async iterable the SDK reads its prompt from. */
class Inbox implements AsyncIterable<SDKUserMessage> {
  private queue: SDKUserMessage[] = [];
  private waiting?: (r: IteratorResult<SDKUserMessage>) => void;
  private ended = false;

  push(text: string, images: ImageInput[] = []) {
    // Photos go in as image blocks before the words, so Genesis sees them, not a path to go and read.
    const content = images.length
      ? [...images.map((i) => ({ type: "image" as const, source: { type: "base64" as const, media_type: i.mediaType, data: i.data } })), { type: "text" as const, text }]
      : text;
    const msg: SDKUserMessage = { type: "user", message: { role: "user", content }, parent_tool_use_id: null };
    if (this.waiting) {
      this.waiting({ value: msg, done: false });
      this.waiting = undefined;
    } else this.queue.push(msg);
  }

  end() {
    this.ended = true;
    this.waiting?.({ value: undefined, done: true });
    this.waiting = undefined;
  }

  [Symbol.asyncIterator](): AsyncIterator<SDKUserMessage> {
    return {
      next: () => {
        const msg = this.queue.shift();
        if (msg) return Promise.resolve({ value: msg, done: false });
        if (this.ended) return Promise.resolve({ value: undefined, done: true });
        return new Promise((resolve) => (this.waiting = resolve));
      },
    };
  }
}

/** One question and its answer, built up from the session's message stream. */
class Turn {
  /** The session this question went into: only that session's ending may end it. */
  session?: object;
  text = "";
  ok = false;
  costUsd?: number;
  tools: string[] = [];
  references: Reference[] = [];
  readonly done: Promise<AskResult>;
  finish!: (r: AskResult) => void;

  constructor(readonly hooks: AskHooks) {
    this.done = new Promise((resolve) => (this.finish = resolve));
  }

  cite(r: Reference) {
    if (this.references.length >= 12 || this.references.some((x) => x.url === r.url)) return;
    this.references.push(r);
  }

  result(): AskResult {
    // Links Genesis put in its answer are what it actually cited: mark them and list them first.
    const cited: Reference[] = [];
    for (const m of this.text.matchAll(/\[([^\]]+)\]\((https?:[^)\s]+)\)/g)) {
      if (cited.some((c) => c.url === m[2])) continue;
      const seen = this.references.find((r) => r.url === m[2]);
      cited.push({ title: seen?.title ?? m[1], url: m[2], cited: true });
    }
    const rest = this.references.filter((r) => !cited.some((c) => c.url === r.url));
    return { text: this.text.trim(), ok: this.ok, costUsd: this.costUsd, tools: this.tools, references: [...cited, ...rest] };
  }
}

const CONNECTORS_SETTLE_MS = 5_000;

const memoryStamp = () => (existsSync(paths.memory) ? statSync(paths.memory).mtimeMs : 0);

/**
 * Genesis's mind: one long-lived Claude Code session (streaming input), started ahead of time and kept warm,
 * so a reply doesn't wait for a process and its connectors to start up.
 */
export class Brain {
  private state: State = !TEST && existsSync(paths.state)
    ? JSON.parse(readFileSync(paths.state, "utf8"))
    : {};
  private session?: { q: Query; inbox: Inbox; memory: number; started: number; model: string };

  constructor() {
    // A conversation from before sessions had a start day: count it as today's, so it rolls over tomorrow.
    if (this.state.sessionId && !this.state.sessionDay) {
      this.state.sessionDay = dayOf(new Date());
      this.save();
    }
  }
  private turn?: Turn;
  private refreshAfterTurn = false;

  get sessionId() {
    return this.state.sessionId;
  }

  /** The local day this conversation started (GENESIS_SESSION_DAY overrides it, for tests). */
  get sessionDay(): string | undefined {
    return process.env.GENESIS_SESSION_DAY ?? this.state.sessionDay;
  }

  /** Tokens the conversation sends with each request (0 until the first reply). */
  get contextTokens(): number {
    return this.state.contextTokens ?? 0;
  }

  get sessionStarted(): number | undefined {
    return this.state.sessionStarted ? Date.parse(this.state.sessionStarted) : undefined;
  }

  /** Start the session now so the first question doesn't pay for it. */
  warm() {
    this.ensure();
  }

  /** Forget the conversation: the next question starts a new session. */
  reset() {
    this.state = {};
    this.save();
    this.close();
  }

  /** Start the session process afresh but keep the conversation (e.g. after permissions change). */
  refresh() {
    if (this.turn) this.refreshAfterTurn = true;
    else this.close();
  }

  /** Stop the in-flight turn, if any. */
  async interrupt() {
    const turn = this.turn;
    if (!turn || !this.session) return;
    await this.session.q.interrupt().catch(() => {});
    // Wait for the stopped turn's own result, so it isn't mistaken for the next question's.
    // If the session never reports it, give up after a few seconds rather than hang.
    await Promise.race([turn.done, new Promise((r) => setTimeout(r, 3000))]);
    if (this.turn === turn) this.end(turn, false);
  }

  async ask(message: string, channel: Channel, hooks: AskHooks = {}, images: ImageInput[] = []): Promise<AskResult> {
    const session = this.ensure();
    // claude.ai connectors (Gmail, Calendar…) load in the background for a few seconds after a session starts;
    // a question asked straight away would find them missing.
    const settling = CONNECTORS_SETTLE_MS - (Date.now() - session.started);
    if (settling > 0) await new Promise((r) => setTimeout(r, settling));
    const turn = new Turn(hooks);
    turn.session = session;
    this.turn = turn;
    session.inbox.push(`${turnPrefix(channel, message)}\n${message}`, images);
    return turn.done;
  }

  private ensure() {
    // The system prompt carries memory.md: if it was edited outside a turn (the dashboard), start afresh.
    if (this.session && this.session.memory !== memoryStamp() && !this.turn) this.close();
    if (this.session) return this.session;

    const inbox = new Inbox();
    const q = query({
      prompt: inbox,
      options: {
        cwd: HOME,
        model: modelFor(config.model), // lighter when the plan's usage is high (usage.ts)
        effort: config.effort,
        systemPrompt: systemPrompt(),
        settingSources: [], // ignore ~/.claude settings, plugins and CLAUDE.md; Genesis has its own persona
        tools: TOOLS,
        allowedTools: AUTO_ALLOWED,
        mcpServers: { genesis: genesisServer },
        permissionMode: "default",
        canUseTool: (name, input, options) =>
          this.turn?.hooks.canUseTool?.(name, input, options) ??
          Promise.resolve({ behavior: "deny", message: "No one is available to approve this." }),
        includePartialMessages: true,
        resume: this.state.sessionId,
      },
    });
    const session = { q, inbox, memory: memoryStamp(), started: Date.now(), model: modelFor(config.model) };
    process.stderr.write(`session model: ${session.model}\n`);
    this.session = session;
    // Which claude.ai connectors are signed in (Settings shows Figma's): once they've loaded, then every 10 minutes.
    const checkConnectors = () =>
      q.mcpServerStatus().then(
        (all) => !TEST && report("connectors", Object.fromEntries(all.filter((c) => c.name.startsWith("claude.ai ")).map((c) => [c.name.slice(10), c.status]))),
        () => {},
      );
    setTimeout(checkConnectors, CONNECTORS_SETTLE_MS + 4_000);
    const connectorTimer = setInterval(() => (this.session === session ? checkConnectors() : clearInterval(connectorTimer)), 10 * 60_000);
    connectorTimer.unref();
    (async () => {
      try {
        for await (const msg of q) this.route(msg);
      } catch (err) {
        process.stderr.write(`session ended: ${(err as Error).message}\n`);
      } finally {
        if (this.session === session) this.session = undefined;
        if (this.turn && this.turn.session === session) {
          this.turn.text ||= "Lost the connection to my brain. Try again.";
          this.end(this.turn, false);
        }
      }
    })();
    return session;
  }

  private close() {
    const session = this.session;
    this.session = undefined;
    session?.inbox.end();
    session?.q.close();
  }

  /** Switch to the lighter model when usage is high, and back once it's reset (keeps the conversation). */
  applyModel() {
    const session = this.session;
    const want = modelFor(config.model);
    if (!session || session.model === want) return;
    session.model = want;
    session.q.setModel(want).catch((err) => process.stderr.write(`setModel: ${(err as Error).message}\n`));
    process.stderr.write(`model → ${want}\n`);
  }

  get model() {
    return this.session?.model ?? modelFor(config.model);
  }

  private route(msg: SDKMessage) {
    if (msg.type === "rate_limit_event") return void noteRateLimit(msg.rate_limit_info);
    if (msg.type === "system" && msg.subtype === "init") {
      if (this.state.sessionId !== msg.session_id) {
        this.state.sessionDay = dayOf(new Date());
        this.state.sessionStarted = new Date().toISOString();
      }
      this.state.sessionId = msg.session_id;
      this.save();
      return;
    }
    const turn = this.turn;
    if (!turn) return;
    const hooks = turn.hooks;
    if (msg.type === "stream_event" && msg.parent_tool_use_id === null) {
      const ev = msg.event;
      if (ev.type === "content_block_delta" && ev.delta.type === "text_delta") {
        turn.text += ev.delta.text;
        hooks.onText?.(ev.delta.text);
      } else if (ev.type === "content_block_start" && ev.content_block.type === "text" && turn.text) {
        // A new text block after a tool call: keep spoken/printed output separated.
        turn.text += "\n";
        hooks.onText?.("\n");
      }
    } else if (msg.type === "assistant" && msg.parent_tool_use_id === null) {
      const u = msg.message.usage as { input_tokens?: number; cache_read_input_tokens?: number; cache_creation_input_tokens?: number } | undefined;
      const size = (u?.input_tokens ?? 0) + (u?.cache_read_input_tokens ?? 0) + (u?.cache_creation_input_tokens ?? 0);
      if (size && size !== this.state.contextTokens) {
        this.state.contextTokens = size;
        this.save();
      }
      for (const block of msg.message.content) {
        if (block.type !== "tool_use") continue;
        hooks.onTool?.(block.name, block.input);
        turn.tools.push(describeTool(block.name, block.input));
        const input = block.input as Record<string, unknown>;
        if (typeof input?.url === "string") turn.cite({ url: input.url });
        if (typeof input?.file_path === "string") turn.cite({ url: `file://${input.file_path}` });
      }
    } else if (msg.type === "user" && msg.parent_tool_use_id === null && Array.isArray(msg.message.content)) {
      for (const block of msg.message.content as any[]) {
        if (block?.type === "tool_result" && !block.is_error) referencesIn(toolResultText(block.content)).forEach((r) => turn.cite(r));
      }
    } else if (msg.type === "result") {
      turn.costUsd = msg.total_cost_usd;
      // An error can arrive as subtype "success" with is_error set (a usage limit does): that's a failure, and say why.
      const failed = msg.subtype !== "success" || msg.is_error;
      if (failed) {
        turn.text = turn.text.trim() || failureText(msg as { subtype: string; is_error?: boolean; result?: string });
        if (/usage limit|rate limit|limit reached/i.test(String((msg as any).result ?? ""))) noteLimited();
        process.stderr.write(`turn failed: ${msg.subtype}${msg.is_error ? " (is_error)" : ""} ${String((msg as any).result ?? "").slice(0, 200)}\n`);
      }
      this.end(turn, !failed);
    }
  }

  private end(turn: Turn, ok: boolean) {
    if (this.turn !== turn) return;
    this.turn = undefined;
    turn.ok = ok;
    if (this.session) this.session.memory = memoryStamp(); // its own remember/forget calls don't need a restart
    turn.finish(turn.result());
    if (this.refreshAfterTurn) {
      this.refreshAfterTurn = false;
      this.close();
    }
  }

  private save() {
    if (TEST) return; // a test never touches the real conversation
    writeFileSync(paths.state, JSON.stringify(this.state, null, 2));
  }
}
