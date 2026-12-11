import { execFile } from "node:child_process";
import { promisify } from "node:util";
import os from "node:os";
import { tool } from "@anthropic-ai/claude-agent-sdk";
import { z } from "zod";
import { config } from "../config.js";

const run = promisify(execFile);
const text = (t: string) => ({ content: [{ type: "text" as const, text: t }] });
const osa = (script: string) => run("osascript", ["-e", script]).then((r) => r.stdout.trim());

// ---------- Weather (Open-Meteo, free, no key) ----------

const WMO: Record<number, string> = {
  0: "clear", 1: "mostly clear", 2: "partly cloudy", 3: "overcast", 45: "foggy", 48: "foggy",
  51: "light drizzle", 53: "drizzle", 55: "heavy drizzle", 61: "light rain", 63: "rain", 65: "heavy rain",
  66: "freezing rain", 67: "freezing rain", 71: "light snow", 73: "snow", 75: "heavy snow",
  80: "rain showers", 81: "rain showers", 82: "violent rain showers", 95: "thunderstorms",
  96: "thunderstorms with hail", 99: "thunderstorms with hail",
};

export async function getWeather(lat = config.location?.lat, lon = config.location?.lon, place = config.location?.name ?? "") {
  if (lat === undefined || lon === undefined) throw new Error("No location set yet: pick a city in Settings (or name a place).");
  const url =
    `https://api.open-meteo.com/v1/forecast?latitude=${lat}&longitude=${lon}` +
    `&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,wind_speed_10m` +
    `&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max,weather_code&timezone=auto&forecast_days=2`;
  const res = await fetch(url, { signal: AbortSignal.timeout(8000) });
  if (!res.ok) throw new Error(`weather service ${res.status}`);
  const w: any = await res.json();
  const c = w.current, d = w.daily;
  return {
    place,
    now: `${WMO[c.weather_code] ?? "unknown"}, ${Math.round(c.temperature_2m)}°C (feels ${Math.round(c.apparent_temperature)}°C), humidity ${c.relative_humidity_2m}%, wind ${Math.round(c.wind_speed_10m)} km/h`,
    today: `${WMO[d.weather_code[0]] ?? "?"}, ${Math.round(d.temperature_2m_min[0])}–${Math.round(d.temperature_2m_max[0])}°C, ${d.precipitation_probability_max[0]}% chance of rain`,
    tomorrow: `${WMO[d.weather_code[1]] ?? "?"}, ${Math.round(d.temperature_2m_min[1])}–${Math.round(d.temperature_2m_max[1])}°C, ${d.precipitation_probability_max[1]}% chance of rain`,
  };
}

export const weatherTool = tool(
  "weather",
  `Current weather and today/tomorrow forecast. Defaults to the owner's city from Settings${config.location?.name ? ` (${config.location.name})` : " (none set yet)"}; pass lat/lon/place for elsewhere.`,
  { lat: z.number().optional(), lon: z.number().optional(), place: z.string().optional() },
  async ({ lat, lon, place }) => text(JSON.stringify(await getWeather(lat, lon, place))),
);

// ---------- Mac status ----------

export async function getMacStatus() {
  const [batt, therm, mem, disk, vol] = await Promise.all([
    run("pmset", ["-g", "batt"]).then((r) => r.stdout).catch(() => ""),
    run("pmset", ["-g", "therm"]).then((r) => r.stdout).catch(() => ""),
    run("memory_pressure", ["-Q"]).then((r) => r.stdout).catch(() => ""),
    run("df", ["-k", "/"]).then((r) => r.stdout).catch(() => ""),
    osa("output volume of (get volume settings)").catch(() => "?"),
  ]);
  const b = batt.match(/(\d+)%;\s*([^;]+);\s*([^\n]*?)\s*(present|$)/m);
  const memFree = mem.match(/free percentage:\s*(\d+)%/)?.[1];
  const df = disk.trim().split("\n")[1]?.split(/\s+/);
  const load = os.loadavg()[0];
  const cores = os.cpus().length;
  const thermalWarning = /warning level has been recorded/.test(therm) ? "none" : therm.trim().split("\n")[0];
  return {
    battery: b ? `${b[1]}%, ${b[2].trim()}${b[3] && !/no estimate/.test(b[3]) ? `, ${b[3].trim()}` : ""}` : "no battery info",
    power: batt.includes("AC Power") ? "plugged in" : "on battery",
    cpuLoad: `${Math.round((load / cores) * 100)}% (1-min load ${load.toFixed(2)} on ${cores} cores)`,
    thermalWarning,
    memoryFree: memFree ? `${memFree}%` : "unknown",
    diskFree: df ? `${Math.round(Number(df[3]) / 1024 / 1024)} GB free of ${Math.round(Number(df[1]) / 1024 / 1024)} GB` : "unknown",
    volume: `${vol}%`,
    uptime: `${Math.round(os.uptime() / 3600)} hours`,
  };
}

export const macStatusTool = tool(
  "mac_status",
  "The Mac's battery, power source, CPU load, thermal warnings, free memory, free disk, volume and uptime.",
  {},
  async () => text(JSON.stringify(await getMacStatus())),
);

// ---------- Mac control (low risk, no approval needed) ----------

export const openAppTool = tool(
  "open_app",
  "Open (or bring to front) a Mac application by name, e.g. 'Safari', 'Music', 'Visual Studio Code', 'Telegram'.",
  { name: z.string() },
  async ({ name }) => {
    try {
      await run("open", ["-a", name]);
      return text(`Opened ${name}.`);
    } catch {
      return text(`Couldn't find an app called "${name}".`);
    }
  },
);

export const openUrlTool = tool(
  "open_url",
  "Open a web page in the default browser. For a search, pass a search URL (e.g. https://www.google.com/search?q=...). For YouTube, https://www.youtube.com/results?search_query=...",
  { url: z.string().url() },
  async ({ url }) => {
    if (!/^https?:\/\//i.test(url)) return text("Only http(s) links can be opened.");
    await run("open", [url]);
    return text(`Opened ${url}`);
  },
);

export const volumeTool = tool(
  "set_volume",
  "Set the Mac's output volume (0-100), or mute/unmute the Mac's sound. To mute your own voice (\"Genesis, mute\"), use mute_genesis.",
  { level: z.number().min(0).max(100).optional(), mute: z.boolean().optional() },
  async ({ level, mute }) => {
    if (mute !== undefined) await osa(`set volume output muted ${mute}`);
    if (level !== undefined) await osa(`set volume output volume ${Math.round(level)}`);
    return text(`Volume ${mute ? "muted" : `set${level !== undefined ? ` to ${Math.round(level)}%` : ""}`}.`);
  },
);

export const mediaTool = tool(
  "media",
  "Control music playback in Spotify or Apple Music: play, pause, toggle, next, previous, or what's playing.",
  {
    action: z.enum(["play", "pause", "toggle", "next", "previous", "now_playing"]),
    app: z.enum(["Spotify", "Music"]).optional().describe("Defaults to whichever is running, preferring Spotify."),
  },
  async ({ action, app }) => {
    const running = await osa(`tell application "System Events" to get name of every process whose name is "Spotify" or name is "Music"`).catch(() => "");
    const target = app ?? (running.includes("Spotify") ? "Spotify" : "Music");
    const cmd: Record<string, string> = {
      play: "play", pause: "pause", toggle: "playpause", next: "next track", previous: "previous track",
    };
    if (action === "now_playing") {
      const info = await osa(
        `tell application "${target}" to if player state is playing then return (name of current track) & " by " & (artist of current track)`,
      ).catch(() => "");
      return text(info ? `${target} is playing ${info}.` : `Nothing is playing in ${target}.`);
    }
    await osa(`tell application "${target}" to ${cmd[action]}`);
    return text(`${target}: ${action}.`);
  },
);

export const systemStatusTool = tool(
  "system_status",
  "Check the owner's systems right now, as set in Settings: servers over SSH (load, disk, memory, unhealthy containers), " +
    "websites, GitHub (their open PRs' CI, reviews waiting) and any local add-ons. Read-only.",
  {},
  async () => {
    const { checkAll, report } = await import("../watch.js");
    return { content: [{ type: "text" as const, text: report(await checkAll()) }] };
  },
);

export const fixProblemTool = tool(
  "fix_problem",
  "Carry out the known fix for a problem system_status reported (it lists 'fix available' with the check id), e.g. restart " +
    "unhealthy containers on a server, re-run failed CI, or an add-on's own fix. Only call it after the owner has said yes to that fix.",
  { check: z.string().describe("The check id from system_status, e.g. 'server.web-1.containers'.") },
  async ({ check }) => {
    const { fix } = await import("../watch.js");
    try {
      return { content: [{ type: "text" as const, text: await fix(check) }] };
    } catch (err) {
      return { content: [{ type: "text" as const, text: `The fix failed: ${(err as Error).message.split("\n")[0]}` }], isError: true };
    }
  },
);

export const systemTools = [systemStatusTool, fixProblemTool, weatherTool, macStatusTool, openAppTool, openUrlTool, volumeTool, mediaTool];
