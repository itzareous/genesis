import { spawn, type ChildProcess } from "node:child_process";
import { report } from "./health.js";

/**
 * Keep the Mac awake while the crew works, on power only: macOS's `caffeinate -s` holds a "prevent system sleep"
 * assertion, which macOS honours only on AC power (on battery the Mac sleeps as usual, and work picks up again after
 * wake). The display can still sleep. Held while any member is working; let go when the last one finishes.
 * `pmset -g assertions` lists it under PreventSystemSleep, owned by caffeinate.
 */

let hold: ChildProcess | undefined;

export function keepAwake(on: boolean): void {
  if (on && !hold) {
    hold = spawn("caffeinate", ["-s", "-w", String(process.pid)], { stdio: "ignore" }); // -w: gone if the engine dies
    hold.once("exit", () => (hold = undefined));
    hold.once("error", () => (hold = undefined));
  } else if (!on && hold) {
    hold.kill();
    hold = undefined;
  }
  report("awake", { holding: Boolean(on && hold) });
}

export const holdingAwake = () => Boolean(hold);
/** The caffeinate process holding it (for tests: `pmset -g assertions` lists assertions by process). */
export const awakePid = () => hold?.pid;
