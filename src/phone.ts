import { config } from "./config.js";
import { BUILT_INS, builtinEnabled, currentRuns, listRuns, pendingProposals, readEmployees, stopCrew, type Employee } from "./employees.js";
import { recentProblems } from "./health.js";
import { busiest, employeesShouldWait, isLimited, modelFor, readUsage, resetTime, windowName } from "./usage.js";
import type { Buttons } from "./telegram.js";

/**
 * Telegram commands, answered straight from Genesis's own data (no Claude call: instant, free, and they still work
 * at the usage limit, which is exactly when /usage matters).
 */

export interface Reply {
  text: string;
  buttons?: Buttons;
}

export const COMMANDS = [
  { command: "usage", description: "How much of your Claude allowance is used" },
  { command: "crew", description: "Your crew and their latest work" },
  { command: "waiting", description: "Anything waiting for your yes" },
  { command: "stop", description: "Stop the crew: everything they're doing, now" },
  { command: "health", description: "How Genesis is doing, and recent problems" },
  { command: "help", description: "What you can ask here" },
];

const ago = (iso?: string) => {
  if (!iso) return "";
  const mins = Math.round((Date.now() - Date.parse(iso)) / 60_000);
  if (mins < 1) return "just now";
  if (mins < 60) return `${mins} min ago`;
  if (mins < 24 * 60) return `${Math.round(mins / 60)} h ago`;
  return new Date(iso).toLocaleDateString("en-GB", { timeZone: config.timezone, weekday: "short", day: "numeric", month: "short" });
};

const when = (e: Employee) => {
  const s = e.schedule;
  if (!s || s.kind === "manual") return "on request";
  if (s.kind === "every") return `every ${s.minutes} min`;
  if (s.kind === "daily") return `daily at ${s.time}`;
  return `${(s.days ?? []).map((d) => d.slice(0, 3)).join(", ")} at ${s.time}`;
};

const model = (id: string) => (/haiku/.test(id) ? "Haiku" : /sonnet/.test(id) ? "Sonnet" : /opus/.test(id) ? "Opus" : id);

export function usageReply(): Reply {
  const u = readUsage();
  const now = Date.now() / 1000;
  const windows = Object.entries(u.windows)
    .filter(([, w]) => !w.resetsAt || w.resetsAt > now)
    .sort(([, a], [, b]) => b.utilization - a.utilization)
    .map(([name, w]) => `• ${windowName(name)}: *${Math.round(w.utilization * 100)}%* (resets ${resetTime(w.resetsAt)})`);
  if (!windows.length && !isLimited(u)) return { text: "📊 No usage reading yet: it comes with Genesis's next reply." };
  const head = isLimited(u) ? `⛔️ *Usage limit reached*, back ${resetTime(u.limitedUntil)}.` : `📊 *Claude usage*`;
  const wait = employeesShouldWait(u);
  return {
    text: [head, ...windows, "", `Genesis is thinking with ${model(modelFor(config.model, u))}.`, wait ? `⏸ ${wait}` : "The crew is working normally."].join("\n"),
  };
}

export function employeesReply(): Reply {
  const lines: string[] = [];
  const buttons: Buttons = [];
  for (const e of readEmployees()) {
    const last = listRuns(e.id, 1)[0];
    const scheduled = e.enabled !== false && Boolean(e.schedule) && e.schedule!.kind !== "manual";
    let status = last
      ? `${last.status === "running" ? "⏳ working now" : last.status === "queued" ? "⏳ waiting its turn" : last.summary ?? last.status} (${ago(last.endedAt ?? last.queuedAt)})`
      : "hasn't worked yet";
    if (last?.note) status += `\n✅ ${last.note}`;
    // A run that didn't finish, with no retry coming: say what happens next, so it doesn't read as stuck.
    if (last && ["failed", "interrupted", "over_budget"].includes(last.status) && !/Trying again/.test(last.summary ?? "")) {
      status += scheduled ? `\nNext run ${when(e)}, or tap ▶️ below to run it now.` : "\nAsk again to have another go.";
    }
    lines.push(`*${e.name}*${e.enabled === false ? " (paused)" : ""} · ${when(e)}\n${status}`);
    if (scheduled) buttons.push([{ text: `▶️ Run ${e.name} now`, data: `er:${e.id}` }]);
  }
  for (const [key, b] of Object.entries(BUILT_INS) as [keyof typeof BUILT_INS, (typeof BUILT_INS)[keyof typeof BUILT_INS]][]) {
    const last = listRuns(b.id, 1)[0];
    lines.push(`*${b.name}* (built in)${builtinEnabled(key) ? "" : " · switched off"}\n${last ? `${last.summary} (${ago(last.endedAt)})` : "nothing to report"}`);
  }
  const intro = readEmployees().length ? "" : "Your crew is empty: add members in the dashboard.\n\n";
  return {
    text: `👥 *Your crew*\n\n${intro}${lines.join("\n\n")}\n\nTo give one a task, just ask: "ask the research analyst to…"`,
    buttons,
  };
}

export function waitingReply(): Reply {
  const pending = pendingProposals();
  if (!pending.length) return { text: "✅ Nothing is waiting for your yes." };
  return {
    text: `🙋 *Waiting for your yes* (${pending.length})\n\n${pending.map(({ run, proposal }, i) => `${i + 1}. *${run.employee}* asks: ${proposal.question ?? proposal.detail}${proposal.question ? `\n_${proposal.detail}_` : ""}`).join("\n\n")}`,
    buttons: pending.map(({ run, proposal }, i) => [
      { text: `✅ Approve ${pending.length > 1 ? i + 1 : ""}`.trim(), data: `ea:${run.id}:${proposal.id}` },
      { text: `✖️ Decline ${pending.length > 1 ? i + 1 : ""}`.trim(), data: `ed:${run.id}:${proposal.id}` },
    ]),
  };
}

export function healthReply(): Reply {
  const since = Date.now() - 86_400_000;
  const open = recentProblems(200).filter((p) => Date.parse(p.at) > since && !p.resolved).reverse();
  const u = busiest();
  const lines = [
    "🩺 *Genesis health*",
    `• Engine: running (${model(modelFor(config.model))})`,
    `• Claude usage: ${isLimited() ? "limit reached" : u ? `${u.percent}% of ${windowName(u.name)}` : "no reading yet"}`,
    `• Scheduled work: ${employeesShouldWait() ? "paused for usage" : "running normally"}`,
  ];
  if (!open.length) lines.push("", "Nothing's gone wrong in the last day.");
  else lines.push("", `*In the last day* (${open.length}):`, ...open.slice(0, 5).map((p) => `• ${ago(p.at)}: ${p.summary}`));
  return { text: lines.join("\n") };
}

export function helpReply(): Reply {
  return {
    text:
      `Talk to me here like you would at the Mac: type or send a voice note.\n\n` +
      COMMANDS.filter((c) => c.command !== "help").map((c) => `/${c.command}: ${c.description.toLowerCase()}`).join("\n"),
  };
}

/** A command's reply, or null if it isn't one (then it goes to Genesis as a normal message). */
export function commandReply(name: string): Reply | null {
  switch (name) {
    case "usage":
      return usageReply();
    case "crew":
    case "employees": // the old name still works
      return employeesReply();
    case "waiting":
      return waitingReply();
    case "health":
      return healthReply();
    case "stop": {
      const names = currentRuns().map((r) => readEmployees().find((e) => e.id === r.employeeId)?.name ?? r.employeeId);
      void stopCrew();
      return { text: names.length ? `🛑 Stopping the crew: ${names.join(", ")}. Scheduled jobs still come round at their next time.` : "🛑 The crew wasn't working on anything. The queue is cleared." };
    }
    case "help":
      return helpReply();
    default:
      return null;
  }
}

