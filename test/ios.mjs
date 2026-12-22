// Calls between a Chrome on this Mac and the app in the booted iOS
// simulator, which sends a made-up video. See the Makefile.
import { execFileSync, spawn } from 'node:child_process';
import { pc, sleep, test } from './lib.mjs';

const app = 'io.github.enriqueesanchz.portalcall';
const simctl = (...args) => execFileSync('xcrun', ['simctl', ...args]).toString();
let log = '';
let running;

// Starts the app anew, and collects what it logs. The first time is slow.
async function launch(...args) {
  log = '';
  running?.kill();
  running = spawn('xcrun', ['simctl', 'launch', '--console-pty', '--terminate-running-process', 'booted', app,
    '-stun', process.env.PORTAL_STUN, '-dht', process.env.PORTAL_DHT, ...args]);
  for (const out of [running.stdout, running.stderr]) out.on('data', d => { log += d; });
  await logged(/portal-call (ready)/, 240000);
}
async function logged(pattern, ms = 60000) {
  for (const end = Date.now() + ms; Date.now() < end; await sleep(200)) {
    const m = log.match(pattern);
    if (m) return m[1];
  }
  throw new Error(`the app never logged ${pattern}: ${log.slice(-5000)}`);
}
const shot = name => { if (process.env.SHOTS) simctl('io', 'booted', 'screenshot', `${process.env.SHOTS}/${name}.png`); };

async function talk(a, name) {
  await a.until(`pc?.connectionState === 'connected'`);
  await logged(/portal-call audio \d{3,}, frames (\d{2,})/);
  await sleep(8000);
  await a.media();
  if (process.env.SHOTS) await a.shot(`${process.env.SHOTS}/${name}-pc.png`);
  shot(name);
  await a.js(`$('hangup').click()`);
  await a.until(`!$('home').hidden`);
}

test(async () => {
  try {
    simctl('privacy', 'booted', 'grant', 'microphone', app);
    const a = await pc();

    await launch();
    await sleep(2000);
    shot('ios-home');

    console.log('the PC calls');
    await a.js(`void $('start').click()`);
    await launch('-join', await a.until(`$('code').textContent`));
    await talk(a, 'ios-joined');

    console.log('the iPhone calls');
    await launch('-start', 'YES');
    const ticket = await logged(/portal-call ticket ([a-z2-7]{56})/);
    await sleep(1000);
    shot('ios-waiting');
    await a.js(`void ($('ticket').value = '${ticket}', $('join').requestSubmit())`);
    await talk(a, 'ios-called');
  } catch (e) {
    shot('ios-failed');
    console.error(log.slice(-5000));
    throw e;
  } finally {
    running?.kill();
  }
});
