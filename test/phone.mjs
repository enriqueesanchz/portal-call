// Real calls between this PC and the app on a phone or emulator that adb sees.
// INFRA is this machine's address as the phone sees it. See the Makefile.
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { pc, sleep, test } from './lib.mjs';

const app = 'io.github.enriqueesanchz.portalcall';
const adb = (...args) => execFileSync('adb', args, { maxBuffer: 1 << 26 });
const sh = cmd => adb('shell', cmd).toString();
const shot = name => process.env.SHOTS && writeFileSync(`${process.env.SHOTS}/${name}.png`, adb('exec-out', 'screencap -p'));

// Finds a view on the phone's screen, by its id, and returns its attributes.
async function view(id, ms = 40000) {
  let xml = '';
  for (const end = Date.now() + ms; Date.now() < end; await sleep(300)) {
    try { sh('uiautomator dump /sdcard/ui.xml'); xml = sh('cat /sdcard/ui.xml'); } catch { continue; }
    const node = xml.match(new RegExp(`<node[^>]*resource-id="${app}:id/${id}"[^>]*>`))?.[0];
    if (node) return Object.fromEntries([...node.matchAll(/([\w-]+)="([^"]*)"/g)].map(m => [m[1], m[2]]));
  }
  throw new Error(`no ${id} on the phone: ${[...xml.matchAll(/text="([^"]+)"/g)].map(m => m[1])}`);
}
async function tap(id) {
  const [x1, y1, x2, y2] = (await view(id)).bounds.match(/\d+/g).map(Number);
  sh(`input tap ${(x1 + x2) >> 1} ${(y1 + y2) >> 1}`);
}
function launch(args = '') {
  const infra = process.env.INFRA;
  sh(`am start -W -n ${app}/.MainActivity --es stun ${infra}:3478,${infra}:3479 --es dht ${infra}:6881 ${args}`);
}
const audio = `(async () => [...(await pc.getStats()).values()].find(x => x.type === 'inbound-rtp' && x.kind === 'audio').packetsReceived)()`;

test(async () => {
  sh(`am force-stop ${app}`);
  for (const p of ['CAMERA', 'RECORD_AUDIO', 'POST_NOTIFICATIONS']) try { sh(`pm grant ${app} android.permission.${p}`); } catch { /* older */ }
  const a = await pc();

  console.log('the PC calls');
  await a.js(`$('start').click()`);
  const ticket = await a.until(`$('code').textContent`);
  launch(`-a android.intent.action.VIEW -d portal-call:${ticket}`);
  shot('phone-home');
  await tap('join');
  await a.until(`pc?.connectionState === 'connected'`);
  await sleep(8000);
  await a.media();
  shot('phone-call');
  if (process.env.SHOTS) await a.shot(`${process.env.SHOTS}/pc-call.png`);

  // In the background we keep talking, but don't film.
  sh('input keyevent HOME');
  await a.until(`$('note').textContent === 'Their camera is off'`, 5000);
  const before = await a.js(audio);
  await sleep(4000);
  if (!(await a.js(audio) > before + 100)) throw new Error('no audio from the background');
  launch();
  await a.until(`$('note').hidden`, 5000);
  await tap('mic');
  await a.until(`$('note').textContent === 'Their mic is off'`, 5000);
  await tap('hang_up');
  await a.until(`$('error').textContent === 'The other side hung up'`, 5000);
  await view('start');

  console.log('the phone calls');
  await tap('start');
  await view('qr');
  await sleep(500);
  shot('phone-waiting');
  const phoneTicket = sh('logcat -d -s portal-call:D').match(/.*ticket ([a-z2-7]{56})/s)[1];
  await a.js(`$('ticket').value = '${phoneTicket}'; $('join').requestSubmit()`);
  await a.until(`pc?.connectionState === 'connected'`);
  await sleep(6000);
  await a.media();
  await a.js(`$('hangup').click()`);
  await view('start', 8000);
});
