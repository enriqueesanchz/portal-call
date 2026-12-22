// A real call between two PCs. See the Makefile.
import { pc, sleep, test } from './lib.mjs';

test(async () => {
  const a = await pc(), b = await pc();
  await a.js(`$('start').click()`);
  const ticket = await a.until(`$('code').textContent`);
  await sleep(500);
  if (process.env.SHOTS) await a.shot(`${process.env.SHOTS}/pc-waiting.png`);
  await b.js(`$('ticket').value = ${JSON.stringify(ticket)}; $('join').requestSubmit()`);
  for (const s of [a, b]) await s.until(`pc?.connectionState === 'connected'`);
  await sleep(8000);
  for (const s of [a, b]) await s.media();
  await b.js(`$('camera').click()`);
  await a.until(`$('note').textContent === 'Their camera is off'`, 5000);
  await b.js(`$('camera').click()`);
  await a.until(`$('note').hidden`, 5000);
  await a.js(`$('hangup').click()`);
  await b.until(`$('error').textContent === 'The other side hung up' && !$('home').hidden`, 5000);
  await a.until(`!$('home').hidden`, 5000);
});
