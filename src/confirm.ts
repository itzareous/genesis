// Read back, then yes: whether the owner's last message agreed to what Genesis just asked. Used by the gate on sending
// email, booking, approving crew requests and saving crew changes (core.ts), on every channel (voice, typed, Telegram).

/** Genesis's last reply asked for a go-ahead: a question, or "reply yes to…" / "say yes and I'll…". */
export function askedForYes(asked: string): boolean {
  const t = asked.trim();
  return /\?/.test(t.slice(-400)) || /\b(reply|say|answer|send|tap|type)\s+["“']?(yes|ok|okay|go)\b/i.test(t) || /\bshall i\b|\bwant me to\b|\bok to\b/i.test(t);
}

const YES = /\b(yes|yeah|yep|yup|yh|ya|sure|ok|okay|go ahead|go for it|do it|save it|book it|send it|please do|that works|sounds good|perfect|confirm(?:ed)?|approve(?:d)?|allow it|correct|right|absolutely|definitely|of course|👍|✅)\b|👍|✅/i;
// Anything that turns a yes into "yes, but…" or a no: then it isn't a clear yes, and Genesis asks again.
const NOT_CLEAR = /\b(no|nope|nah|not|don'?t|do not|wait|hold on|hold off|cancel|stop|but|except|instead|change|actually|rather|later|never mind|nevermind)\b/i;

/** The owner's reply is a clear yes: agreement, short, and nothing that turns it into "yes, but". */
export function saidYes(answer: string): boolean {
  const a = answer
    .replace(/^\[via Telegram\]\s*/i, "")
    .replace(/^\(voice note, transcribed\)\s*/i, "")
    .replace(/^\[[^\]]*\]\s*/g, "")
    .trim();
  if (!a || a.split(/\s+/).length > 12) return false;
  return YES.test(a) && !NOT_CLEAR.test(a);
}
