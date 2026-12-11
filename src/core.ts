/**
 * Genesis engine for the Mac app. Speaks newline-delimited JSON over stdio.
 *
 * In (from the app):
 *   {"t":"ask","text":"...","channel":"voice"|"text"}
 *   {"t":"command","text":"...","followUp":bool,"mention":bool}  something said to Genesis (the app did wake word + end of turn); "" = just the name.
 *                                                 followUp = said without the name right after a reply: Genesis may decide it wasn't meant for it
 *                                                 mention = the name came mid-sentence (the whole sentence is sent): the same, if it was said about Genesis
 *   {"t":"approve","id":"...","decision":"allow"|"deny"|"always"}
 *   {"t":"played","id":"..."}                    a "play" finished (or was stopped)
 *   {"t":"preview","text":"..."}                 say this with the current voice settings (Settings page)
 *   {"t":"runEmployee","id":"...","task":"..."}  run this employee now (task "" = its usual job)
 *   {"t":"employeeDecision","run":"...","proposal":"...","decision":"approve"|"decline","why"?:"..."}  an employee's request
 *   {"t":"showBrowser","member":"..."}                            Crew page: open a member's own browser visibly (to sign it in) → {"t":"crewNote","text"}
 *   {"t":"recording","id":"...","dir":"..."}                    Teach by watching finished: write it up as a draft routine
 *   {"t":"routineSave","id":"...","title"?,"when"?,"inputs"?,"steps"?}   the owner saved a routine (with edits)
 *   {"t":"routineDiscard","id":"..."}                          discard a draft or delete a routine
 *   {"t":"offerAnswer","id":"...","answer":"yes"|"later"|"no"}  an offer from the crew: do it, not now (3 days), or never
 *   {"t":"stopCrew"}                                            Stop the Crew (Crew page, menu bar): everything halts now → {"t":"crewStopped","text"}
 *   {"t":"playbookAdd","member":"...","text":"..."}            Crew page: a "how you like it" rule written by the owner
 *   {"t":"playbookEdit","member":"...","rule":"...","text":"..."}
 *   {"t":"playbookRemove","member":"...","rules":["..."],"restore"?:[Rule]}   ✕ on a rule, or Undo on something just learned
 *   {"t":"projectPlan","goal":"..."}             Projects page: plan this goal (a draft; nothing runs)
 *   {"t":"projectApprove","id":"...","title"?:"...","steps"?:[{id?,memberId?,hire?,task,deliverable}]}  start it (with edits)
 *   {"t":"projectCancel"|"projectStop","id":"..."}   {"t":"projectAnswer","id":"...","step":"...","answer":"..."}
 *   {"t":"projectRetry"|"projectSkip","id":"...","step":"..."}   {"t":"projectContinue","id":"..."}
 *   {"t":"projectChange","id":"...","change":"...","step"?:"..."}   a hand-off reviewed: carry on, or redo it with a change
 *   {"t":"permissionsChanged"}                   data/allowed.json was edited: reload the session (keeps the conversation)
 *   {"t":"interrupt"}  {"t":"stopSpeaking"}  {"t":"reset"}  {"t":"settingsChanged"}  {"t":"boot","ear":bool}
 *   {"t":"attending","on":bool}                  you're talking to Genesis: reminders and alerts wait until you're done
 *   {"t":"mute","minutes"?:n,"until"?:"day"}     mute Genesis's voice (for n minutes, the rest of the day, or until unmuted)   {"t":"unmute"}
 *
 * Out (to the app):
 *   {"t":"ready","session":"..."|null}
 *   {"t":"state","s":"booting"|"idle"|"transcribing"|"thinking"|"speaking"}
 *   {"t":"voice","on":bool}                        Genesis's voice started/stopped
 *   {"t":"muted","on":bool,"until"?:"...","label":"until 3:40 PM"}   muted or unmuted (also at start-up, and when a timed mute ends)
 *   {"t":"play","id":"...","path":"...","text":"..."}  play this sentence's audio, then reply {"t":"played","id":"..."}
 *   {"t":"stopAudio"}                              stop playing now
 *   {"t":"look","id":"..."}                        screenshot the main display → {"t":"looked","id","path","width","height"} or {"error"}
 *   {"t":"act","id":"...","action":"click|double_click|right_click|type|key|scroll|move", x, y, text, keys, dx, dy}
 *                                                  → {"t":"acted","id","ok"} (the dot pointer flies there first)
 *                                                  also "press" / "set_text" with {"element": n} from the list below
 *   {"t":"elements","id":"...","app"?:"..."}       the front app's controls → {"t":"elementsList","id","app","elements":[{n,role,label,x,y}]}
 *   {"t":"ignored","text":"..."}                   a follow-up Genesis decided wasn't meant for it (it stays silent)
 *   {"t":"heard","text":"..."}                     what was said to Genesis
 *   {"t":"delta","text":"..."}                     streamed reply text
 *   {"t":"tool","detail":"..."}                    a tool Genesis is using
 *   {"t":"approval","id":"...","detail":"...","why":"..."}
 *   {"t":"employeeRun","id":"...","employee":"...","status":"..."}  an employee's run was queued, started or finished
 *   {"t":"project","id":"...","status":"..."}       a project changed (the Projects page reloads)
 *   {"t":"projectNote","id"?:"...","text":"..."}    the result of a Projects page action, in words
 *   {"t":"playbook","member":"..."}                  a member's playbook changed (reload it)
 *   {"t":"lesson","member":"...","text":"...","added":[ids],"replaced":[Rule]}   learned from feedback: show it, with Undo
 *   {"t":"usage","percent":25,"window":"5-hour","resets":"3am","limited":false,"lighter":false}  the Claude plan's usage
 *   {"t":"done","ok":true,"secs":3.2}
 *   {"t":"error","message":"..."}
 */
import { createInterface } from "node:readline";
import { randomUUID } from "node:crypto";
import type { CanUseTool, PermissionResult } from "@anthropic-ai/claude-agent-sdk";
import { Brain, type ImageInput } from "./brain.js";
import { config, DATA, paths, refreshConfig, TEST } from "./config.js";
import type { Channel } from "./persona.js";
import { describeTool, sweep } from "./util.js";
import { Speaker } from "./voice/speaker.js";
import { isMuted, mute, muteLabel, muteState, onMuteChange, parseMute, unmute, type MuteFor } from "./mute.js";
import { startVoice, voiceInstalled } from "./voice/tts.js";
import { summariseFinishedDays } from "./days.js";
import { briefingDue, idleSeconds, markBriefed, markReviewed, reviewDue, takeDueReminders } from "./proactive.js";
import { writeWeeklyReview } from "./week.js";
import { writeCarryOver } from "./carryover.js";
import { COMMANDS, commandReply } from "./phone.js";
import { problem, report } from "./health.js";
import { readyForScheduledWork } from "./employees.js";
import { dayOf, transcriptPath } from "./tools/day.js";
import { busiest, employeesShouldWait, isLimited, onUsage, readUsage, resetTime, takeWarning, usageConfig, windowName, type Usage } from "./usage.js";
import { answerStep, approveProject, cancelProject, changeStep, readProject, continueProject, onProjectUpdate, planProject, retryStep, skipStep, startProjects, stopProject, type StepEdit } from "./projects.js";
import { currentRuns, onCrewWorking, stopCrew } from "./employees.js";
import { showBrowser } from "./browser.js";
import { acceptOffer, dismissOffer, offersDue, offersLine, onOffersUpdate, scanForOffers, snoozeOffer } from "./offers.js";
import { discardRoutine, draftRoutine, keepRoutine, onRoutineUpdate } from "./routines.js";
import { builtinEnabled, decideProposal, enqueue, findRun, isBuiltIn, listRuns, markNotified, pendingProposals, recordBuiltinRun, onRunUpdate, readEmployees, recoverRuns, scheduleTick, SCHEDULED_TASK, SUBMIT_GRANT, shouldNotify, type Run } from "./employees.js";
import { setDelegateTrigger } from "./tools/employees.js";
import { Telegram } from "./telegram.js";
import { greetingMemory, hoursSince, lastActivity, recentGreetings } from "./recent.js";
import { watchEveryMinutes, watchOnce, type Check } from "./watch.js";
import { checkInbox, inboxEveryMinutes, inboxHours } from "./inbox.js";
import { attachApp, fromApp } from "./bridge.js";
import { shareScreenshotsWith } from "./tools/screen.js";
import { allowAlways, alwaysAllowed } from "./permissions.js";
import { appendFileSync, mkdirSync } from "node:fs";
import { dirname } from "node:path";
import { keepDays, sweepImages } from "./images.js";
import { tidier } from "./tidy.js";
import { careerDue, runCareer } from "./career/agent.js";
import { decide as careerDecide, digest as careerDigest } from "./career/digest.js";
import { addResume, findResume, readResumes, removeResume, renameResume, setDefaultResume } from "./career/resumes.js";
import { updateJob } from "./career/store.js";
import { buildBio, changeBio, settleBio } from "./career/bio.js";
import { answerAbout, addAbout, buildAbout, changeAbout, ABOUT_KIND_IDS, type AboutKind } from "./career/about.js";
import { addCompanyByHand, draftNote, editCompany, editPerson, removeCompany, COMPANY_STATUSES, type CompanyStatus } from "./career/companies.js";
import { decideCompany, findPeople, onCareerChange, runCompanyScout } from "./tools/career.js";
import { readReminders, writeReminders } from "./tools/reminders.js";
import { cancelFollowUps, checkFollowUps, followUpNote, onFollowUpsChange, type FollowUp } from "./followups.js";
import { onCrewChange } from "./tools/crew.js";
import { askedForYes, saidYes } from "./confirm.js";
import { chromeAccess, chromeProfiles } from "./chrome.js";
import { addRule, describeLesson, editRule, onLesson, removeRules } from "./playbook.js";

type Out =
  | { t: "ready"; session: string | null }
  | { t: "crewWorking"; n: number }
  | { t: "muted"; on: boolean; until?: string; label: string }
  | { t: "state"; s: "booting" | "idle" | "transcribing" | "thinking" | "speaking" }
  | { t: "voice"; on: boolean }
  | { t: "play"; id: string; path: string; text: string }
  | { t: "stopAudio" }
  | { t: "look"; id: string }
  | { t: "elements"; id: string; app?: string }
  | { t: "text"; id: string; app?: string; window?: string }
  | { t: "windows"; id: string; app?: string }
  | { t: "tidied"; id: unknown; text: string; tidied: boolean; why?: string }
  | { t: "show"; [k: string]: unknown }
  | { t: "act"; id: string; action: string; [k: string]: unknown }
  | { t: "ignored"; text: string }
  | { t: "heard"; text: string }
  | { t: "delta"; text: string }
  | { t: "tool"; detail: string }
  | { t: "approval"; id: string; detail: string; why?: string }
  | { t: "approvalClosed"; id: string }
  | { t: "employeeRun"; id: string; employee: string; status: string }
  | { t: "project"; id: string; status: string }
  | { t: "projectNote"; id?: string; text: string }
  | { t: "career" }
  | { t: "followups" }
  | { t: "careerNote"; text: string; error?: boolean }
  | { t: "careerReading"; path: string; on: boolean }
  | { t: "playbook"; member: unknown }
  | { t: "crewStopped"; text: string }
  | { t: "routine"; id: string; status: string; title: string }
  | { t: "offers" }
  | { t: "crew" }
  | { t: "lesson"; member: string; text: string; added: string[]; replaced: unknown[] }
  | { t: "usage"; percent: number; window: string; resets: string; limited: boolean; lighter: boolean }
  | { t: "done"; ok: boolean; secs: number }
  | { t: "error"; message: string };

// stdout belongs to the protocol: route stray console output to stderr.
console.log = console.info = console.warn = (...a: unknown[]) => process.stderr.write(a.join(" ") + "\n");
const log = (dir: string, msg: unknown) => {
  const m = msg as { t?: string; text?: string };
  if (m.t === "delta") return; // too chatty
  process.stderr.write(`${new Date().toISOString().slice(11, 23)} ${dir} ${JSON.stringify(msg).slice(0, 300)}\n`);
};
const send = (msg: Out) => {
  log("->", msg);
  process.stdout.write(JSON.stringify(msg) + "\n");
};

const brain = new Brain();
const speaker = new Speaker();

attachApp((msg) => send(msg as Out));

// The app plays Genesis's voice itself, so its mic can cancel the echo and the face can move with the sound.
const playing = new Map<string, () => void>();
speaker.player = {
  play: (path, text) =>
    new Promise((resolve) => {
      const id = randomUUID();
      // If the app never answers (or there is no app, as in the test scripts), don't hang: allow the sentence's length.
      const timer = setTimeout(() => playing.get(id)?.(), 4000 + text.split(/\s+/).length * 600);
      playing.set(id, () => {
        clearTimeout(timer);
        playing.delete(id);
        resolve();
      });
      send({ t: "play", id, path, text });
    }),
  stop: () => {
    send({ t: "stopAudio" });
    for (const done of [...playing.values()]) done();
  },
};
let busy = false;
let turnId = 0;
let stoppedTurn = 0; // turns up to this id were stopped on purpose: their abort isn't an error
const pending = new Map<string, (decision: string) => void>();

// ---------- When Genesis may speak up on its own ----------

/** The app says when you're talking to Genesis (a turn is open, from its name until the request is sent). */
let attending = false;
/** When Genesis last stopped talking: it leaves a moment for your reply before bringing up anything new. */
let spokeAt = 0;
const REPLY_WINDOW_MS = 8_000;

/** Genesis may bring something up by itself (a reminder, an alert, a report): it isn't busy or talking, you aren't
 *  mid-sentence with it, and it isn't waiting for your reply to what it just said. */
function quietMoment(): boolean {
  return !busy && !speaker.speaking && !attending && Date.now() - spokeAt > REPLY_WINDOW_MS;
}

// Muted (meetings): nothing is spoken. Muting cuts off anything being said; the app shows a small mark on the dots.
speaker.muted = isMuted;
const sendMuted = () => {
  const m = muteState();
  send({ t: "muted", on: m.on, until: m.until, label: muteLabel(m) });
};
onMuteChange((m) => {
  if (m.on) speaker.stop();
  sendMuted();
  process.stderr.write(`mute: ${m.on ? `on ${muteLabel(m)}` : "off"}\n`);
});

speaker.onSpeakingChange = (speaking) => {
  if (!speaking) spokeAt = Date.now();
  send({ t: "voice", on: speaking }); // exactly when sound is coming out: the app's listener goes deaf
  if (speaking) send({ t: "state", s: "speaking" });
  else if (!busy) send({ t: "state", s: "idle" });
};

// ---------- Read back, then yes: the gate for things that go out in the owner's name ----------

/** Sending email and changing the calendar: only after Genesis asked (its read-back) and the owner said yes. */
const CONFIRM_FIRST = new Set(
  ["Gmail__send_message", "Gmail__reply", "Gmail__forward", "Google_Calendar__create_event", "Google_Calendar__update_event",
   "Google_Calendar__respond_to_event"].map((t) => `mcp__claude_ai_${t}`),
);
CONFIRM_FIRST.add("mcp__genesis__approve_crew_action"); // a crew member's email/booking: same rule as Genesis's own
CONFIRM_FIRST.add("mcp__genesis__approve_project"); // starting a project: the plan read back, then a yes
CONFIRM_FIRST.add("mcp__genesis__apply_crew_change"); // making, changing or removing a crew member: the draft read back, then a yes
const exchange = { asked: "", answer: "" }; // Genesis's last reply, and what the owner said to it

function confirmGate(next: CanUseTool): CanUseTool {
  return async (toolName, input, options) => {
    if (!CONFIRM_FIRST.has(toolName)) return next(toolName, input, options);
    if (askedForYes(exchange.asked) && saidYes(exchange.answer)) return { behavior: "allow", updatedInput: input };
    return {
      behavior: "deny",
      message: `Not yet: read it back to ${config.owner} in one sentence (what, when, who it goes to), end with a question, and do it only after a plain yes. ` +
        `If they already said yes, their answer wasn't a clear one (or your last message wasn't a question): ask once more as a yes/no question.`,
    };
  };
}

const approve: CanUseTool = (toolName, input, { signal }) =>
  new Promise<PermissionResult>((resolve) => {
    // "Always" means this kind of action is fine from now on, not just this exact one.
    if (alwaysAllowed(toolName)) return resolve({ behavior: "allow", updatedInput: input });
    const id = randomUUID();
    const finish = (decision: string) => {
      if (!pending.delete(id)) return;
      send({ t: "approvalClosed", id }); // answered (by click or by voice): put the card away
      if (decision === "allow") resolve({ behavior: "allow", updatedInput: input });
      else if (decision === "always") {
        // Remembered in data/allowed.json only (Settings → Permissions can revoke it), not in the session as well.
        allowAlways(toolName);
        resolve({ behavior: "allow", updatedInput: input });
      }
      else resolve({ behavior: "deny", message: `${config.owner} declined this action.` });
    };
    pending.set(id, finish);
    signal.addEventListener("abort", () => finish("deny"));
    send({
      t: "approval",
      id,
      detail: describeTool(toolName, input),
      why: typeof input.description === "string" ? input.description : undefined,
    });
    speaker.say("Shall I go ahead?"); // answerable out loud: "yes", "send it", "no"…
  });

/** One line per finished turn in data/history.jsonl: what the dashboard's History shows. */
function record(entry: Record<string, unknown>) {
  try {
    appendFileSync(paths.history, JSON.stringify({ id: randomUUID(), at: new Date().toISOString(), ...entry }) + "\n");
  } catch (err) {
    process.stderr.write(`history write failed: ${(err as Error).message}\n`);
  }
}

const FOLLOW_UP =
  "[follow-up: heard right after you spoke, without your name. If it isn't meant for you (TV, video, other people, background), " +
  "your whole reply must be exactly [ignore], with no other words, so you stay silent. If it is for you, just answer; don't remark on whether it was meant for you.]";

const MENTION =
  "[your name came up mid-sentence, not at the start. If they were talking about you to someone else rather than to you, " +
  "your whole reply must be exactly [ignore], with no other words, so you stay silent. If it is for you, just answer; don't remark on how you were addressed.]";

/** Reactions on Telegram since Genesis last answered: told to it with the next message, as light context. */
const reactionNotes: string[] = [];

/** A short quote of a message for a note: its first 160 characters, on one line. */
const excerpt = (t: string) => {
  const one = t.replace(/\s+/g, " ").trim();
  return one.length > 160 ? `${one.slice(0, 160)}…` : one;
};

/**
 * An emoji reaction on one of Genesis's Telegram messages that isn't an answer (telegram.ts handles those), kept quietly: the day's transcript (so the day summary and what Genesis learns see
 * what they liked), History, and a note with the next message.
 */
function telegramReaction(emoji: string, text: string | undefined) {
  const what = text ? `your message «${excerpt(text)}»` : "an older message of yours";
  reactionNotes.push(`${emoji} on ${what}`);
  record({ kind: "reaction", channel: "telegram", prompt: `Reacted ${emoji}`, reply: text ? excerpt(text) : "(an older message)", tools: [], references: [], secs: 0, ok: true });
  try {
    const file = transcriptPath(dayOf(new Date()));
    mkdirSync(dirname(file), { recursive: true });
    appendFileSync(file, JSON.stringify({ at: new Date().toISOString(), text: `(reacted ${emoji} on Telegram to ${text ? `Genesis's message «${excerpt(text)}»` : "an older message from Genesis"})`, by: "you", to: "genesis" }) + "\n");
  } catch {}
}

async function ask(
  text: string,
  channel: Channel,
  {
    keepSpeech = false,
    followUp = false,
    mention = false,
    canUseTool = approve,
    images = [],
  }: { keepSpeech?: boolean; followUp?: boolean; mention?: boolean; canUseTool?: CanUseTool; images?: ImageInput[] } = {},
): Promise<string> {
  exchange.answer = text.replace(/^\[via Telegram\]\s*/, "");
  // Reactions since the last turn ride along as context (not for a [boot] greeting, which says one thing and stops).
  if (reactionNotes.length && !text.startsWith("[boot]")) {
    const notes = reactionNotes.splice(0).slice(-8);
    text = `${text}\n[since your last turn, ${config.owner} reacted on Telegram: ${notes.join("; ")}. Light feedback on what they liked or didn't: keep it in mind, don't reply to it.]`;
  }
  setDelegateTrigger(text.startsWith("[via Telegram]") ? "telegram" : channel === "voice" ? "voice" : "chat");
  if (busy) {
    stoppedTurn = turnId;
    await brain.interrupt();
  }
  const turn = ++turnId;
  busy = true;
  refreshConfig();
  if (!keepSpeech) speaker.stop();
  speaker.enabled = channel === "voice";
  send({ t: "state", s: "thinking" });
  const started = Date.now();
  let replying = false;
  // A greeting is said once: anything after its background tool calls (setting reminders) is dropped, not repeated.
  const greeting = text.startsWith("[boot]");
  let saidHello = false;
  let spoken = "";
  // A follow-up might not be for Genesis at all: hold the first words back until we know it isn't "[ignore]".
  let held: string | undefined = followUp || mention ? "" : undefined;
  let ignored = false;
  const out = (d: string) => {
    if (!replying && speaker.enabled && !isMuted()) {
      replying = true;
      send({ t: "state", s: "speaking" }); // the speaker may already be busy (boot lines), so it won't announce this itself
    }
    send({ t: "delta", text: d });
    speaker.push(d);
  };
  try {
    const res = await brain.ask(followUp ? `${FOLLOW_UP}\n${text}` : mention ? `${MENTION}\n${text}` : text, channel, {
      onText: (d) => {
        if (ignored || (greeting && saidHello)) return;
        spoken += d;
        if (held !== undefined) {
          held += d;
          const start = held.trimStart();
          if (start.length < 8 && "[ignore]".startsWith(start.toLowerCase())) return; // could still become [ignore]
          if (start.toLowerCase().startsWith("[ignore")) {
            ignored = true;
            return;
          }
          d = held;
          held = undefined;
        }
        out(d);
      },
      onTool: (name, input) => {
        if (greeting && spoken.trim()) saidHello = true;
        send({ t: "tool", detail: describeTool(name, input) });
      },
      canUseTool: confirmGate(canUseTool),
    }, images);
    if (greeting) res.text = spoken.trim();
    exchange.asked = res.text;
    if (held && !ignored) out(held);
    speaker.flush();
    if (ignored) {
      send({ t: "ignored", text });
      send({ t: "done", ok: true, secs: (Date.now() - started) / 1000 });
      return "";
    }
    if (res.ok || res.text) {
      const briefing = text.startsWith("[boot]");
      const review = text.startsWith("[weekly review]");
      const report = text.match(/^\[crew report: ([^\]]+)\]/)?.[1];
      record({
        kind: briefing || review ? "briefing" : report ? "alert" : "chat",
        channel,
        prompt: briefing ? "Start-up briefing" : review ? "Weekly review" : report ? `Report from ${report}` : text,
        reply: res.text,
        tools: res.tools,
        references: res.references,
        secs: Math.round((Date.now() - started) / 100) / 10,
        ok: res.ok,
        stopped: stoppedTurn >= turn,
      });
    }
    if (!res.ok && stoppedTurn < turn) {
      send({ t: "error", message: res.text });
      problem("genesis", `Couldn't answer: ${res.text.slice(0, 160)}`, `Asked (${channel}): ${text.slice(0, 600)}`);
    }
    send({ t: "done", ok: res.ok, secs: (Date.now() - started) / 1000 });
    return res.text;
  } catch (err) {
    speaker.stop();
    if (stoppedTurn < turn) send({ t: "error", message: (err as Error).message });
    problem("genesis", `Something broke while answering: ${(err as Error).message.slice(0, 160)}`, `${text.slice(0, 600)}\n\n${(err as Error).stack ?? ""}`);
    send({ t: "done", ok: false, secs: (Date.now() - started) / 1000 });
    return "Something went wrong on my side. Try again.";
  } finally {
    busy = false;
    await speaker.idle();
    if (!busy) send({ t: "state", s: "idle" });
  }
}

// ---------- Boot sequence (JARVIS-style, but every line is a real check) ----------

async function boot(_ear: boolean) {
  // Start-up checks happen silently; Genesis only says a short hello with anything that actually matters.
  markBriefed(); // start-up counts as today's briefing
  if (!config.bootSequence || isMuted()) return; // muted: no spoken hello
  const greetings = recentGreetings();
  // Greeted in the last few hours (a restart, or the Mac woke up): come back quietly.
  if (hoursSince(greetings.length ? Date.parse(greetings[greetings.length - 1].at) : undefined) < 3) return;
  await briefing(greetingMemory(greetings));
}

/** The start-up hello / morning briefing, with what the crew did overnight that nobody's been told about yet. */
async function briefing(memory: string) {
  const since = Date.now() - 16 * 3_600_000;
  const untold = listRuns(undefined, 60).filter(
    (r) => !isBuiltIn(r.employeeId) && !r.notified && r.endedAt && Date.parse(r.endedAt) > since && r.trigger !== "test",
  );
  const waiting = pendingProposals();
  const lines = [
    ...untold.map((r) => `- ${r.employee}${r.task === SCHEDULED_TASK ? "" : ` (asked: ${r.task.slice(0, 80)})`}: ${r.summary ?? r.status}`),
    ...waiting.map(({ run, proposal }) => `- ${run.employee} is waiting for ${config.owner}'s yes: ${proposal.detail}`),
  ];
  const crew = lines.length
    ? `\n[Your crew since last night (${config.owner} hasn't heard these yet):\n${lines.join("\n")}\n` +
      `If one of them matters most today (a reply needed, something waiting for a yes), mention it in a few words as part of the hello; ` +
      `otherwise just say the crew has reports in the dashboard. Don't list them.]`
    : "";
  for (const r of untold) markNotified(r); // about to be told (or pointed to) in the hello
  const offers = offersLine();
  await ask(`[boot]${memory}${crew}${offers ? `\n${offers}` : ""}`, "voice");
  await silentReminders();
}

/**
 * After the hello, a separate silent turn sets a heads-up before today's remaining events. It used to be part of
 * the hello, and when Genesis did it before saying hello, its note about it was spoken as the greeting.
 */
async function silentReminders() {
  if (busy) return;
  busy = true;
  try {
    await brain.ask(
      `[silent: nothing you write here is shown or spoken. Check reminders, then use remind to set a heads-up 10 minutes before each of ` +
        `today's remaining timed calendar events that doesn't have one yet. Reply with just "ok".]`,
      "text",
      { canUseTool: confirmGate(approve) },
    );
  } catch (err) {
    process.stderr.write(`reminders after hello: ${(err as Error).message}\n`);
  } finally {
    busy = false;
  }
}

// ---------- Voice commands ----------

const ACKS = ["Yes?", "I'm listening.", "Go ahead.", "At your service.", "Mm-hmm?"];

/** "Genesis, stop" and friends: go quiet, no reply. */
const HUSH = /^(?:ok(?:ay)?[,\s]+)?(?:stop(?: it| talking| there)?|quiet|be quiet|shh+|shush|hush|enough|that's enough|never ?mind|cancel|hold on|wait|pause|shut up)[.!]*$/i;

/** The app heard something addressed to Genesis and decided the turn is over. */
/** Answers to "Shall I go ahead?" said out loud. */
const YES = /^(?:yes|yeah|yep|yup|sure|ok(?:ay)?|go ahead|go for it|do it|send it|send|approve(?:d)?|allow(?: it)?|please do|confirm(?:ed)?|that's fine|fine)\b/i;
const NO = /^(?:no|nope|nah|don't|do not|cancel|deny|not yet|hold off|leave it)\b/i;

function command(text: string, followUp: boolean, mention = false) {
  if (pending.size) {
    const said = text.trim().replace(/^(?:genesis|jenesis)[,.!\s]*/i, "");
    if (YES.test(said)) return void [...pending.values()].pop()?.("allow");
    if (NO.test(said)) {
      for (const finish of [...pending.values()]) finish("deny");
      return;
    }
  }
  const muting = parseMute(text);
  if (muting) return muteByVoice(text, muting);
  if (HUSH.test(text.trim())) {
    speaker.stop();
    for (const finish of pending.values()) finish("deny");
    stoppedTurn = turnId;
    brain.interrupt();
    send({ t: "state", s: "idle" });
    return;
  }
  if (!text) {
    // Just the name: answer instantly without a model round trip; the app then holds the conversation open.
    speaker.enabled = true;
    speaker.say(ACKS[Math.floor(Math.random() * ACKS.length)]);
    return;
  }
  send({ t: "heard", text });
  return ask(text, "voice", { followUp, mention });
}

/** "Genesis, mute (for an hour)" / "unmute": done straight away, shown on screen; only unmuting says something. */
function muteByVoice(text: string, how: { unmute: true } | { mute: MuteFor }) {
  speaker.stop();
  send({ t: "heard", text });
  const line = "unmute" in how ? (isMuted() ? `${unmute().replace(/\.$/, "")}: I'm back.` : "I wasn't muted.") : `${mute(how.mute)} Say “Genesis, unmute” to have me back.`;
  send({ t: "delta", text: line });
  record({ kind: "chat", channel: "voice", prompt: text, reply: line, tools: [], references: [], secs: 0, ok: true });
  if ("unmute" in how) {
    speaker.enabled = true;
    speaker.say("I'm back.");
  }
  send({ t: "done", ok: true, secs: 0 });
  if (!busy && !speaker.speaking) send({ t: "state", s: "idle" });
}

async function handle(msg: any) {
  switch (msg.t) {
    case "ask":
      return ask(String(msg.text ?? ""), msg.channel === "voice" ? "voice" : "text");
    case "looked":
    case "acted":
    case "elementsList":
    case "screenText":
    case "windowList":
    case "ownerIdleIs":
      fromApp(msg);
      return;
    case "played":
      return playing.get(String(msg.id))?.();
    case "preview": // Settings: hear the chosen voice
      speaker.stop();
      speaker.enabled = true;
      return speaker.say(String(msg.text ?? "Hello, I'm Genesis."), true);
    case "command":
      return command(String(msg.text ?? "").trim(), Boolean(msg.followUp), Boolean(msg.mention));
    case "approve":
      return pending.get(String(msg.id))?.(String(msg.decision));
    case "interrupt":
      stoppedTurn = turnId;
      speaker.stop();
      for (const finish of pending.values()) finish("deny");
      return brain.interrupt();
    case "stopSpeaking":
      return speaker.stop();
    case "reset":
      return brain.reset();
    case "attending": // you're talking to Genesis (or stopped): nothing it brings up by itself interrupts you
      attending = Boolean(msg.on);
      return;
    case "dictating": // dictation started: get the clean-up ready while they talk
      return tidier.warm();
    case "tidy": { // dictation finished: tidy the words before the app pastes them (raw if slow, off or offline)
      const r = await tidier.tidy(String(msg.text ?? ""), msg.app ? String(msg.app) : undefined);
      process.stderr.write(`dictation: ${r.tidied ? "tidied" : `raw (${r.why})`} in ${r.ms} ms\n`);
      return send({ t: "tidied", id: msg.id, text: r.text, tidied: r.tidied, why: r.why });
    }
    case "careerImport": { // Career page: a resume to add as a version (reading one takes about a minute)
      const path = String(msg.path ?? "");
      send({ t: "careerReading", path, on: true });
      try {
        const r = await addResume(path, msg.name ? String(msg.name) : undefined);
        send({ t: "career" });
        return send({ t: "careerNote", text: `Added “${r.name}”: ${r.facts.experience.length} roles, ${r.facts.skills.length} skills. Check it on Profile.` });
      } catch (err) {
        return send({ t: "careerNote", text: (err as Error).message, error: true });
      } finally {
        send({ t: "careerReading", path, on: false });
      }
    }
    case "careerResume": { // Career page → Profile: rename, make default, or remove a resume version
      const id = String(msg.id ?? ""), op = String(msg.op ?? "");
      const text = op === "rename" ? renameResume(id, String(msg.name ?? "")) : op === "default" ? setDefaultResume(id) : op === "remove" ? removeResume(id) : "";
      send({ t: "career" });
      return send({ t: "careerNote", text });
    }
    case "careerJobResume": { // Career page: the resume version to apply to a job with
      const r = findResume(String(msg.resume ?? ""));
      if (!r) return send({ t: "careerNote", text: "That resume isn't there any more.", error: true });
      updateJob(String(msg.id), { resume: r.id, resumePicked: true });
      send({ t: "career" });
      return send({ t: "careerNote", text: `Applications for that job will use “${r.name}”.` });
    }
    case "careerRun": // Career page: look for jobs now
      void careerNow("dashboard");
      return;
    case "careerCompany": { // Career page → Companies: a decision, find the people, or a note to one of them
      const id = String(msg.id ?? ""), what = String(msg.what ?? "");
      if (what === "people") return send({ t: "careerNote", text: findPeople(id) });
      if (what === "draft") {
        const person = String(msg.person ?? "");
        send({ t: "careerNote", text: `Writing a note to ${person}…` });
        draftNote(id, person)
          .then(() => { send({ t: "career" }); send({ t: "careerNote", text: `The note to ${person} is ready. Genesis doesn't send it: copy it or open it in Mail.` }); })
          .catch((err) => send({ t: "careerNote", text: (err as Error).message, error: true }));
        return;
      }
      if (!COMPANY_STATUSES.includes(what as CompanyStatus)) return;
      return send({ t: "careerNote", text: decideCompany(id, what as CompanyStatus, msg.feedback ? String(msg.feedback) : undefined) });
    }
    case "careerCompanyEdit": { // Career page → Companies: the owner adds, edits or removes a company, or a person there
      const id = String(msg.id ?? ""), op = String(msg.op ?? "");
      const f = (msg.fields ?? {}) as Record<string, unknown>;
      const str = (k: string) => (f[k] === undefined ? undefined : String(f[k]));
      const said =
        op === "add" ? addCompanyByHand(id, str("name") ?? "", str("what") ?? "")
        : op === "edit" ? editCompany(id, { name: str("name"), what: str("what"), location: str("location"), fit: f.fit === undefined ? undefined : Number(f.fit), why: str("why"), applyHow: str("applyHow"), applyUrl: str("applyUrl"), notes: str("notes") })
        : op === "remove" ? removeCompany(id)
        : op === "person" ? editPerson(id, "save", String(msg.was ?? ""), { name: str("name") ?? "", title: str("title") ?? "", email: str("email"), linkedin: str("linkedin") })
        : op === "removePerson" ? editPerson(id, "remove", String(msg.was ?? ""))
        : "";
      send({ t: "career" });
      return said ? send({ t: "careerNote", text: said }) : undefined;
    }
    case "followUpCancel": // Home → Follow-ups: stop keeping one
      cancelFollowUps(String(msg.id ?? ""));
      return;
    case "reminderCancel": // the Genesis bar: call one off
      writeReminders(readReminders().filter((r) => r.id !== String(msg.id ?? "")));
      return;
    case "careerScout": // Career page → Companies: look now
      return send({ t: "careerNote", text: runCompanyScout() });
    case "careerAbout": { // Career page → About you: add, keep, change or remove an item, answer a question, or suggest from what Genesis knows
      const op = String(msg.op ?? "");
      if (op === "build") {
        send({ t: "careerNote", text: "Reading your resume, answers and what Genesis knows about you…" });
        buildAbout()
          .then((said) => { send({ t: "career" }); send({ t: "careerNote", text: said }); })
          .catch((err) => send({ t: "careerNote", text: (err as Error).message, error: true }));
        return;
      }
      if (op === "add" && ABOUT_KIND_IDS.includes(msg.kind as AboutKind)) addAbout({ kind: msg.kind as AboutKind, text: String(msg.text ?? "") }, "you", true);
      else if (op === "keep") changeAbout(String(msg.id), { confirmed: true });
      else if (op === "edit") changeAbout(String(msg.id), { text: String(msg.text ?? ""), confirmed: true });
      else if (op === "remove") changeAbout(String(msg.id), { remove: true });
      else if (op === "answer") answerAbout(String(msg.key), String(msg.value ?? ""));
      return send({ t: "career" });
    }
    case "careerBio": { // Career page → Profile (and setup): research the owner into a Wikipedia-style profile, mark it right, or say what's wrong
      const op = String(msg.op ?? "");
      if (op === "build") {
        const links = Array.isArray(msg.links) ? (msg.links as { label?: unknown; url?: unknown }[]).map((l) => ({ label: String(l.label ?? ""), url: String(l.url ?? "") })) : [];
        buildBio(links, () => send({ t: "career" }))
          .then((said) => { send({ t: "career" }); send({ t: "careerNote", text: said }); })
          .catch((err) => { send({ t: "career" }); send({ t: "careerNote", text: (err as Error).message, error: true }); });
        return send({ t: "career" });
      }
      if (op === "approve") changeBio({ approved: msg.on === true });
      else if (op === "corrections") changeBio({ corrections: String(msg.text ?? "").slice(0, 4000) });
      return send({ t: "career" });
    }
    case "careerJob": { // Career page: interested / save / skip (with an optional reason)
      const text = careerDecide(String(msg.id), String(msg.what), msg.feedback ? String(msg.feedback) : undefined);
      send({ t: "career" });
      return send({ t: "careerNote", text });
    }
    case "projectPlan": { // Projects page: plan a goal (a draft on the board; nothing runs until approved)
      const goal = String(msg.goal ?? "").trim();
      if (goal.length < 5) return send({ t: "projectNote", text: "Say a little more about the goal." });
      const p = await planProject(goal);
      return send({ t: "projectNote", id: p.id, text: p.status === "failed" ? p.error ?? "Couldn't plan it." : `Planned “${p.title}”. Check it, edit it, then approve.` });
    }
    case "projectApprove": {
      const edits = Array.isArray(msg.steps)
        ? { title: msg.title ? String(msg.title) : undefined, steps: msg.steps as StepEdit[], reviewHandoffs: typeof msg.reviewHandoffs === "boolean" ? msg.reviewHandoffs : undefined }
        : undefined;
      const r = approveProject(String(msg.id), edits);
      return send({ t: "projectNote", id: String(msg.id), text: typeof r === "string" ? r : `Started. ${r.steps[0].memberName} goes first.` });
    }
    case "projectCancel":
      return send({ t: "projectNote", id: String(msg.id), text: cancelProject(String(msg.id)) });
    case "projectStop":
      return send({ t: "projectNote", id: String(msg.id), text: stopProject(String(msg.id)) });
    case "projectAnswer":
      return send({ t: "projectNote", id: String(msg.id), text: answerStep(String(msg.id), String(msg.step), String(msg.answer ?? "")) });
    case "projectContinue":
      return send({ t: "projectNote", id: String(msg.id), text: continueProject(String(msg.id)) });
    case "projectChange":
      return send({ t: "projectNote", id: String(msg.id), text: changeStep(String(msg.id), String(msg.change ?? ""), msg.step ? String(msg.step) : undefined) });
    case "projectRetry":
      return send({ t: "projectNote", id: String(msg.id), text: retryStep(String(msg.id), String(msg.step)) });
    case "projectSkip":
      return send({ t: "projectNote", id: String(msg.id), text: skipStep(String(msg.id), String(msg.step)) });
    case "employeeDecision": // Employees page: Approve / Decline on something an employee asked for
      return void decideProposal(String(msg.run), String(msg.proposal), msg.decision === "approve" ? "approve" : "decline", String(msg.why ?? ""));
    case "showBrowser": {
      const id = String(msg.member);
      const text = await showBrowser(id, currentRuns().some((r) => r.employeeId === id)).catch((err) => `Couldn't open its browser: ${(err as Error).message}`);
      return send({ t: "crewStopped", text });
    }
    case "recording":
      return void draftRoutine(String(msg.dir ?? msg.id));
    case "routineSave": {
      const r = keepRoutine(String(msg.id), {
        ...(typeof msg.title === "string" ? { title: msg.title } : {}),
        ...(typeof msg.when === "string" ? { when: msg.when } : {}),
        ...(Array.isArray(msg.inputs) ? { inputs: msg.inputs } : {}),
        ...(Array.isArray(msg.steps) ? { steps: msg.steps.map(String) } : {}),
      });
      if (typeof r === "string") send({ t: "crewStopped", text: r });
      return;
    }
    case "routineDiscard":
      return void discardRoutine(String(msg.id));
    case "offerAnswer": {
      const id = String(msg.id);
      const text = msg.answer === "yes" ? acceptOffer(id) : msg.answer === "later" ? snoozeOffer(id) : dismissOffer(id);
      return send({ t: "crewStopped", text });
    }
    case "stopCrew": {
      const { stopped, cleared } = await stopCrew();
      const text = !stopped.length && !cleared ? "The crew wasn't doing anything." : `Stopped${stopped.length ? ` ${stopped.join(", ")}` : ""}${cleared ? `${stopped.length ? "," : ""} cleared ${cleared} waiting` : ""}.`;
      return send({ t: "crewStopped", text });
    }
    case "playbookAdd":
      addRule(String(msg.member), String(msg.text ?? ""));
      return send({ t: "playbook", member: msg.member });
    case "playbookEdit":
      editRule(String(msg.member), String(msg.rule), String(msg.text ?? ""));
      return send({ t: "playbook", member: msg.member });
    case "playbookRemove":
      removeRules(String(msg.member), Array.isArray(msg.rules) ? msg.rules.map(String) : [], Array.isArray(msg.restore) ? msg.restore : []);
      return send({ t: "playbook", member: msg.member });
    case "runEmployee": { // Employees page: "Run now", with a task or the employee's usual job
      const employee = readEmployees().find((e) => e.id === msg.id);
      if (employee) enqueue(employee, String(msg.task ?? "").trim() || SCHEDULED_TASK, "dashboard");
      return;
    }
    case "permissionsChanged": // Settings revoked something: reload the session so nothing old lingers
      return brain.refresh();
    case "settingsChanged": // Settings → You / About you: names, currency, notes: rebuild the instructions, keep the conversation
      refreshConfig();
      return brain.refresh();
    case "voiceInstalled": // the app finished downloading the natural voice: start it
      return voiceInstalled();
    case "boot":
      return boot(Boolean(msg.ear));
    case "mute": // the dots' right-click or the menu bar
      return void mute(msg.until === "day" ? "day" : Number(msg.minutes) > 0 ? { minutes: Number(msg.minutes) } : "forever");
    case "unmute":
      return void unmute();
  }
}

createInterface({ input: process.stdin }).on("line", (line) => {
  if (!line.trim()) return;
  try {
    const msg = JSON.parse(line);
    log("<-", msg);
    handle(msg).catch((err) => send({ t: "error", message: String(err?.message ?? err) }));
  } catch {
    send({ t: "error", message: `Bad message: ${line.slice(0, 100)}` });
  }
});
process.stdin.on("end", () => {
  speaker.stop();
  process.exit(0);
});

// Load the neural voice in the background; until it's ready (or if it fails) Genesis speaks with `say`.
startVoice().then((ok) => {
  process.stderr.write(`voice: ${ok ? "neural" : "macOS say"}\n`);
  report("voice", { neural: ok });
});

// Talked in the last couple of hours? Carry on that conversation. Otherwise start fresh (long-term facts live in memory.md).
// Either way the session starts now, so it's warm by the first question.
if (hoursSince(lastActivity()) > 2) {
  // Back after a quiet spell: a fresh conversation. The carry-over note is written in the background and the
  // conversation picks it up as soon as it's ready (refresh keeps anything said meanwhile).
  brain.reset();
  writeCarryOver()
    .then((note) => note && brain.refresh())
    .catch((err) => process.stderr.write(`carry-over: ${err.message}\n`));
}
brain.warm();

// ---------- Health: how things stand (data/health.json, every minute) and crashes on the record ----------

const engineStarted = new Date().toISOString();
const beat = () => {
  const top = busiest();
  report("engine", { startedAt: engineStarted, pid: process.pid, beat: new Date().toISOString(), model: brain.model, busy });
  report("usage", top ? { percent: top.percent, window: windowName(top.name), resets: resetTime(top.resetsAt), limited: isLimited() } : null);
  report("scheduling", { ready: readyForScheduledWork() });
  sendUsage(); // the sidebar meter too: after a window resets, it shouldn't keep the old number until the next reply
};
beat();
setInterval(beat, 60_000);
process.on("uncaughtException", (err) => {
  problem("engine", `The engine crashed: ${err.message.slice(0, 160)}`, err.stack);
  process.exit(1); // the app restarts it
});
process.on("unhandledRejection", (err) => {
  // Logged, not fatal: one failed promise shouldn't take Genesis down.
  problem("engine", `Unhandled error: ${String((err as Error)?.message ?? err).slice(0, 160)}`, (err as Error)?.stack);
});

// ---------- Housekeeping: voice clips and voice-note files left behind (playback never confirmed, a restart) ----------

const tidy = () => sweep(DATA, ["tts-", "tg-voice-", "tg-reply-", "tg-photo-"]);
tidy();
setInterval(tidy, 10 * 60_000);
// Telegram images older than their keep-days (and not kept) go to the Trash, checked hourly.
const sweepOldImages = () =>
  sweepImages()
    .then((gone) => void (gone.length && process.stderr.write(`images: ${gone.length} older than ${keepDays()} days moved to the Trash\n`)))
    .catch((err) => process.stderr.write(`images: sweep failed: ${(err as Error).message}\n`));
if (!TEST) {
  sweepOldImages();
  setInterval(sweepOldImages, 60 * 60_000);
}

// ---------- A fresh conversation each day, with a carry-over note ----------

let freshening = false;
/** Past this the conversation is started afresh (with a carry-over note) at the next quiet moment: every reply
 * re-sends the whole conversation, so a long one makes Genesis slow to answer. */
const LONG_CONVERSATION = Number(process.env.GENESIS_LONG_CONVERSATION ?? 100_000);
function tooLong(): boolean {
  return brain.contextTokens > LONG_CONVERSATION && !freshening && hoursSince(lastActivity()) >= 10 / 60 && !isLimited();
}

/** A new local day (after 4am), quiet for half an hour, and not at the usage limit. */
function freshDue(now = new Date()): boolean {
  const day = brain.sessionDay;
  if (!day || day >= dayOf(now) || freshening) return false;
  const hour = Number(now.toLocaleString("en-GB", { timeZone: config.timezone, hour: "2-digit", hour12: false }));
  return hour >= Number(process.env.GENESIS_FRESH_HOUR ?? 4) && hoursSince(lastActivity()) >= 0.5 && !isLimited();
}

async function freshConversation(reason: string) {
  freshening = true;
  try {
    const note = await writeCarryOver(brain.sessionStarted).catch((err) => {
      process.stderr.write(`carry-over: ${err.message}\n`);
      return "";
    });
    if (busy) return; // they started talking meanwhile: try again later
    brain.reset();
    brain.warm();
    process.stderr.write(`fresh conversation (${reason})${note ? `, carrying over: ${note.replace(/\s+/g, " ").slice(0, 160)}` : ""}\n`);
  } finally {
    freshening = false;
  }
}
send({ t: "ready", session: brain.sessionId ?? null });
sendMuted(); // still muted after a restart (a timed mute that ran out while it was off has already ended)
// How many crew members are working (the floating dots show a small pulsing cluster above the circle while any are).
onCrewWorking((n) => send({ t: "crewWorking", n }));
send({ t: "crewWorking", n: currentRuns().length });

// ---------- The Claude plan's usage: show it, warn once, lighter model when high, employees wait first ----------

function sendUsage(u: Usage = readUsage()) {
  const top = busiest(u);
  if (!top && !isLimited(u)) return;
  send({
    t: "usage",
    percent: top?.percent ?? 100,
    window: windowName(top?.name ?? "five_hour"),
    resets: resetTime(isLimited(u) ? u.limitedUntil : top?.resetsAt),
    limited: isLimited(u),
    lighter: (top?.percent ?? 0) >= usageConfig().lighterAt,
  });
}
let wasLimited = isLimited();
onUsage((u) => {
  sendUsage(u);
  brain.applyModel();
  if (isLimited(u) !== wasLimited) {
    wasLimited = isLimited(u);
    problem("usage", wasLimited ? `Hit the Claude usage limit; back ${resetTime(u.limitedUntil)}` : "Claude usage limit lifted", undefined, !wasLimited);
  }
});
sendUsage();

// ---------- Speaking up unprompted: reminders and the morning briefing ----------

// ---------- Telegram: the same Genesis on your phone ----------

const telegram = new Telegram({
  command: commandReply,
  commands: COMMANDS,
  // ▶️ Run <crew member> now (its usual job), from /crew
  employeeRun: async (employeeId) => {
    const e = readEmployees().find((x) => x.id === employeeId);
    if (!e) return "That crew member doesn't exist any more.";
    if (e.enabled === false) return `${e.name} is paused. Switch them back on in the dashboard.`;
    enqueue(e, SCHEDULED_TASK, "telegram");
    return `▶️ ${e.name} is on it. I'll send the result here.`;
  },
  // An employee's request, approved or declined with the buttons under its report.
  employeeDecision: (runId, proposalId, decision) => decideProposal(runId, proposalId, decision),
  careerDecision: (jobId, what) => {
    const said = careerDecide(jobId, what);
    send({ t: "career" });
    return said;
  },
  reaction: telegramReaction,
  projectDecision: async (projectId, decision) => (decision === "continue" ? continueProject(projectId) : stopProject(projectId)),
  async ask(text, canUseTool, images) {
    // Don't cut off a conversation happening at the Mac: wait (up to a minute) for it to finish.
    for (let i = 0; i < 120 && !quietMoment(); i++) await new Promise((r) => setTimeout(r, 500));
    return ask(`[via Telegram] ${text}`, "text", { canUseTool, images });
  },
});
telegram.run((line) => process.stderr.write(line + "\n"));
shareScreenshotsWith((jpeg, caption) => (telegram.paired ? telegram.photo(jpeg, caption) : Promise.resolve(false)));

/** Sunday evening: write the week up, send it to the phone, and tell the owner the gist if they're at the Mac. */
async function weeklyReview() {
  const here = idleSeconds() <= 600 && !isMuted(); // muted counts as away: the phone, or it waits
  if (!here && !telegram.paired) return; // keep it for when they're back
  markReviewed();
  const review = await writeWeeklyReview().catch((err) => {
    process.stderr.write(`weekly review failed: ${(err as Error).message}\n`);
    return null;
  });
  if (!review) return;
  const sent = telegram.paired && (await telegram.notify(`🗓 *Your week*\n\n${review}`));
  if (!here) return;
  await ask(
    `[weekly review] It's the end of the week and ${config.owner}'s weekly review is written (saved${sent ? ", and sent to their Telegram" : ""}). ` +
      `Tell them the gist in three or four spoken sentences: the headline, the most important open item, and one suggestion for next week. ` +
      `Then offer to go through it, or to put next week's focuses on the calendar.\n\n${review}`,
    "voice",
  );
}

/** Once per window past the warning line: a fixed line (no Claude call: usage is what's running low). */
async function usageWarning(): Promise<boolean> {
  const w = takeWarning();
  if (!w) return false;
  const lighter = w.percent >= usageConfig().lighterAt;
  const line =
    `Heads up: you've used ${w.percent}% of your ${windowName(w.name)} Claude allowance. It resets ${resetTime(w.resetsAt)}. ` +
    `I've paused the crew's scheduled work${lighter ? " and I'm thinking with a lighter model" : ""} until then.`;
  record({ kind: "alert", channel: "voice", prompt: "Claude usage", reply: line, tools: [], references: [], secs: 0, ok: true });
  if ((idleSeconds() > 600 || isMuted()) && telegram.paired) return telegram.notify(`📊 ${line}`);
  speaker.enabled = true;
  send({ t: "heard", text: "Claude usage" });
  send({ t: "delta", text: line });
  speaker.say(line);
  await speaker.idle();
  send({ t: "done", ok: true, secs: 0 });
  send({ t: "state", s: "idle" });
  return true;
}

async function proactive() {
  // Once a day, quietly: the crew looks for dropped threads to offer to pick up (they wait on the Crew page).
  if (offersDue()) {
    void scanForOffers()
      .then((o) => process.stderr.write(`crew offers: ${o.length ? o.map((x) => x.key).join(", ") : "none today"}\n`))
      .catch((err) => problem("employee", `Looking for dropped threads failed: ${(err as Error).message}`));
  }
  if (!quietMoment()) return;
  if (await usageWarning()) return;
  if (freshDue()) return freshConversation("new day");
  if (tooLong()) return freshConversation(`long conversation, ${Math.round(brain.contextTokens / 1000)}k tokens`);
  if (reviewDue()) return weeklyReview();
  if (idleSeconds() > 600 || (isMuted() && telegram.paired)) {
    // Nobody at the Mac (or muted): send due reminders to the phone if Telegram is paired, otherwise hold them.
    // Muted at the Mac with no Telegram: they show on screen, silently (below), rather than wait.
    if (!telegram.paired) return;
    for (const r of takeDueReminders()) await telegram.notify(`⏰ Reminder: ${r.text}`);
    return;
  }
  const due = takeDueReminders();
  if (due.length) {
    const line =
      due.length === 1
        ? `${config.owner}, reminder: ${due[0].text}`
        : `${config.owner}, a few reminders: ${due.map((r) => r.text).join(" Also, ")}`;
    speaker.enabled = true;
    send({ t: "heard", text: "Reminder" });
    send({ t: "delta", text: line });
    speaker.say(line);
    record({ kind: "reminder", channel: "voice", prompt: "Reminder", reply: line, tools: [], references: [], secs: 0, ok: true });
    await speaker.idle();
    send({ t: "done", ok: true, secs: 0 });
    send({ t: "state", s: "idle" });
    return;
  }
  if (briefingDue() && !isMuted()) { // muted: the morning hello waits until unmuted
    markBriefed();
    await briefing(greetingMemory(recentGreetings()));
  }
}
setInterval(() => proactive().catch((err) => process.stderr.write(`proactive: ${err.message}\n`)), Number(process.env.GENESIS_PROACTIVE_MS ?? 15_000));

// ---------- Keeping an eye on things: speak up only when something breaks or comes back ----------

function alertText(broke: Check[], fixed: Check[]): string {
  const parts: string[] = [];
  if (broke.length) parts.push(broke.map((c) => `${c.name}: ${c.detail}${c.fix ? ` (fix available: ${c.fix}; check id ${c.id})` : ""}`).join(". "));
  if (fixed.length) parts.push(`Back to normal: ${fixed.map((c) => c.name).join(", ")}`);
  return parts.join(". ");
}

let lastWatch = 0;
async function watch() {
  if (!builtinEnabled("systems") || Date.now() - lastWatch < watchEveryMinutes() * 60_000) return;
  lastWatch = Date.now();
  const { broke, fixed } = await watchOnce();
  if (!broke.length && !fixed.length) return;
  const text = alertText(broke, fixed);
  record({ kind: "alert", channel: "voice", prompt: "System check", reply: text, tools: [], references: [], secs: 0, ok: true });
  // The Systems watcher's work log on the Employees page.
  const logged = recordBuiltinRun(
    "systems",
    [broke.length ? `Broke: ${broke.map((c) => c.name).join(", ")}` : "", fixed.length ? `Back: ${fixed.map((c) => c.name).join(", ")}` : ""].filter(Boolean).join(". "),
    [...broke.map((c) => `- ⚠️ **${c.name}**: ${c.detail}${c.fix ? ` (fix available: ${c.fix})` : ""}`), ...fixed.map((c) => `- ✅ **${c.name}**: ${c.detail}`)].join("\n"),
  );
  send({ t: "employeeRun", id: logged.id, employee: logged.employeeId, status: logged.status });
  const away = idleSeconds() > 600 || isMuted();
  const note =
    `[system alert: tell ${config.owner} briefly, in one or two sentences, what changed. Don't list everything that's fine. ` +
    `If a fix is available, offer it in a few words ("Want me to restart it?") and wait for their yes.]`;
  for (let i = 0; i < 120 && !quietMoment(); i++) await new Promise((r) => setTimeout(r, 1000));
  if (away && telegram.paired) {
    // Through the conversation, so a "yes" sent back from the phone knows what it's agreeing to.
    const reply = await ask(`[via Telegram] ${note}\n${text}`, "text");
    return void telegram.notify(`${broke.length ? "⚠️" : "✅"} ${reply || text}`);
  }
  await ask(`${note}\n${text}`, "voice");
}
// A test engine (GENESIS_TEST) leaves the background jobs to the real one: they touch real systems and real data.
if (!TEST) {
  setInterval(() => watch().catch((err) => process.stderr.write(`watch: ${err.message}\n`)), 60_000);
  setTimeout(() => watch().catch(() => {}), 120_000); // first look a couple of minutes after start-up
}

// ---------- Inbox alerts: new mail that genuinely needs the owner, each told once ----------

let lastInbox = Date.now() - inboxEveryMinutes() * 60_000 + 10 * 60_000; // first look ~10 minutes after start-up
async function inbox() {
  if (employeesShouldWait()) return; // the built-in check waits with the employees when usage is high
  if (!builtinEnabled("inbox") || !inboxHours() || Date.now() - lastInbox < inboxEveryMinutes() * 60_000) return;
  lastInbox = Date.now();
  const important = await checkInbox();
  if (!important.length) return;
  const text = important.map((m) => `${m.from}: ${m.about}`).join(". ");
  record({ kind: "alert", channel: "voice", prompt: "Inbox", reply: text, tools: [], references: [], secs: 0, ok: true });
  // The Inbox watcher's work log on the Employees page.
  const logged = recordBuiltinRun(
    "inbox",
    `${important.length} new email${important.length === 1 ? "" : "s"} need${important.length === 1 ? "s" : ""} you: ${important.map((m) => m.from).join(", ")}`,
    important.map((m) => `- **${m.from}**: ${m.about}`).join("\n"),
  );
  send({ t: "employeeRun", id: logged.id, employee: logged.employeeId, status: logged.status });
  if ((idleSeconds() > 600 || isMuted()) && telegram.paired) return void telegram.notify(`📬 ${important.map((m) => `${m.from}: ${m.about}`).join("\n📬 ")}`);
  for (let i = 0; i < 120 && !quietMoment(); i++) await new Promise((r) => setTimeout(r, 1000));
  await ask(`[inbox alert: new email that needs ${config.owner}. Tell them in a sentence or two (who, and what they need), and offer to read or reply. Don't list anything else.]\n${text}`, "voice");
}
if (!TEST) setInterval(() => inbox().catch((err) => process.stderr.write(`inbox: ${err.message}\n`)), 60_000);

// ---------- Employees: scheduled runs, one at a time ----------

// Projects move on as their members' runs finish; the Projects page reloads when one changes.
startProjects();
onProjectUpdate((p) => send({ t: "project", id: p.id, status: p.status }));

// Telling the owner when a project needs them: a member handed off (and the plan says to check each hand-off), asked
// something, or its step didn't finish (after any tries of its own). Out loud at the Mac (through Genesis, so they can
// answer), or on Telegram with Carry on (or Try again) / Stop.
const projectNotices: { id: string; step: string; status: string }[] = [];
const noticed = new Map<string, string>(); // step id → the status it was last announced in
onProjectUpdate((p) => {
  for (const s of p.steps) {
    if ((s.status === "review" || s.status === "question" || s.status === "failed") && noticed.get(s.id) !== `${s.status}:${s.runIds.length}`) {
      noticed.set(s.id, `${s.status}:${s.runIds.length}`);
      projectNotices.push({ id: p.id, step: s.id, status: s.status });
    }
  }
});
async function deliverProjectNotices() {
  if (!projectNotices.length || !quietMoment()) return;
  const n = projectNotices[0];
  const p = readProject(n.id);
  const step = p?.steps.find((s) => s.id === n.step);
  if (!p || !step || step.status !== n.status) return void projectNotices.shift(); // already dealt with
  const next = p.steps[p.steps.indexOf(step) + 1];
  const files = step.files?.length ? ` Files: ${step.files.slice(0, 8).join(", ")}.` : "";
  if (presence() === "away") {
    if (!telegram.paired || Date.now() < telegramRetryAt) return;
    const text = step.status === "question"
      ? `📁 *${p.title}*: ${step.memberName} asks: ${step.handoff?.question}\n\nReply here with your answer.`
      : step.status === "failed"
      ? `📁 *${p.title}*: ${step.memberName}'s step didn't finish.\n\n${step.summary ?? ""}\n\nTry again, or stop the project.`
      : `📁 *${p.title}*: ${step.memberName} handed off.\n\n*Done:* ${step.handoff?.done ?? step.summary ?? ""}${files}\n*Next:* ${next ? `${next.memberName}: ${step.handoff?.next ?? next.task}` : ""}\n\nCarry on, or reply with what to change.`;
    const buttons = step.status === "review" || step.status === "failed"
      ? [[{ text: step.status === "failed" ? "🔁 Try again" : "▶️ Carry on", data: `pc:${p.id}` }, { text: "⏹ Stop", data: `px:${p.id}` }]]
      : undefined;
    if (await telegram.notify(text, buttons)) projectNotices.shift();
    else telegramRetryAt = Date.now() + 60_000;
    return;
  }
  projectNotices.shift();
  await ask(
    step.status === "question"
      ? `[project update: ${p.title}] ${step.memberName} stopped to ask ${config.owner}: ${step.handoff?.question}`
      : step.status === "failed"
      ? `[project update: ${p.title}] ${step.memberName}'s step (${p.steps.indexOf(step) + 1} of ${p.steps.length}) didn't finish: ` +
        `${step.summary ?? "no reason given"}. The project waits; continue_project tries the step again.`
      : `[project update: ${p.title}] ${step.memberName} handed off (step ${p.steps.indexOf(step) + 1} of ${p.steps.length}). ` +
        `Done: ${step.handoff?.done ?? step.summary ?? ""}.${files} Next up: ${next?.memberName ?? "nobody"}${step.handoff?.next ? ` (${step.handoff.next})` : ""}. ` +
        `It waits for ${config.owner}'s OK (the board shows previews).`,
    "voice",
  );
}
setInterval(() => deliverProjectNotices().catch((err) => process.stderr.write(`project notices: ${err.message}\n`)), 5_000);

// The dashboard's Employees page reloads when a run is queued, starts or finishes.
onRunUpdate((run) => send({ t: "employeeRun", id: run.id, employee: run.employeeId, status: run.status }));
// Runs that didn't finish go in the problem log (with why, and whether it's trying again).
onRunUpdate((run) => {
  if (run.status === "failed" || run.status === "interrupted" || run.status === "over_budget") {
    problem("employee", `${run.employee}: ${run.summary ?? run.status}`, `Task: ${run.task.slice(0, 300)}\nRun ${run.id}${run.attempt ? `, try ${run.attempt}` : ""}${run.error ? `\nError: ${run.error}` : ""}`);
  }
});

// Telling the owner what employees found: out loud at the Mac (through Genesis, so follow-up questions work),
// or on Telegram when they're away or asked from there. Held until there's a way to reach them.
const reportsDue: Run[] = [];
let telegramRetryAt = 0;
// Muted counts as away: crew reports and project notices go to Telegram, or wait until unmuted.
const presence = () => process.env.GENESIS_PRESENCE ?? (idleSeconds() <= 600 && !isMuted() ? "here" : "away"); // override: tests
function queueReport(run: Run) {
  if (reportsDue.some((r) => r.id === run.id)) return;
  if (shouldNotify(run, readEmployees().find((e) => e.id === run.employeeId))) reportsDue.push(run);
}
onRunUpdate(queueReport);
// A routine changed (being written up, ready to review, saved, gone): the Crew page reloads.
onOffersUpdate(() => send({ t: "offers" }));
// A member made, changed or removed by voice: the Crew page reloads.
onCrewChange(() => send({ t: "crew" }));
onCareerChange(() => send({ t: "career" }));
settleBio(); // a profile still "researching" from before a restart isn't

// ---------- Follow-ups: Genesis keeping its promises to come back ----------

onFollowUpsChange(() => send({ t: "followups" }));

/**
 * A follow-up is met (or timed out, or can't be checked): wake Genesis to tell the owner. Out loud at the Mac (on
 * screen if muted), on Telegram when they're away; held while they're away with no Telegram, or mid-conversation.
 * False means "not now": it's tried again on the next round.
 */
async function tellFollowUp(f: FollowUp): Promise<boolean> {
  const idle = idleSeconds() > 600;
  const phone = (idle || isMuted()) && telegram.paired;
  if (idle && !phone) return false;
  if (!quietMoment()) return false;
  const note = followUpNote(f, config.owner);
  if (phone) {
    const reply = await ask(`[via Telegram] ${note}`, "text");
    await telegram.notify(`🔔 ${reply || `${f.promise}: ${f.outcome}`}`);
    return true;
  }
  await ask(note, "voice");
  return true;
}
// A resume from before versions becomes the first version now, so the Career page lists it straight away.
try { readResumes(); } catch (err) { process.stderr.write(`resumes: ${(err as Error).message}\n`); }
if (!TEST) {
  setInterval(() => checkFollowUps(tellFollowUp, (line) => process.stderr.write(`${line}\n`))
    .catch((err) => process.stderr.write(`follow-ups: ${err.message}\n`)), 15_000);
}
{
  // Screen browsing uses Chrome's profiles (chrome.ts): note at start whether macOS lets Genesis read them.
  const n = chromeProfiles().length;
  process.stderr.write(`chrome profiles: ${n}${chromeAccess() === "blocked" ? " (saved list: macOS blocks reading Chrome's own; Full Disk Access fixes it)" : ""}\n`);
}
onRoutineUpdate((r) => send({ t: "routine", id: r.id, status: r.status, title: r.title }));
// Something learned for a member's playbook: the app shows it with Undo (which removes it and restores what it replaced).
onLesson((lesson, name) =>
  send({ t: "lesson", member: lesson.memberId, text: describeLesson(name, lesson), added: lesson.added.map((r) => r.id), replaced: lesson.replaced }));

async function reports() {
  if (!reportsDue.length || !quietMoment()) return;
  // Decide on the run as it is now: they may have approved or declined it meanwhile (dashboard, Telegram).
  const run = findRun(reportsDue[0].id) ?? reportsDue[0];
  if (!shouldNotify(run, readEmployees().find((e) => e.id === run.employeeId))) return void reportsDue.shift();
  const what = run.task === SCHEDULED_TASK ? "its scheduled run" : `the task "${run.task}"`;
  const outcome = run.status === "done" ? "" : ` It ended ${run.status.replace("_", " ")}${run.error ? `: ${run.error}` : ""}.`;
  const pending = (findRun(run.id) ?? run).proposals.filter((p) => p.status === "pending");
  // Applications waiting for a yes always go to the phone: one message per form, each with its own buttons.
  const forms = pending.filter((p) => p.tool === SUBMIT_GRANT);
  if (run.trigger === "telegram" || presence() === "away" || (forms.length && telegram.paired)) {
    if (!telegram.paired) return; // keep it until they're back at the Mac
    if (forms.length && Date.now() >= telegramRetryAt) {
      const others = pending.filter((p) => p.tool !== SUBMIT_GRANT);
      const first = await telegram.notify(`👤 *${run.employee}*: ${run.summary ?? "finished."}${outcome}` +
        others.map((p) => `\n\n🙋 *${p.question ?? `Wants your yes: ${p.detail}`}*`).join(""),
        others.map((p) => [{ text: "✅ Approve", data: `ea:${run.id}:${p.id}` }, { text: "✖️ Decline", data: `ed:${run.id}:${p.id}` }]));
      if (!first) {
        telegramRetryAt = Date.now() + 60_000;
        return;
      }
      for (const p of forms) {
        const f = p.input as { title: string; pay: string; why: string; url: string };
        const md = (t: string) => String(t ?? "").replace(/([_*`\[])/g, "\\$1"); // Telegram Markdown (legacy)
        await telegram.notify(`📝 *Apply?* ${md(f.title)}\n💰 ${md(f.pay)}\n\n${md(f.why)}\n\n[Open the role](${f.url})`,
          [[{ text: "✅ Apply", data: `ea:${run.id}:${p.id}` }, { text: "✖️ Skip", data: `ed:${run.id}:${p.id}` }]]);
      }
      reportsDue.shift();
      markNotified(run);
      return;
    }
    if (Date.now() < telegramRetryAt) return; // Telegram was unreachable a moment ago
    const body = run.report && run.report !== run.summary ? `\n\n${run.report.slice(0, 3000)}` : "";
    const asks = pending.map((p) => `\n\n🙋 *${p.question ?? `Wants your yes: ${p.detail}`}*${p.question ? `\n_${p.detail}_` : ""}`).join("");
    const buttons = pending.map((p) => [
      { text: `✅ Approve`, data: `ea:${run.id}:${p.id}` },
      { text: `✖️ Decline`, data: `ed:${run.id}:${p.id}` },
    ]);
    // Off the queue only once it's actually delivered: a report used to be dropped when the network was down.
    if (await telegram.notify(`👤 *${run.employee}*: ${run.summary ?? "finished."}${outcome}${body}${asks}`, buttons)) {
      reportsDue.shift();
      markNotified(run);
    } else {
      telegramRetryAt = Date.now() + 60_000;
      process.stderr.write(`reports: couldn't reach Telegram for ${run.employee}'s report; trying again in a minute\n`);
    }
    return;
  }
  reportsDue.shift();
  markNotified(run);
  const asks = pending.length
    ? `\n\nIt's asking for ${config.owner}'s yes on:\n${pending.map((p) => `- [${p.id}] ${p.question ?? p.detail} (${p.detail})`).join("\n")}\n` +
      `Read each one back in a sentence and ask. Approve only after a clear yes; on a no, decline it.`
    : "";
  await ask(
    `[crew report: ${run.employee}] ${run.employee} finished ${what}.${outcome} Summary: ${run.summary ?? "(none)"}${asks}\n\n` +
      `Full report, for follow-up questions (don't read it all out):\n${(run.report ?? "").slice(0, 4000)}`,
    "voice",
  );
}
setInterval(() => reports().catch((err) => process.stderr.write(`reports: ${err.message}\n`)), 5_000);

/** Look for jobs (on the schedule, or asked for), then send the digest. */
async function careerNow(trigger: "schedule" | "dashboard") {
  const note = (text: string, error = false) => send({ t: "careerNote", text, error });
  try {
    const r = await runCareer((line) => process.stderr.write(line + "\n"), () => send({ t: "career" }));
    note(r.summary);
    if (telegram.paired) for (const m of careerDigest(r.summary)) await telegram.notify(m.text, m.buttons);
  } catch (err) {
    process.stderr.write(`career: ${(err as Error).message}\n`);
    if (trigger === "dashboard") note((err as Error).message, true);
  }
}

// The real engine only: recovering and scheduling the owner's employees, and the end-of-day summaries
// (a test engine doing these would interrupt real runs, run real schedules, or race on the day's transcript).
if (!TEST) {
  recoverRuns();
  // Finished in the last few hours but never told (Genesis restarted first): tell now.
  for (const run of listRuns(undefined, 100).reverse()) {
    if (run.endedAt && Date.now() - Date.parse(run.endedAt) < 6 * 3600_000) queueReport(run);
  }
  // The job search: once a day at its time, when the Mac is awake and online.
  setInterval(() => {
    if (careerDue() && readyForScheduledWork()) void careerNow("schedule");
  }, 60_000);
  setInterval(() => {
    try {
      scheduleTick();
    } catch (err) {
      process.stderr.write(`employees: ${(err as Error).message}\n`);
    }
  }, 30_000);

  // End of day: summarise finished days (after the boot briefing has had its turn), then every half hour.
  const daily = () => summariseFinishedDays((line) => process.stderr.write(`[days] ${line}\n`));
  setTimeout(daily, 90_000);
  setInterval(daily, 30 * 60_000);
}
