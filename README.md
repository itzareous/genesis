# Genesis

A personal assistant that lives on your Mac as a cloud of dots, listens for its name, talks back in a natural voice, and can see and use the screen. It runs on the **Claude Agent SDK** (see Anthropic's Agent SDK docs for how to sign in).

It starts blank. Open **Settings** and fill in who you are, what it's called, your time zone, currency and city, notes on how you like it to work, and the systems you want it to watch.

## Install

Requirements: an Apple-silicon Mac on macOS 26 or later, Node 20+, Xcode command-line tools, Homebrew `ffmpeg` and `whisper-cpp`, and [uv](https://docs.astral.sh/uv/).

```bash
npm install
# Voice (Kokoro) and voice recognition (speaker fingerprints) run in a small Python environment:
uv venv --python 3.12 tts/.venv
uv pip install --python "$PWD/tts/.venv" mlx-audio "misaki[en]" sherpa-onnx \
  "en_core_web_sm @ https://github.com/explosion/spacy-models/releases/download/en_core_web_sm-3.8.0/en_core_web_sm-3.8.0-py3-none-any.whl"
# Models (not in the repo): Whisper for Telegram voice notes, and the speaker-fingerprint model.
#   models/ggml-small.en-q5_1.bin       (whisper.cpp)
#   models/speaker-campplus-en.onnx     (sherpa-onnx 3D-Speaker CAM++, English)

mac/build.sh --install   # builds it, installs /Applications/Genesis.app and starts it
```

On first start Genesis copies `genesis.config.example.json` to `genesis.config.json` (your own settings, not in git). To give the app your own bundle ID, put `GENESIS_BUNDLE_ID=com.you.genesis` in `local/build.env` before building.

`--install` puts Genesis in Applications and runs it under `launchd`: it **starts at login** and **comes back on its own if it ever crashes** (a normal Quit stays quit). Turn start-at-login off in **Settings → General**. For development, `mac/build.sh --open` runs the copy in `build/` instead.

### A download for friends

`mac/build.sh --package` makes `build/Genesis.dmg`: a self-contained Genesis (bundle ID `local.genesis.package` unless you set `GENESIS_PACKAGE_ID` in `local/build.env`) that needs no Terminal, Node, Homebrew or Python. Inside it: its own Node, the engine, the Claude Agent SDK (with its Claude binary), [uv](https://docs.astral.sh/uv/), and `whisper-server` and a small LGPL `ffmpeg` built from pinned source by `scripts/build-tools.sh` (cached in `build/cache/tools`; needs Xcode's command-line tools and uv). Settings and data go in `~/Library/Application Support/Genesis`.

It thinks with the user's **own Claude Console account**: setup's **Sign in with Claude** runs `claude auth login --console` (the Claude binary inside the Agent SDK), the browser does the rest, and usage is billed to their Console account. Anthropic doesn't allow apps built on the Agent SDK to offer a claude.ai (subscription) sign-in, so the download only does the Console one and doesn't count a subscription sign-in; its engine also gets a Claude settings folder of its own and never uses a Claude sign-in that's elsewhere on the Mac. Run from source, Genesis uses your own sign-in as before. The claude.ai connectors (Gmail, Calendar, Drive) come with that sign-in, so the download doesn't have them yet.

Setup is a checklist with **Set up everything**: the engine (built in), Sign in with Claude, the natural voice (about 1.7 GB), Apple's on-device speech model, the Whisper model for Telegram voice notes (190 MB, checked against its checksum), each permission, and optionally Telegram and the crew's web browser. Each has its own progress and a tick when done.

Signed with a **Developer ID** (`GENESIS_SIGN_ID`) and notarized (`GENESIS_NOTARY_PROFILE`, a profile saved with `xcrun notarytool store-credentials`), it opens like any downloaded app. Otherwise it's signed **ad hoc** and **not notarized**, so macOS blocks the first open: the disk image has `How to open Genesis.txt` with the steps (Applications, then System Settings → Privacy & Security → **Open Anyway**). Once open, Genesis clears the download mark from the programs inside it, so macOS doesn't block each of them in turn; opened from the disk image or Downloads, it asks to be moved to Applications first. A public release needs a Developer ID and notarization.

The first time it starts, a short setup walks you through it: your name and what to call it, a checklist of everything it needs (Claude, downloads, each permission with what it's for, your phone), its voice, and what the crew may do. Every step can be skipped, and Settings → General → Run setup again brings it back. macOS asks for these once: **Microphone**, **Speech Recognition**, **Screen & System Audio Recording** (seeing the screen, dots that adapt to the background) and **Accessibility** (clicking and typing).

## Using it

- **Talk:** say "Genesis…", press **⌥Space**, or click the dots. Right after it answers you can reply without the name. Say "Genesis, stop" to cut it off.
- **Type:** **⌥⇧Space**.
- **The dots:**
  - a sphere at rest, which ripples while you talk;
  - a swirl while it thinks;
  - a holographic face while it speaks, with the mouth following its voice;
  - pictures when they help: "36°" under a sun, a battery ring, a countdown with ticks and a chime.

  They turn black or white to match what's behind them. Drag them anywhere.
- **Menu bar:** the dot icon gives you Dashboard, Settings, Talk, Type, listening on/off, show/hide and Quit.
- **Dashboard** (`genesis://dashboard`):
  - **Home:** insights.
  - **Today:** everything heard today.
  - **History:** past conversations and the sources they used.
  - **Crew:** your background AI helpers, what they found, and what's waiting for your yes. Each member has a **How you like it** list it follows on every task: lasting preferences learned from your feedback (a change you ask for, why you declined something, or "tell the logo designer I always want PNGs too"), shown with Undo when learned, plus rules you write yourself. One-off fixes aren't kept. Two members can work at once (one at a time once Claude usage passes 60%), the Mac stays awake while they do if it's plugged in, and work cut off by sleep or a restart picks up again by itself. A member can have its own web browser (invisible, its own profile; **Show browser** opens it so you can sign it into a site once; paying, deleting, sending or booking on a site follows the crew permissions), and can use apps on your screen: it asks once per task, works only while you're away from the Mac (handing back the moment you return), one member at a time, with its name under its dots. **Stop the Crew** (Crew page, menu bar, "stop the crew", or /stop on Telegram) halts everything at once.
  - **Routines (teach by watching):** say "watch me" (or Crew page / menu bar → Teach by watching) and do a task once, talking it through if you like. Genesis records the clicks (which app, which button), what you type and the keys you press, never anything in a password field, plus a few screenshots, for up to 10 minutes. It writes that up as a routine (its steps, and what changes each time) for you to check, edit and save on the Crew page. The recording and screenshots are deleted when you save or discard it. Then "do my invoice routine for Acme" and Genesis does it, or hands it to a crew member who can use the screen or a browser.
  - **Offers:** once a day the crew looks for threads you dropped (things you said you'd do, emails waiting a few days for your reply, stalled crew work, follow-ups after meetings) and offers to pick up to three of them, each from the member best placed to do it. They wait quietly at the top of the Crew page with Yes, do it, Not now (back in three days) and No (never offered again); the morning hello mentions them in a few words at most. Nothing happens until you say yes.
  - **Projects:** give the crew a goal; Genesis plans who does what (you approve or edit it first), then the members hand off one after another in the project's own folder (`~/Genesis Projects/<name>`, with a `BOARD.md`).
  - **Memory:** what Genesis knows about you, editable.
  - **Settings:** you and its name, time zone, currency, location, notes about you, voice, listening, your voiceprint, systems to watch, the crew (what members may do, how many work at once, keeping the Mac awake while they work), Telegram, permissions, start at login, and export.
- **Phone:** pair a Telegram bot in **Settings → Phone**. You can type or send voice notes. Approvals come as buttons, and screen tasks end with a screenshot.

What it can do:
- Weather, calendar, Gmail triage and replies (it reads the reply back and sends only after your yes), reminders and meeting heads-ups.
- Recall what was said today, with an end-of-day summary.
- Keep an eye on your servers, websites and GitHub (plus your own add-ons in `local/watchers/`), speaking up only when something changes.
- Mac control: apps, volume, media.
- Computer use: it reads the real controls on screen, presses and fills them, and waits for and reads apps like a Claude Code session in the Terminal.

Links for Shortcuts or a Stream Deck:
- `genesis://talk`, `genesis://type`, `genesis://stop`
- `genesis://ask?q=…` (text reply), `genesis://say?q=…` (spoken reply)
- `genesis://settings`
- `genesis://show?text=31°&icon=rain`

## How it fits together

| Piece | Where | What it does |
|---|---|---|
| App | `mac/Sources/Genesis/` | SwiftUI and Metal. The dots (`DotsView`, `DotArt`), listening (`Ear`, Apple's on-device speech, echo-cancelled), the voice player (`VoiceOut`), eyes and hands (`Capture`, `Elements`, `Hands`), the dashboard, and the launchd login item. |
| Engine | `src/core.ts` | Talks to the app in JSON lines over stdio (the protocol is listed at the top of the file). Speaks, schedules reminders, watches your systems, and runs Telegram. |
| Brain | `src/brain.ts` | One warm, long-lived Agent SDK session, with Genesis's tools (`src/tools/`) and your claude.ai connectors (Gmail, Calendar, Drive). |
| Persona | `src/persona.ts` | Who Genesis is and how it behaves. |
| Voice | `tts/server.py` | Kokoro TTS on the GPU (voice Emma), plus `/embed` voice fingerprints. Started by the engine and restarted if it dies. |
| Data | `data/` (not in git) | `memory.md`, `history.jsonl`, `days/` (today's transcript, then summaries), `reminders.json`, `voiceprint.json`, `telegram.json` (bot token), `allowed.json` (what you said Always to), and logs (`engine.log`, `ear.log`). |

Your settings live in `genesis.config.json` (not in git; it starts as a copy of `genesis.config.example.json`), your notes about yourself in `data/persona.md`, and your own watchers in `local/watchers/` (one file each; see `WatchAddon` in `src/watch.ts`). Everything personal is edited in Settings, and **Settings → Export** saves the parts you pick into a zip.

## Privacy

Speech recognition, the day's transcript, your voiceprint and the voice all stay on the Mac. These go to Claude: your conversations, the lines a recall search finds, each finished day's transcript when it's summarised (not kept in Claude Code's history), and screenshots when Genesis looks at the screen. Transcripts are deleted once they're summarised.

## Scripts

`scripts/` holds small end-to-end checks you run with `npx tsx scripts/<name>.ts`. They cover latency, interrupts, follow-ups, recall, reminders, greetings, email flow, system checks and voice notes.

## Licence

MIT: see [LICENSE](LICENSE).
