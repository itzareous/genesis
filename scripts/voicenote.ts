// Transcribe an audio file the way Telegram voice notes are handled (Ogg/Opus → 16 kHz WAV → Whisper).
import { transcribe } from "../src/voice/listener.js";

const t0 = Date.now();
console.log(`"${await transcribe(process.argv[2])}" (${((Date.now() - t0) / 1000).toFixed(1)}s, includes starting Whisper)`);
const t1 = Date.now();
console.log(`again: "${await transcribe(process.argv[2])}" (${((Date.now() - t1) / 1000).toFixed(1)}s)`);
process.exit(0);
