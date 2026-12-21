#!/usr/bin/env node
// Generates the 4 bundled narrator voice demo MP3 files under assets/audio/
// using the exact same Gemini Native TTS models, prebuilt voices, acting styles,
// and 48 kbps MP3 encoding pipeline used during live matches.
//
// Usage: node tool/generate_voice_demos.mjs
// Reads GEMINI_API_KEY from .env (never hardcode keys in this file).

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const envPath = path.resolve('.env');
if (!fs.existsSync(envPath)) {
  console.error('Missing .env file with GEMINI_API_KEY=...');
  process.exit(1);
}
const envText = fs.readFileSync(envPath, 'utf8');
const keyMatch = envText.match(/^GEMINI_API_KEY=(.+)$/m);
if (!keyMatch) {
  console.error('GEMINI_API_KEY not found in .env');
  process.exit(1);
}
const apiKey = keyMatch[1].trim().replace(/^["']|["']$/g, '');

// Load our exact browser MP3 encoder so demo MP3s match live match audio format.
const sandbox = {
  console,
  atob: (s) => Buffer.from(s, 'base64').toString('binary'),
  btoa: (s) => Buffer.from(s, 'binary').toString('base64'),
  Uint8Array, Int8Array, Int16Array, Int32Array, Float32Array, Float64Array,
  DataView, ArrayBuffer, Map, Promise, Error, Math, String, Number, Object,
  Array, JSON, RegExp, parseInt, setTimeout,
};
sandbox.window = sandbox;
sandbox.globalThis = sandbox;
vm.createContext(sandbox);
vm.runInContext(fs.readFileSync(path.resolve('web/lamejs.min.js'), 'utf8'), sandbox);
vm.runInContext(fs.readFileSync(path.resolve('web/audio_bridge.js'), 'utf8'), sandbox);

const TTS_MODELS = ['gemini-3.8-flash-tts', 'gemini-3.8-flash-lite-tts'];

const DEMOS = [
  {
    id: 'Bard storyteller',
    outFile: 'assets/audio/demo_bard.mp3',
    voiceName: 'Rasalgethi',
    style: 'Charismatic, theatrical, warm medieval storyteller speaking with lively energy and clear intonation, like a master bard captivating a crowd.',
    text: 'Gather close by the hearth, friends! Tonight our village awakens to a tale of shadows, secrets, and silver moonlight.',
  },
  {
    id: 'Dark Wizard',
    outFile: 'assets/audio/demo_wizard.mp3',
    voiceName: 'Charon',
    style: 'Eerie, gothic dark wizard warning a shadowed village; mysterious, intense, brisk hush without long pauses.',
    text: 'Beware, mortals. Darkness creeps beneath your doors, and unseen eyes hunger in the mist tonight.',
  },
  {
    id: 'Oracle',
    outFile: 'assets/audio/demo_oracle.mp3',
    voiceName: 'Aoede',
    style: 'Regal, mystical oracle delivering prophecy with a seamless, unbroken, majestic cadence and confident momentum.',
    text: 'The threads of fate tremble in the dark. Before the dawn returns, hidden truth and quiet deceit shall collide.',
  },
  {
    id: 'Old folk',
    outFile: 'assets/audio/demo_folk.mp3',
    voiceName: 'Algenib',
    style: 'Gravelly, earthy, weathered village elder speaking with nostalgic conviction, strong presence, and a steady rhythm.',
    text: 'Listen closely, young ones. I have lived in this village long enough to hear when the wolves draw near.',
  },
];

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function synthesize(demo) {
  let lastErr = null;
  for (let round = 0; round < 3; round++) {
    for (const model of TTS_MODELS) {
      try {
        const res = await fetch(
          `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`,
          {
            method: 'POST',
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: JSON.stringify({
              contents: [
                {
                  parts: [
                    {
                      text: demo.text,
                      speechMetadata: { style: demo.style },
                    },
                  ],
                },
              ],
              generationConfig: {
                responseModalities: ['AUDIO'],
                speechConfig: {
                  voiceConfig: {
                    prebuiltVoiceConfig: { voiceName: demo.voiceName },
                  },
                },
              },
            }),
          }
        );

        const json = await res.json();
        if (!res.ok) {
          throw new Error(`${model} HTTP ${res.status}: ${json?.error?.message || res.statusText}`);
        }
        const inline = json?.candidates?.[0]?.content?.parts?.[0]?.inlineData;
        if (!inline?.data) {
          throw new Error(`${model} returned no inline audio data`);
        }

        const encoded = JSON.parse(
          sandbox.fabulaAudio.encodePcmToMp3Base64(inline.data, inline.mimeType || 'audio/wav', 64)
        );
        return { model, ...encoded };
      } catch (err) {
        lastErr = err;
        console.warn(`  [retry] ${demo.id} via ${model} failed: ${err.message}`);
      }
    }
    if (round < 2) {
      console.log(`  Waiting 22s for Free Tier RPM window before retry...`);
      await sleep(22000);
    }
  }
  throw lastErr;
}

fs.mkdirSync(path.resolve('assets/audio'), { recursive: true });

for (let i = 0; i < DEMOS.length; i++) {
  const demo = DEMOS[i];
  console.log(`Generating [${i + 1}/${DEMOS.length}] ${demo.id} (${demo.voiceName})...`);
  const result = await synthesize(demo);
  const bytes = Buffer.from(result.base64, 'base64');
  fs.writeFileSync(path.resolve(demo.outFile), bytes);
  console.log(
    `  Saved ${demo.outFile} via ${result.model}: ${(bytes.length / 1024).toFixed(1)} KB (${(result.durationMs / 1000).toFixed(2)}s, ${result.mimeType})`
  );
  // Respect Free Tier RPM gently between demos
  if (i < DEMOS.length - 1) {
    await sleep(4000);
  }
}

console.log('All 4 narrator voice demos generated successfully.');
