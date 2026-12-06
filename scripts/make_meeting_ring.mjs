// Generates android/app/src/main/res/raw/meeting_ring.wav: an original,
// short meeting-start ring (two "brr-brr" bursts, ~3.8 s, moderate level).
// node scripts/make_meeting_ring.mjs
import { writeFileSync } from "node:fs";

const rate = 22050;
const pattern = [[0.4, true], [0.2, false], [0.4, true], [1.0, false],
                 [0.4, true], [0.2, false], [0.4, true], [0.8, false]];
const total = Math.round(pattern.reduce((s, [d]) => s + d, 0) * rate);
const pcm = new Int16Array(total);
let i = 0;
for (const [dur, on] of pattern) {
  const n = Math.round(dur * rate);
  for (let k = 0; k < n; k++, i++) {
    if (!on) continue;
    const t = i / rate;
    const fade = Math.min(1, k / (0.015 * rate), (n - k) / (0.015 * rate));
    // Two close tones beat at 20 Hz: the familiar warble of a phone ring.
    const v = 0.5 * Math.sin(2 * Math.PI * 880 * t) + 0.5 * Math.sin(2 * Math.PI * 900 * t);
    pcm[i] = Math.round(v * fade * 0.6 * 32767);
  }
}
const data = Buffer.from(pcm.buffer);
const h = Buffer.alloc(44);
h.write("RIFF", 0); h.writeUInt32LE(36 + data.length, 4); h.write("WAVE", 8);
h.write("fmt ", 12); h.writeUInt32LE(16, 16); h.writeUInt16LE(1, 20); h.writeUInt16LE(1, 22);
h.writeUInt32LE(rate, 24); h.writeUInt32LE(rate * 2, 28); h.writeUInt16LE(2, 32); h.writeUInt16LE(16, 34);
h.write("data", 36); h.writeUInt32LE(data.length, 40);
writeFileSync("android/app/src/main/res/raw/meeting_ring.wav", Buffer.concat([h, data]));
console.log(`meeting_ring.wav: ${(total / rate).toFixed(2)} s, ${44 + data.length} bytes`);
