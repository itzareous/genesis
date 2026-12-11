import { randomUUID } from "node:crypto";

/** Request/reply with the Mac app over the engine's stdio protocol (e.g. take a screenshot, click somewhere). */
let sender: ((msg: Record<string, unknown>) => void) | undefined;
const waiting = new Map<string, (reply: any) => void>();

export function attachApp(send: (msg: Record<string, unknown>) => void) {
  sender = send;
}

/** Route an app reply ({ id, ... }) to whoever asked. Returns false if nobody was waiting for it. */
export function fromApp(msg: any): boolean {
  const done = waiting.get(String(msg?.id));
  if (!done) return false;
  waiting.delete(String(msg.id));
  done(msg);
  return true;
}

export function askApp(msg: Record<string, unknown>, timeoutMs = 20_000): Promise<any> {
  if (!sender) return Promise.reject(new Error("The Mac app isn't connected, so I can't see or touch the screen from here."));
  const id = randomUUID();
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      waiting.delete(id);
      reject(new Error("The Mac app didn't answer."));
    }, timeoutMs);
    waiting.set(id, (reply) => {
      clearTimeout(timer);
      if (reply.error) reject(new Error(reply.error));
      else resolve(reply);
    });
    sender!({ ...msg, id });
  });
}

/** Tell the app something without waiting for an answer (e.g. what the dots should show). */
export function tellApp(msg: Record<string, unknown>) {
  sender?.(msg);
}
