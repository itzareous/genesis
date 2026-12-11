import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { DATA } from "./config.js";

/** Tools the owner said "Always" to: allowed from then on, across restarts (data/allowed.json). */
const FILE = join(DATA, "allowed.json");

const read = (): string[] => {
  try {
    return existsSync(FILE) ? JSON.parse(readFileSync(FILE, "utf8")) : [];
  } catch {
    return [];
  }
};

export const alwaysAllowed = (tool: string) => read().includes(tool);

export function allowAlways(tool: string) {
  const list = read();
  if (!list.includes(tool)) writeFileSync(FILE, JSON.stringify([...list, tool].sort(), null, 2));
}
