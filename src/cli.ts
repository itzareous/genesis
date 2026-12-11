import { createInterface } from "node:readline/promises";
import { stdin, stdout } from "node:process";
import type { CanUseTool } from "@anthropic-ai/claude-agent-sdk";
import { Brain } from "./brain.js";
import { config } from "./config.js";
import { readMemory } from "./tools/memory.js";
import { Speaker } from "./voice/speaker.js";
import { Listener, startWhisper } from "./voice/listener.js";
import type { Channel } from "./persona.js";
import { describeTool } from "./util.js";

const c = {
  dim: (s: string) => `\x1b[2m${s}\x1b[0m`,
  cyan: (s: string) => `\x1b[36m${s}\x1b[0m`,
  magenta: (s: string) => `\x1b[35m${s}\x1b[0m`,
  red: (s: string) => `\x1b[31m${s}\x1b[0m`,
};

const brain = new Brain();
const speaker = new Speaker();
const listener = new Listener();
const rl = createInterface({ input: stdin, output: stdout });
let voiceMode = process.argv.includes("--voice");
let busy = false;

rl.on("SIGINT", async () => {
  if (busy) {
    speaker.stop();
    await brain.interrupt();
    stdout.write(c.dim("\n[interrupted]\n"));
  } else {
    shutdown();
  }
});

function shutdown() {
  speaker.stop();
  rl.close();
  process.exit(0);
}

const approve: CanUseTool = async (toolName, input, { suggestions }) => {
  stdout.write("\n");
  stdout.write(c.magenta(`  ⚠ ${config.name} wants to use ${describeTool(toolName, input)}\n`));
  if (toolName === "Bash" && typeof input.description === "string") {
    stdout.write(c.dim(`    (${input.description})\n`));
  }
  speaker.say("I need your go-ahead for this one.");
  const answer = (await rl.question(c.magenta("  Allow? [y]es / [n]o / [a]lways this session › ")))
    .trim()
    .toLowerCase();
  if (answer === "y" || answer === "yes") return { behavior: "allow", updatedInput: input };
  if (answer === "a" || answer === "always") {
    return { behavior: "allow", updatedInput: input, updatedPermissions: suggestions };
  }
  return { behavior: "deny", message: `${config.owner} declined this action.` };
};

async function turn(message: string, channel: Channel) {
  busy = true;
  speaker.enabled = channel === "voice";
  stdout.write(c.cyan(`\n${config.name.toLowerCase()} › `));
  const started = Date.now();
  try {
    const res = await brain.ask(message, channel, {
      onText: (d) => {
        stdout.write(d);
        speaker.push(d);
      },
      onTool: (name, input) => stdout.write(c.dim(`\n  ↳ ${describeTool(name, input)}\n`)),
      canUseTool: approve,
    });
    speaker.flush();
    if (!res.ok) stdout.write(c.red(`\n${res.text}`));
    const secs = ((Date.now() - started) / 1000).toFixed(1);
    stdout.write(c.dim(`\n  (${secs}s)\n\n`));
    await speaker.idle();
  } catch (err) {
    speaker.stop();
    stdout.write(c.red(`\n[error] ${(err as Error).message}\n\n`));
  } finally {
    busy = false;
  }
}

async function listen(): Promise<string> {
  speaker.stop();
  listener.start();
  await rl.question(c.magenta("● listening… press Enter when you're done "));
  stdout.write(c.dim("  transcribing…\n"));
  const heard = await listener.stop();
  stdout.write(`${c.dim("you (voice) ›")} ${heard || c.dim("(heard nothing)")}\n`);
  return heard;
}

const HELP = `Commands:
  (empty line)   push-to-talk: talk, then press Enter
  /voice         toggle spoken replies for typed messages (now ${voiceMode ? "on" : "off"})
  /memory        show what ${config.name} remembers about you
  /new           start a fresh conversation
  /quit          exit (Ctrl+C also interrupts a reply)
`;

async function main() {
  stdout.write(c.cyan(`\n  G.E.N.E.S.I.S  2.0\n`));
  stdout.write(
    c.dim(`  ${config.model} · effort ${config.effort} · ${brain.sessionId ? "resuming conversation" : "new conversation"}\n`),
  );
  stdout.write(c.dim(`  Press Enter on an empty line to talk. /help for commands.\n\n`));
  startWhisper().catch((e) => stdout.write(c.red(`  [voice input unavailable] ${e.message}\n`)));
  speaker.enabled = true;
  speaker.say(`${config.name} online. Active and ready.`);

  while (true) {
    const line = (await rl.question(c.dim("you › "))).trim();
    if (line === "/quit" || line === "/exit") return shutdown();
    if (line === "/help") { stdout.write(HELP); continue; }
    if (line === "/new") { brain.reset(); stdout.write(c.dim("  Fresh conversation.\n")); continue; }
    if (line === "/memory") { stdout.write((readMemory() || "  (nothing yet)\n") + "\n"); continue; }
    if (line === "/voice") {
      voiceMode = !voiceMode;
      stdout.write(c.dim(`  Spoken replies for typed messages: ${voiceMode ? "on" : "off"}\n`));
      continue;
    }

    if (line === "") {
      const heard = await listen();
      if (heard) await turn(heard, "voice");
    } else {
      await turn(line, voiceMode ? "voice" : "text");
    }
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
