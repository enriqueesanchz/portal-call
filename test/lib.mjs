// Drives portal-call on this PC, in a Chrome or a Firefox with a fake camera
// and microphone.
import { spawn } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const children = [];
let profiles = 0;
export const sleep = ms => new Promise(r => setTimeout(r, ms));

// Starts a program and returns what the pattern finds in its output.
function run(cmd, args, from, pattern) {
  const p = spawn(cmd, args);
  children.push(p);
  return new Promise((ok, fail) => {
    let text = '';
    p[from].on('data', d => { const m = (text += d).match(pattern); if (m) ok(m[1]); });
    p.on('error', fail);
    p.on('exit', () => fail(new Error(`${cmd} exited: ${text}`)));
  });
}

export async function pc() {
  const url = await run('bin/portal-call', ['--no-open'], 'stdout', /(http:\S+)/);
  const ws = await run(process.env.CHROME ?? 'google-chrome', ['--headless=new', '--remote-debugging-port=0',
    `--user-data-dir=${resolve(`bin/chrome-${++profiles}`)}`, '--no-first-run',
    '--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream',
    '--autoplay-policy=no-user-gesture-required', '--window-size=1000,700', 'about:blank'], 'stderr', /(ws:\S+)/);
  const port = new URL(ws).port;
  const tab = await (await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(url)}`, { method: 'PUT' })).json();
  const cmd = await connect(tab.webSocketDebuggerUrl);
  const js = async expression => {
    const r = await cmd('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails));
    return r.result.value;
  };
  const shot = async file => writeFileSync(file, Buffer.from((await cmd('Page.captureScreenshot')).data, 'base64'));
  return { shot, ...await ready(js) };
}

// The same, in Firefox. Its profile is not in /tmp, which a snap can't see.
export async function firefox() {
  const url = await run('bin/portal-call', ['--no-open'], 'stdout', /(http:\S+)/);
  const profile = resolve(`bin/firefox-${++profiles}`);
  mkdirSync(profile, { recursive: true });
  writeFileSync(`${profile}/user.js`, `user_pref("media.navigator.streams.fake", true);
user_pref("media.navigator.permission.disabled", true);
user_pref("media.autoplay.default", 0);
`);
  const ws = await run(process.env.FIREFOX ?? 'firefox', ['--headless', '--no-remote', '--profile', profile,
    '--remote-debugging-port=0', 'about:blank'], 'stderr', /BiDi listening on (ws:\S+)/);
  const cmd = await connect(`${ws}/session`);
  await cmd('session.new', { capabilities: {} });
  const { context } = (await cmd('browsingContext.getTree')).contexts[0];
  await cmd('browsingContext.navigate', { context, url, wait: 'complete' });
  return ready(async expression => {
    // As JSON, because BiDi has its own encoding for objects.
    const r = await cmd('script.evaluate', { expression: `(async () => JSON.stringify(await (${expression})))()`,
      target: { context }, awaitPromise: true });
    if (r.type !== 'success') throw new Error(JSON.stringify(r));
    return r.result.value && JSON.parse(r.result.value);
  });
}

// Returns a function that sends a command to a browser and waits for its result.
async function connect(url) {
  const sock = new WebSocket(url);
  await new Promise((ok, fail) => { sock.onopen = ok; sock.onerror = fail; });
  let id = 0;
  const waiting = {};
  sock.onmessage = e => { const m = JSON.parse(e.data); waiting[m.id]?.(m.result ?? m); };
  return (method, params = {}) => new Promise(r => { waiting[++id] = r; sock.send(JSON.stringify({ id, method, params })); });
}

// Waits for the page to load, given how to run code in it.
async function ready(js) {
  const until = async (expression, ms = 40000) => {
    for (const end = Date.now() + ms; Date.now() < end; await sleep(200)) {
      const v = await js(expression).catch(() => null);
      if (v) return v;
    }
    throw new Error(`never: ${expression}; page says: ${await js('document.body.innerText')}`);
  };
  await until(`typeof begin === 'function' && events.readyState === 1`);
  return { js, until, media: () => media(js) };
}

const stats = `(async () => {
  const s = [...(await pc.getStats()).values()];
  const f = (type, kind) => s.find(x => x.type === type && x.kind === kind) ?? {};
  const v = f('inbound-rtp', 'video'), pair = s.find(x => x.type === 'candidate-pair' && x.nominated) ?? {};
  return { frames: v.framesDecoded, width: v.frameWidth, height: v.frameHeight, lost: v.packetsLost,
    audio: f('inbound-rtp', 'audio').packetsReceived, rttMs: pair.currentRoundTripTime * 1000, toSend: pair.availableOutgoingBitrate };
})()`;

// Fails unless audio and video are coming in. The bar is low for the
// emulator, which films and encodes in software.
async function media(js) {
  const v = await js(stats);
  console.log(v);
  if (!(v.frames > 20 && v.audio > 100)) throw new Error('no media');
}

// Runs a test, and then stops the programs it started.
export async function test(f) {
  try {
    await f();
    console.log('ok');
  } catch (e) {
    console.error(e);
    process.exitCode = 1;
  }
  for (const c of children) c.kill();
  await sleep(500);
  process.exit();
}
